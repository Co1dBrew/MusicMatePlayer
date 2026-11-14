import Foundation

/// 智能歌单的一个条件（PRD FR-LIB-02）。规则内多个条件按 AND 组合（首版不支持 OR 与嵌套，PRD D7）。
///
/// 每个条件对每首歌给出 ``RuleOutcome``：所需字段缺失（`nil`、流派列表为空、艺人名为空）时为
/// ``RuleOutcome/unknown``，不把缺失当作 0 或"从未播放"。
///
/// - 文本比较（流派、艺人）不区分大小写与全半角，并合并多余空白；保留变音符号。
/// - "最近 N 天"按 `now` 往前 N × 24 小时计算，恰在分界时刻算"N 天内"。
/// - 无效条件（见 ``isValid``）与 ``unsupported(_:)`` 对所有歌曲都是未知，并产生阻断性的 ``RuleWarning``：
///   界面应先让用户修正，再保存或同步。
public enum RulePredicate: Sendable, Hashable {
    /// 流派：任一流派名"是" / 没有一个流派名"是"（不是）/ 任一流派名"包含"给定文本。
    case genre(RuleTextOperator, String)
    /// 艺人名"是" / "不是" / "包含"给定文本。
    case artist(RuleTextOperator, String)
    /// 最近 N 天内加入资料库。
    case addedWithinLastDays(Int)
    /// 不在最近 N 天内加入（加入时间早于 N 天前）。
    case addedNotWithinLastDays(Int)
    /// 加入时间早于给定时刻（`<`）。"早于某日"由调用方传入该日 0 点（本地时区）。
    case addedBefore(Date)
    /// 加入时间不早于给定时刻（`≥`），与 ``addedBefore(_:)`` 互补。"晚于某日"传入次日 0 点。
    case addedAfter(Date)
    /// 最近 N 天内播放过。
    case playedWithinLastDays(Int)
    /// 最近 N 天未播放（上次播放早于 N 天前）。上次播放时间未知时为未知，不当作"从未播放"。
    case notPlayedWithinLastDays(Int)
    /// 播放次数与阈值比较。播放次数未知时为未知，不当作 0。
    case playCount(RuleComparison, Int)
    /// 当前版本无法解释的条件（来自更新版本的 App，或内容不全）：原样保留以便写回，求值恒为未知。
    case unsupported(UnsupportedRulePredicate)
}

/// 文本条件的比较方式。
public enum RuleTextOperator: String, Sendable, Hashable, Codable, CaseIterable {
    /// 是：规范化后相等。
    case equals
    /// 不是：规范化后不相等（流派：没有一个相等）。
    case notEquals
    /// 包含：规范化后为子串。
    case contains
}

/// 播放次数阈值的比较方式。
public enum RuleComparison: String, Sendable, Hashable, Codable, CaseIterable {
    case greaterThanOrEqual
    case lessThanOrEqual
    case greaterThan
    case lessThan
    case equal

    /// 界面显示用的符号。
    public var symbol: String {
        switch self {
        case .greaterThanOrEqual: "≥"
        case .lessThanOrEqual: "≤"
        case .greaterThan: ">"
        case .lessThan: "<"
        case .equal: "="
        }
    }

    func holds(_ value: Int, _ threshold: Int) -> Bool {
        switch self {
        case .greaterThanOrEqual: value >= threshold
        case .lessThanOrEqual: value <= threshold
        case .greaterThan: value > threshold
        case .lessThan: value < threshold
        case .equal: value == threshold
        }
    }
}

/// 条件针对的字段，供界面分组与警告判断；`rawValue` 即 JSON 里的 `kind`。
public enum RuleField: String, Sendable, Hashable, CaseIterable {
    case genre
    case artist
    case addedDate
    case lastPlayed
    case playCount
    case unsupported
}

extension RulePredicate {
    /// 条件针对的字段。
    public var field: RuleField {
        switch self {
        case .genre: .genre
        case .artist: .artist
        case .addedWithinLastDays, .addedNotWithinLastDays, .addedBefore, .addedAfter: .addedDate
        case .playedWithinLastDays, .notPlayedWithinLastDays: .lastPlayed
        case .playCount: .playCount
        case .unsupported: .unsupported
        }
    }

    /// 条件本身是否有效：文本规范化后非空、天数 ≥ 1、次数阈值 ≥ 0；``unsupported(_:)`` 无效。
    public var isValid: Bool {
        switch self {
        case .genre(_, let text), .artist(_, let text):
            !RuleText.normalized(text).isEmpty
        case .addedWithinLastDays(let days), .addedNotWithinLastDays(let days),
             .playedWithinLastDays(let days), .notPlayedWithinLastDays(let days):
            days >= 1
        case .addedBefore, .addedAfter:
            true
        case .playCount(_, let threshold):
            threshold >= 0
        case .unsupported:
            false
        }
    }

    /// 对单首歌求值。批量求值请用 ``RuleEvaluator``（文本与日期只预处理一次）。
    public func evaluate(_ track: RuleTrack, now: Date) -> RuleOutcome {
        var text = RuleTrackText(track)
        return CompiledRulePredicate(self, now: now).outcome(for: track, text: &text)
    }
}

/// 求值前预处理过的条件：文本已规范化、相对天数已换算成绝对时刻。
struct CompiledRulePredicate: Sendable {
    private enum Test: Sendable {
        case genre(RuleTextOperator, String)
        case artist(RuleTextOperator, String)
        case addedOnOrAfter(Date)
        case addedBefore(Date)
        case playedOnOrAfter(Date)
        case playedBefore(Date)
        case playCount(RuleComparison, Int)
        case undeterminable
    }

    private let test: Test

    init(_ predicate: RulePredicate, now: Date) {
        guard predicate.isValid else {
            test = .undeterminable
            return
        }
        switch predicate {
        case .genre(let op, let text): test = .genre(op, RuleText.normalized(text))
        case .artist(let op, let text): test = .artist(op, RuleText.normalized(text))
        case .addedWithinLastDays(let days): test = .addedOnOrAfter(Self.cutoff(days: days, now: now))
        case .addedNotWithinLastDays(let days): test = .addedBefore(Self.cutoff(days: days, now: now))
        case .addedBefore(let date): test = .addedBefore(date)
        case .addedAfter(let date): test = .addedOnOrAfter(date)
        case .playedWithinLastDays(let days): test = .playedOnOrAfter(Self.cutoff(days: days, now: now))
        case .notPlayedWithinLastDays(let days): test = .playedBefore(Self.cutoff(days: days, now: now))
        case .playCount(let comparison, let threshold): test = .playCount(comparison, threshold)
        case .unsupported: test = .undeterminable
        }
    }

    func outcome(for track: RuleTrack, text: inout RuleTrackText) -> RuleOutcome {
        switch test {
        case .genre(let op, let needle):
            return Self.textOutcome(op, needle: needle, values: text.genres())
        case .artist(let op, let needle):
            let artist = text.artist()
            return Self.textOutcome(op, needle: needle, values: artist.isEmpty ? [] : [artist])
        case .addedOnOrAfter(let bound):
            return Self.judge(track.libraryAddedDate) { $0 >= bound }
        case .addedBefore(let bound):
            return Self.judge(track.libraryAddedDate) { $0 < bound }
        case .playedOnOrAfter(let bound):
            return Self.judge(track.lastPlayedDate) { $0 >= bound }
        case .playedBefore(let bound):
            return Self.judge(track.lastPlayedDate) { $0 < bound }
        case .playCount(let comparison, let threshold):
            return Self.judge(track.playCount) { comparison.holds($0, threshold) }
        case .undeterminable:
            return .unknown
        }
    }

    private static func cutoff(days: Int, now: Date) -> Date {
        now.addingTimeInterval(-Double(days) * 86_400)
    }

    /// 字段缺失 → 未知；否则按 `isMatch` 判断。
    private static func judge<Value>(_ value: Value?, _ isMatch: (Value) -> Bool) -> RuleOutcome {
        guard let value else { return .unknown }
        return isMatch(value) ? .match : .noMatch
    }

    /// `values` 为空 → 未知。
    private static func textOutcome(_ op: RuleTextOperator, needle: String, values: [String]) -> RuleOutcome {
        guard !values.isEmpty else { return .unknown }
        switch op {
        case .equals:
            return values.contains(needle) ? .match : .noMatch
        case .notEquals:
            return values.contains(needle) ? .noMatch : .match
        case .contains:
            return values.contains { $0.contains(needle) } ? .match : .noMatch
        }
    }
}
