import Foundation
import MusicMateCore
import Observation

/// 自然语言选曲的服务层（1.2，PRD FR-REC-04；`env.naturalSelection`，整个进程一份）：
/// 用户描述 → 端上模型生成草稿 → Core `SelectionDraftValidator` 校验 → 可审核的 ``NaturalSelectionResult``。
///
/// 模型只生成条件与搜索词；搜索、保存规则、播放都由用户审核后触发（不在这里）。`availability` 不可用时界面隐藏入口。
/// 流派候选只取资料库快照已有的缓存（`genreSource`），不为此触发拉取。
///
/// 天气（FR-WX-06）：描述里有天气说法（Core `NaturalSelectionWeather.reference(in:)`）时才读 `weatherSource`。
/// - 有当前天气：情境、温度带、昼夜作为上下文交给模型；结果带上参考了的天气（审核页显示“已参考当前天气：小雨 14°”）。
/// - 没有天气：说的是“现在的天气”这类当前天气 → 不调模型，抛 ``NaturalSelectionError/weatherUnavailable(noLocation:)``；
///   “下雨天”这类字面说法 → 照常生成，不加上下文。
/// - 不看“推荐参考天气”开关：天气是用户自己在描述里提到的（与首页卡片的情境播放一样）。
///
/// 日志只记事件、数量、耗时、是否带天气上下文与错误码，不记用户输入、天气上下文与生成内容。
@Observable
final class NaturalSelectionService {
    /// 描述的最大长度（字符），超过时生成前就拦下。
    nonisolated static let maxInputLength = 200
    /// 提示里最多给的资料库流派数。
    nonisolated static let maxGenreHints = 40
    /// 流派名超过这个长度就不给（异常数据）。
    nonisolated static let maxGenreHintLength = 40

    /// 当前生成器：Release 为端上模型；DEBUG_PANEL 下可换成模拟模型（`AppEnvironment.useMockNaturalSelection`）。
    private(set) var generator: any SelectionDraftGenerating

    @ObservationIgnored private let log: AppLog
    @ObservationIgnored private let genreSource: @MainActor () -> [String]
    @ObservationIgnored private let weatherSource: (@MainActor () -> NaturalSelectionWeatherStatus)?

    /// - Parameters:
    ///   - genreSource: 资料库流派（按出现次数从多到少；只读已有缓存，不触发拉取）；默认没有。
    ///   - weatherSource: 当前天气（`AppEnvironment` 接 `WeatherStore`；只在描述里有天气说法时读）；
    ///     默认没有，按“还没有设置天气位置”处理。
    init(
        generator: any SelectionDraftGenerating,
        log: AppLog,
        genreSource: @escaping @MainActor () -> [String] = { [] },
        weatherSource: (@MainActor () -> NaturalSelectionWeatherStatus)? = nil
    ) {
        self.generator = generator
        self.log = log
        self.genreSource = genreSource
        self.weatherSource = weatherSource
    }

    /// 当前能否使用（每次读取都重新判断）。
    var availability: NaturalSelectionAvailability { generator.availability }

    /// 打开输入界面时调用：让生成器预热（端上模型提前载入；模拟模型什么都不做）。不可用时不做。
    func prewarm() {
        guard generator.availability.isAvailable else { return }
        generator.prewarm()
    }

    /// 把描述转成可审核的选曲结果：检查输入 → 检查可用性 → 天气说法（有才读当前天气）→ 取流派候选（仅缓存）→ 生成 → 校验。
    /// 只抛 ``NaturalSelectionError``；调用方取消时抛 `.cancelled`（界面不提示）。
    func interpret(_ text: String) async throws -> NaturalSelectionResult {
        let input: String
        do {
            input = try Self.checkedInput(text)
        } catch {
            let mapped = NaturalSelectionError.map(error)
            log.debug(.music, "natural selection rejected: \(mapped.logCode)")
            throw mapped
        }
        let availability = generator.availability
        guard availability.isAvailable else {
            log.info(.music, "natural selection unavailable: \(availability.rawValue)")
            throw NaturalSelectionError.unavailable(availability)
        }
        let weather: NaturalSelectionCurrentWeather?
        do {
            weather = try referencedWeather(in: input)
        } catch {
            let mapped = NaturalSelectionError.map(error)
            log.info(.music, "natural selection needs weather: \(mapped.logCode)")
            throw mapped
        }
        let hints = Self.genreHints(from: genreSource())
        let generator = self.generator
        let weatherFlag = weather == nil ? "no" : "yes"
        log.info(.music, "natural selection started (genre hints: \(hints.count), weather context: \(weatherFlag))")
        let clock = ContinuousClock()
        let start = clock.now
        let draft: SelectionDraft
        do {
            draft = try await generator.generate(from: input, genreHints: hints, weatherContext: weather?.promptContext)
            try Task.checkCancellation()
        } catch {
            let mapped = NaturalSelectionError.map(error)
            if mapped == .cancelled {
                log.debug(.music, "natural selection cancelled")
            } else {
                log.error(.music, "natural selection failed: \(mapped.logCode)")
            }
            throw mapped
        }
        let selection = SelectionDraftValidator.validate(draft)
        let milliseconds = Int((start.duration(to: clock.now) / .milliseconds(1)).rounded())
        log.info(
            .music,
            "natural selection finished: predicates \(selection.predicates.count), terms \(selection.searchTerms.count), notes \(selection.notes.count), \(milliseconds) ms"
        )
        return NaturalSelectionResult(selection: selection, weather: weather)
    }

    /// 描述里的天气说法 → 要参考的当前天气（FR-WX-06）。没有天气说法时为 nil（不读天气来源）；有当前天气时返回它；
    /// 没有天气时：字面说法（“下雨天”）为 nil（按字面理解），说的是“现在的天气”则抛 ``NaturalSelectionError/weatherUnavailable(noLocation:)``。
    private func referencedWeather(in input: String) throws(NaturalSelectionError) -> NaturalSelectionCurrentWeather? {
        guard let reference = NaturalSelectionWeather.reference(in: input) else { return nil }
        let status = weatherSource?() ?? .noLocation
        switch status {
        case let .available(weather):
            return weather
        case .noLocation, .unavailable:
            guard reference == .current else { return nil }
            throw NaturalSelectionError.weatherUnavailable(noLocation: status == .noLocation)
        }
    }

    /// 去掉首尾空白；为空或超过 ``maxInputLength`` 个字符时抛错。
    nonisolated static func checkedInput(_ text: String) throws -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw NaturalSelectionError.emptyInput }
        guard trimmed.count <= maxInputLength else { throw NaturalSelectionError.inputTooLong(limit: maxInputLength) }
        return trimmed
    }

    /// 流派候选：去掉首尾空白，丢掉空的、过长的与重复的（不区分大小写），保持原顺序与拼写，最多 ``maxGenreHints`` 个。
    nonisolated static func genreHints(from genres: [String]) -> [String] {
        var seen = Set<String>()
        var hints: [String] = []
        for genre in genres {
            let name = genre.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, name.count <= maxGenreHintLength, seen.insert(name.lowercased()).inserted else { continue }
            hints.append(name)
            if hints.count == maxGenreHints { break }
        }
        return hints
    }

    #if DEBUG_PANEL
    /// 换生成器（调试面板切换模拟模型时用）；进行中的请求用原来的生成器跑完。
    func replaceGenerator(_ generator: any SelectionDraftGenerating) {
        self.generator = generator
    }
    #endif
}
