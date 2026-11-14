import Foundation
import MusicMateCore
import Observation

/// 自然语言选曲的服务层（1.2，PRD FR-REC-04；`env.naturalSelection`，整个进程一份）：
/// 用户描述 → 端上模型生成草稿 → Core `SelectionDraftValidator` 校验 → 可审核的 `ValidatedSelection`。
///
/// 模型只生成条件与搜索词；搜索、保存规则、播放都由用户审核后触发（不在这里）。`availability` 不可用时界面隐藏入口。
/// 流派候选只取资料库快照已有的缓存（`genreSource`），不为此触发拉取。
/// 日志只记事件、数量、耗时与错误码，不记用户输入与生成内容。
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

    /// - Parameter genreSource: 资料库流派（按出现次数从多到少；只读已有缓存，不触发拉取）；默认没有。
    init(
        generator: any SelectionDraftGenerating,
        log: AppLog,
        genreSource: @escaping @MainActor () -> [String] = { [] }
    ) {
        self.generator = generator
        self.log = log
        self.genreSource = genreSource
    }

    /// 当前能否使用（每次读取都重新判断）。
    var availability: NaturalSelectionAvailability { generator.availability }

    /// 打开输入界面时调用：让生成器预热（端上模型提前载入；模拟模型什么都不做）。不可用时不做。
    func prewarm() {
        guard generator.availability.isAvailable else { return }
        generator.prewarm()
    }

    /// 把描述转成可审核的选曲结果：检查输入 → 检查可用性 → 取流派候选（仅缓存）→ 生成 → 校验。
    /// 只抛 ``NaturalSelectionError``；调用方取消时抛 `.cancelled`（界面不提示）。
    func interpret(_ text: String) async throws -> ValidatedSelection {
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
        let hints = Self.genreHints(from: genreSource())
        let generator = self.generator
        log.info(.music, "natural selection started (genre hints: \(hints.count))")
        let clock = ContinuousClock()
        let start = clock.now
        let draft: SelectionDraft
        do {
            draft = try await generator.generate(from: input, genreHints: hints)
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
        let result = SelectionDraftValidator.validate(draft)
        let milliseconds = Int((start.duration(to: clock.now) / .milliseconds(1)).rounded())
        log.info(
            .music,
            "natural selection finished: predicates \(result.predicates.count), terms \(result.searchTerms.count), notes \(result.notes.count), \(milliseconds) ms"
        )
        return result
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
