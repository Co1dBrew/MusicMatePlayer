#if DEBUG_PANEL
import Foundation
import MusicMateCore
import Observation

/// 模拟的端上模型（模拟器上能否用真实模型取决于宿主 Mac 的 Apple 智能，不可靠）：按关键词给确定的草稿。
///
/// 规则可叠加（见 ``draft(for:genreHints:)``）：
/// - 含“深夜 / 写代码 / 专注”：流派候选里第一个电子 / 氛围类流派（候选里没有就不加）+ 搜索词 lofi、chillhop；
/// - 含“很久没听”：最近 90 天未播放 + 播放次数 ≥ 5；
/// - 含“以前常听”：搜索词“怀旧金曲”（与上一条一起时审核页挑选、搜索、保存三个操作都有，截图钩子 `naturalSelection:review` 用）；
/// - 含“不要 X”：艺人不是 X（isNegated）；
/// - 含“N 首”：targetCount = N；
/// - 以上条件和搜索词都没有：只给一个搜索词（描述本身的前 20 个字符）。
///
/// 可模拟不可用（`availability`）、注入一次性故障（`failNextRequest(with:)`，可以是端上模型的原始错误）、设置延迟。
@Observable
final class MockSelectionGenerator: SelectionDraftGenerating {
    /// 模拟的可用性；不可用时 `generate` 抛 `.unavailable`。
    var availability: NaturalSelectionAvailability
    /// 每次生成前的延迟（模拟模型耗时）。
    @ObservationIgnored var delay: Duration
    /// 调用 `generate` 的次数。
    @ObservationIgnored private(set) var requestCount = 0
    /// 最近一次收到的流派候选。
    @ObservationIgnored private(set) var lastGenreHints: [String] = []
    @ObservationIgnored private var pendingFailure: (any Error)?

    init(availability: NaturalSelectionAvailability = .available, delay: Duration = .milliseconds(400)) {
        self.availability = availability
        self.delay = delay
    }

    /// 下一次 `generate` 抛出这个错误（只生效一次）。
    func failNextRequest(with error: any Error) {
        pendingFailure = error
    }

    func generate(from text: String, genreHints: [String], weatherContext: String?) async throws -> SelectionDraft {
        requestCount += 1
        lastGenreHints = genreHints
        if delay > .zero {
            try await Task.sleep(for: delay)
        }
        if let failure = pendingFailure {
            pendingFailure = nil
            throw failure
        }
        guard availability.isAvailable else { throw NaturalSelectionError.unavailable(availability) }
        return Self.draft(for: text, genreHints: genreHints, weatherContext: weatherContext)
    }

    // MARK: 关键词规则（确定、纯函数）

    nonisolated static let focusKeywords = ["深夜", "写代码", "专注"]
    /// 专注场景优先选的流派（按顺序，匹配候选名时不区分大小写、按包含判断）。
    nonisolated static let focusGenres = ["electronic", "ambient", "lo-fi", "电子", "氛围"]
    nonisolated static let focusSearchTerms = ["lofi", "chillhop"]
    /// “以前常听”给的搜索词。
    nonisolated static let nostalgiaSearchTerms = ["怀旧金曲"]
    /// “不要 X”里 X 的结束字符。
    nonisolated static let nameTerminators: Set<Character> = ["，", ",", "。", ".", "、", "；", ";", "！", "!", "？", "?", "的", "\n"]

    nonisolated static func draft(for text: String, genreHints: [String], weatherContext: String? = nil) -> SelectionDraft {
        var conditions: [ConditionDraft] = []
        var searchTerms: [String] = []
        var summary: [String] = []

        if focusKeywords.contains(where: { text.contains($0) }) {
            if let genre = focusGenre(in: genreHints) {
                conditions.append(ConditionDraft(.genre, textValue: genre))
            }
            searchTerms += focusSearchTerms
            summary.append("适合深夜专注的轻电子与低保真")
        }
        if text.contains("很久没听") {
            conditions.append(ConditionDraft(.notPlayedWithinDays, numberValue: 90))
            conditions.append(ConditionDraft(.minPlayCount, numberValue: 5))
            summary.append("以前常听、最近很久没听的歌")
        }
        if text.contains("以前常听") {
            searchTerms += nostalgiaSearchTerms
            if summary.isEmpty { summary.append("以前常听的歌") }
        }
        if let artist = excludedName(in: text) {
            conditions.append(ConditionDraft(.artist, textValue: artist, isNegated: true))
            summary.append("不要\(artist)")
        }
        // 只说了“现在的天气”（如“适合现在的天气听的歌”）：按天气上下文里的情境给搜索词。
        if conditions.isEmpty && searchTerms.isEmpty, let scene = weatherScene(in: weatherContext) {
            searchTerms.append(scene.displayName)
            summary.append("适合\(scene.displayName)听的歌")
        }
        if conditions.isEmpty && searchTerms.isEmpty {
            let term = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(20))
            if !term.isEmpty {
                searchTerms.append(term)
            }
            summary.append("按描述搜索")
        }
        return SelectionDraft(
            summary: "（模拟）" + summary.joined(separator: "，"),
            conditions: conditions,
            searchTerms: searchTerms,
            targetCount: targetCount(in: text)
        )
    }

    /// 天气上下文（如“当前天气：雨天；体感：冷；现在是夜晚。”）里的情境（按 `WeatherScene` 声明顺序取第一个）；没有上下文时为 nil。
    nonisolated static func weatherScene(in context: String?) -> WeatherScene? {
        guard let context else { return nil }
        return WeatherScene.allCases.first { context.contains($0.displayName) }
    }

    /// 候选里第一个电子 / 氛围类流派（原样返回候选的拼写）。
    nonisolated static func focusGenre(in hints: [String]) -> String? {
        for candidate in focusGenres {
            if let hint = hints.first(where: { $0.lowercased().contains(candidate) }) {
                return hint
            }
        }
        return nil
    }

    /// “不要 X”里的 X：到标点、“的”或行尾为止，去掉首尾空白，最多 30 个字符；没有时为 nil。
    nonisolated static func excludedName(in text: String) -> String? {
        guard let range = text.range(of: "不要") else { return nil }
        let name = text[range.upperBound...]
            .prefix { !nameTerminators.contains($0) }
            .trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? nil : String(name.prefix(30))
    }

    /// “N 首”里的 N。
    nonisolated static func targetCount(in text: String) -> Int? {
        guard let match = text.firstMatch(of: /(\d{1,4})\s*首/) else { return nil }
        return Int(match.1)
    }
}
#endif
