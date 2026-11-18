import Foundation
import MusicMateCore
import Observation

/// 自然语言选曲（1.2，PRD FR-REC-04）的界面状态：输入描述 → 端上模型生成（可取消）→ 审核 / 失败。
/// 模型只生成条件与搜索词；资料库挑选、搜索、保存规则、播放都要用户在审核页点按才执行（见 ``NaturalSelectionReview``）。
/// 描述里提到天气时（FR-WX-06）：审核页带上参考了的当前天气；说“现在的天气”但没有天气时，失败页给设置入口或换个说法的提示。
@Observable
final class NaturalSelectionModel {
    enum Phase: Equatable {
        /// 输入描述（含“重新描述”回来，原文保留）。
        case editing
        /// 正在生成（可取消，取消回到输入、不提示错误）。
        case generating
        /// 审核生成结果（含参考了的当前天气）。
        case review(NaturalSelectionResult)
        /// 生成失败（显示 `message` 与主按钮 ``FailureAction``）。
        case failed(NaturalSelectionError)
    }

    /// 失败页的主按钮。
    enum FailureAction: Equatable {
        /// 再生成一次。
        case retry
        /// 描述说的是“现在的天气”但还没有设置天气位置：关闭面板，切到 设置 > 天气。
        case openWeatherSettings

        var title: String {
            switch self {
            case .retry: String(localized: "重试")
            case .openWeatherSettings: String(localized: "设置天气位置")
            }
        }
    }

    /// 审核页“在资料库中挑选”的进度与结果。
    enum PickState {
        case idle
        /// 正在读取资料库快照（进度看 `LibrarySnapshotProvider.phase`）。
        case loadingLibrary
        /// 快照读取失败或被取消（原因看 `LibrarySnapshotProvider.phase`，可重试）。
        case libraryUnavailable
        /// 主线程外计算中。
        case computing
        case ready(NaturalSelectionPick)
    }

    /// 输入页的示例（点按填入）。
    static let examples = ["适合深夜写代码的歌", "很久没听的老歌", "20 首适合专注的歌"]

    /// 描述（输入框）。
    var text: String
    private(set) var phase: Phase = .editing
    private(set) var pick: PickState = .idle
    /// 交给模型的描述（审核页显示）。
    private(set) var submittedText = ""
    /// 本次审核里保存的规则名称（保存成功后提示）。
    private(set) var savedRuleTitle: String?

    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var pickGeneration = 0

    init(text: String = "", now: @escaping () -> Date = { .now }) {
        self.text = text
        self.now = now
    }

    // MARK: 输入

    /// 去掉首尾空白后的字数（与服务的上限检查一致）。
    var characterCount: Int { text.trimmingCharacters(in: .whitespacesAndNewlines).count }

    var isOverLimit: Bool { characterCount > NaturalSelectionService.maxInputLength }

    /// 有内容、没超长、不在生成中时才能点“生成”。
    var canGenerate: Bool { phase != .generating && characterCount > 0 && !isOverLimit }

    func applyExample(_ example: String) {
        text = example
    }

    // MARK: 生成

    /// 生成（失败后“重试”也调它）：取消进行中的请求，进入生成中；成功进入审核，失败显示原因，取消回到输入。
    func generate(with service: NaturalSelectionService) {
        guard canGenerate else { return }
        task?.cancel()
        generation += 1
        let generation = self.generation
        let input = text
        submittedText = input.trimmingCharacters(in: .whitespacesAndNewlines)
        resetReview()
        phase = .generating
        task = Task { [weak self] in
            do {
                let result = try await service.interpret(input)
                guard let self, generation == self.generation else { return }
                self.phase = .review(result)
            } catch {
                guard let self, generation == self.generation else { return }
                let mapped = (error as? NaturalSelectionError) ?? NaturalSelectionError.map(error)
                self.phase = mapped == .cancelled ? .editing : .failed(mapped)
            }
        }
    }

    /// 取消生成：立即回到输入（不提示错误），晚到的结果丢弃。
    func cancel() {
        guard phase == .generating else { return }
        task?.cancel()
        generation += 1
        phase = .editing
    }

    /// “重新描述”：回到输入，保留原文；丢弃审核结果与资料库挑选。
    func revise() {
        task?.cancel()
        generation += 1
        resetReview()
        phase = .editing
    }

    /// 单测用：等进行中的生成结束。
    func waitUntilIdle() async {
        await task?.value
    }

    // MARK: 审核

    var review: NaturalSelectionReview? {
        if case let .review(result) = phase {
            NaturalSelectionReview(selection: result.selection, weather: result.weather)
        } else {
            nil
        }
    }

    var failure: NaturalSelectionError? {
        if case let .failed(error) = phase { error } else { nil }
    }

    /// 失败页的主按钮：还没有设置天气位置时去设置；其余重试（天气暂时取不到时，重试也可能成功）。
    var failureAction: FailureAction? {
        guard let failure else { return nil }
        return failure == .weatherUnavailable(noLocation: true) ? .openWeatherSettings : .retry
    }

    var isPicking: Bool {
        switch pick {
        case .loadingLibrary, .computing: true
        case .idle, .libraryUnavailable, .ready: false
        }
    }

    /// “在资料库中挑选”（有条件时）：读快照（`load`，进度看 provider）→ 主线程外计算 → 命中（有 targetCount 时取前 N 首）。
    func pickFromLibrary(load: @MainActor () async -> LibrarySnapshot?) async {
        guard let review, review.canPickFromLibrary else { return }
        pickGeneration += 1
        let generation = pickGeneration
        pick = .loadingLibrary
        guard let library = await load() else {
            if generation == pickGeneration { pick = .libraryUnavailable }
            return
        }
        guard generation == pickGeneration else { return }
        pick = .computing
        let result = await NaturalSelectionPick.make(selection: review.selection, library: library, now: now())
        guard generation == pickGeneration else { return }
        pick = .ready(result)
    }

    /// 编辑器保存成功后调用（显示“已保存”）。
    func didSaveRule(_ rule: SmartRule) {
        savedRuleTitle = rule.title
    }

    private func resetReview() {
        pickGeneration += 1
        pick = .idle
        savedRuleTitle = nil
    }
}

// MARK: - 审核内容与操作（纯数据）

/// 审核页的内容与可用操作：都由用户点按触发。
struct NaturalSelectionReview: Equatable {
    let selection: ValidatedSelection
    /// 参考了的当前天气（FR-WX-06）；没参考天气时为 nil。
    var weather: NaturalSelectionCurrentWeather? = nil

    /// 审核页顶部的“已参考当前天气：小雨 14°”（旁边显示 Apple 天气标识）；没参考天气时为 nil。
    var weatherNote: String? { weather.map { NaturalSelectionText.weatherNote($0) } }
    /// 既没有条件也没有搜索词：提示换个说法。
    var isEmpty: Bool { selection.isEmpty }
    /// 只有搜索词、没有条件：只给搜索，并说明原因。
    var isSearchOnly: Bool { selection.predicates.isEmpty && !selection.searchTerms.isEmpty }
    /// 有条件才能在资料库中挑选（免费）。
    var canPickFromLibrary: Bool { !selection.predicates.isEmpty }
    /// 有搜索词才能搜索 Apple Music。
    var canSearch: Bool { !selection.searchTerms.isEmpty }
    /// 主按钮用的搜索词（第一个）。
    var primarySearchTerm: String? { selection.searchTerms.first }
    /// 规则没有阻断性警告才能保存（只有搜索词时带 `.noPredicates`）。
    var canSaveAsRule: Bool { !ruleTemplate.warnings.contains(where: \.isBlocking) }

    /// 编辑器的模板：标题取摘要（最多 40 字，空时由 Core 兜底），条件按 AND 组合；保存前用户还能改。
    var ruleTemplate: SmartRule {
        selection.makeRule(title: String(selection.summary.prefix(NaturalSelectionText.ruleTitleLimit)))
    }

    /// “保存为智能歌单”（Pro，`ProFeature.smartRules`）：未解锁 → 现有购买页；已解锁 → 编辑器；不能保存时为 nil。
    func saveRoute(isUnlocked: Bool) -> NaturalSelectionSaveRoute? {
        guard canSaveAsRule else { return nil }
        return isUnlocked ? .editor(ruleTemplate) : .paywall
    }
}

enum NaturalSelectionSaveRoute: Equatable {
    case paywall
    /// 用这条规则做模板打开 `SmartRuleEditorView`（保存走规则列表同一路径：编辑器写入 `env.smartRules`）。
    case editor(SmartRule)
}

/// “在资料库中挑选”的结果。
struct NaturalSelectionPick {
    let library: LibrarySnapshot
    let evaluation: RuleEvaluation
    let predicates: [RulePredicate]
    let targetCount: Int?
    /// 显示与播放的曲目：命中按资料库顺序，有 targetCount 时取前 N 首。
    let tracks: [TrackItem]

    var matchedCount: Int { evaluation.matchedCount }
    var unknownCount: Int { evaluation.unknownCount }
    /// 命中比目标数量多，只取了前 N 首。
    var isLimitedByTarget: Bool { targetCount.map { evaluation.matchedCount > $0 } ?? false }

    static func make(selection: ValidatedSelection, library: LibrarySnapshot, now: Date) async -> NaturalSelectionPick {
        let predicates = selection.predicates
        let evaluation = await SmartRuleComputation.evaluate(predicates, tracks: library.ruleTracks, now: now)
        let matched = library.items(for: evaluation.matched)
        let tracks = selection.targetCount.map { Array(matched.prefix(max(0, $0))) } ?? matched
        return NaturalSelectionPick(
            library: library,
            evaluation: evaluation,
            predicates: predicates,
            targetCount: selection.targetCount,
            tracks: tracks
        )
    }
}

// MARK: - 入口与文案

/// 搜索页入口：设备 / 系统支持端上模型且搜索框为空时才显示（不支持时完全不显示，不是禁用）。
enum NaturalSelectionEntry {
    static func isVisible(availability: NaturalSelectionAvailability, searchPhase: SearchPhase) -> Bool {
        availability.isAvailable && searchPhase == .idle
    }
}

/// 打开自然语言选曲面板的请求（`SearchView` 用 `.sheet(item:)` 展示）。
struct NaturalSelectionRequest: Identifiable {
    let id = UUID()
    var initialText = ""
    /// 打开后立即生成（截图钩子 `naturalSelection:review` 用）。
    var generatesOnAppear = false
}

enum NaturalSelectionText {
    static let ruleTitleLimit = 40

    static let disclaimer = String(localized: "以下内容由设备上的模型生成，请确认后再使用。")
    static let emptyResult = String(localized: "没能从这句话里得到条件或搜索词，换个说法试试。")
    static let searchOnlyReason = String(
        localized: "这句话没有得到能用来筛选资料库的条件，所以只能用搜索词在 Apple Music 中搜索，不能在资料库中挑选，也不能保存为智能歌单。"
    )

    /// “12/200”。
    static func characterCount(_ count: Int) -> String {
        "\(count)/\(NaturalSelectionService.maxInputLength)"
    }

    /// “已参考当前天气：小雨 14°”：天气类别 + 当前温度（与首页天气卡片同一种温度写法，按系统温度单位）。
    static func weatherNote(_ weather: NaturalSelectionCurrentWeather, locale: Locale = .autoupdatingCurrent) -> String {
        let temperature = WeatherTemperatureText.string(celsius: weather.temperature, locale: locale)
        return String(localized: "已参考当前天气：\(weather.category.displayName) \(temperature)")
    }

    /// 条件的显示文字：复用智能歌单的条件描述；排除某个流派 / 艺人（取反）显示为“不含…”。
    static func condition(_ predicate: RulePredicate) -> String {
        switch predicate {
        case let .genre(.notEquals, text):
            String(localized: "不含\(SmartRuleText.fieldName(.genre))“\(text)”")
        case let .artist(.notEquals, text):
            String(localized: "不含\(SmartRuleText.fieldName(.artist))“\(text)”")
        default:
            SmartRuleText.describe(predicate)
        }
    }

    /// “命中 12 首” / “命中 30 首，按你说的数量取前 20 首”。
    static func pickSummary(_ pick: NaturalSelectionPick) -> String {
        pick.isLimitedByTarget
            ? String(localized: "命中 \(pick.matchedCount) 首，按你说的数量取前 \(pick.tracks.count) 首")
            : String(localized: "命中 \(pick.matchedCount) 首")
    }

    /// “未知”的说明（没有时为 nil）：缺数据的歌既不算命中也不算不匹配。
    static func unknownNote(_ pick: NaturalSelectionPick) -> String? {
        guard pick.unknownCount > 0 else { return nil }
        let reasons = SmartRuleText.unknownBreakdown(pick.evaluation, predicates: pick.predicates).map(\.reason)
        var unique: [String] = []
        for reason in reasons where !unique.contains(reason) { unique.append(reason) }
        let detail = unique.isEmpty ? "" : String(localized: "（\(unique.joined(separator: "、"))）")
        return String(localized: "另有 \(pick.unknownCount) 首缺少条件需要的数据\(detail)，无法判定，没有列入。")
    }
}
