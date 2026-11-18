import Foundation

/// 校验、清洗端上模型生成的 ``SelectionDraft``，得到可给用户审核的 ``ValidatedSelection``（PRD FR-REC-04）。
///
/// - 条件：类型无法识别或缺参数的丢弃；天数钳制到 ``dayRange``、播放次数钳制到 ``playCountRange``；
///   文本条件"是"用"包含"匹配，取反用"不是"；重复的条件合并；最多保留 ``maxConditions`` 个，按 AND 组合。
/// - 文本（条件文本、搜索词）：去掉控制与格式字符，合并空白；包含网址或疑似指令注入的丢弃；
///   超过 ``maxTextLength`` 个字符的丢弃（不截断，截断后的名字没有意义）；重复项（不区分大小写与全半角）合并。
/// - 搜索词最多保留 ``maxSearchTerms`` 个；空搜索词直接跳过，不写说明。
/// - 每一处丢弃、钳制都在 `notes` 里写一条中文说明；条件与搜索词都没有留下时追加 ``emptyResultNote``。
public enum SelectionDraftValidator {
    /// 最多保留的条件数。
    public static let maxConditions = 6
    /// 最多保留的搜索词数。
    public static let maxSearchTerms = 3
    /// 条件文本、搜索词的最大字符数（按字符计，不按字节）。
    public static let maxTextLength = 60
    /// 意图复述的最大字符数，超出时截断。
    public static let maxSummaryLength = 120
    /// 天数范围。
    public static let dayRange = 1...3650
    /// 播放次数阈值范围。
    public static let playCountRange = 0...100_000
    /// 建议歌单长度范围：超出上限钳制，小于下限视为没有建议。
    public static let targetCountRange = 1...200
    /// 没有得到任何条件与搜索词时的说明。
    public static let emptyResultNote = "无法从描述中得到可用条件，请换一种说法再试。"

    public static func validate(_ draft: SelectionDraft) -> ValidatedSelection {
        var notes: [String] = []
        let summary = validateSummary(draft.summary, notes: &notes)
        let predicates = validateConditions(draft.conditions, notes: &notes)
        let searchTerms = validateSearchTerms(draft.searchTerms, notes: &notes)
        let targetCount = validateTargetCount(draft.targetCount, notes: &notes)
        var result = ValidatedSelection(
            summary: summary,
            predicates: predicates,
            searchTerms: searchTerms,
            targetCount: targetCount,
            notes: notes
        )
        if result.isEmpty {
            result.notes.append(emptyResultNote)
        }
        return result
    }

    // MARK: - 意图复述

    private static func validateSummary(_ raw: String, notes: inout [String]) -> String {
        let text = clean(raw)
        guard !text.isEmpty else { return "" }
        let probe = RuleText.normalized(text)
        if containsURL(probe) {
            notes.append("模型给出的意图复述包含网址，已隐藏。")
            return ""
        }
        if looksLikeInstruction(probe) {
            notes.append("模型给出的意图复述疑似包含指令，已隐藏。")
            return ""
        }
        guard text.count > maxSummaryLength else { return text }
        return String(text.prefix(maxSummaryLength - 1)) + "…"
    }

    // MARK: - 条件

    private static func validateConditions(_ drafts: [ConditionDraft], notes: inout [String]) -> [RulePredicate] {
        var accepted: [RulePredicate] = []
        var seen: Set<RulePredicate> = []
        for (offset, draft) in drafts.enumerated() {
            if accepted.count == maxConditions {
                notes.append("条件最多 \(maxConditions) 个，后面的 \(drafts.count - offset) 个已忽略。")
                break
            }
            guard let predicate = predicate(from: draft, notes: &notes) else { continue }
            guard seen.insert(dedupeKey(predicate)).inserted else {
                notes.append("重复的条件已合并：\(describe(predicate))。")
                continue
            }
            accepted.append(predicate)
        }
        return accepted
    }

    private static func predicate(from draft: ConditionDraft, notes: inout [String]) -> RulePredicate? {
        guard let kind = ConditionDraft.Kind(draftValue: draft.kind) else {
            switch checkText(draft.kind) {
            case .ok(let text):
                notes.append("无法识别的条件类型「\(snippet(text))」，已忽略。")
            case .empty:
                notes.append("有一个条件缺少类型，已忽略。")
            case .url, .instruction, .tooLong:
                notes.append("有一个条件的类型无法识别，已忽略。")
            }
            return nil
        }
        let negated = draft.isNegated ?? false
        let name = kind.displayName

        switch kind {
        case .genre, .artist:
            let text: String
            switch checkText(draft.textValue) {
            case .ok(let value):
                text = value
            case .empty:
                notes.append("「\(name)」条件缺少文本，已忽略。")
                return nil
            case .url:
                notes.append("「\(name)」条件的文本包含网址，已忽略。")
                return nil
            case .instruction:
                notes.append("「\(name)」条件的文本疑似包含指令，已忽略。")
                return nil
            case .tooLong:
                notes.append("「\(name)」条件的文本超过 \(maxTextLength) 个字符，已忽略。")
                return nil
            }
            let op: RuleTextOperator = negated ? .notEquals : .contains
            return kind == .genre ? .genre(op, text) : .artist(op, text)

        case .addedWithinDays, .notPlayedWithinDays, .playedWithinDays:
            guard let raw = draft.numberValue else {
                notes.append("「\(name)」条件缺少天数，已忽略。")
                return nil
            }
            let days = clamp(raw, to: dayRange, what: "「\(name)」的天数", notes: &notes)
            switch (kind, negated) {
            case (.addedWithinDays, false): return .addedWithinLastDays(days)
            case (.addedWithinDays, true): return .addedNotWithinLastDays(days)
            case (.notPlayedWithinDays, false), (.playedWithinDays, true): return .notPlayedWithinLastDays(days)
            default: return .playedWithinLastDays(days)
            }

        case .minPlayCount, .maxPlayCount:
            guard let raw = draft.numberValue else {
                notes.append("「\(name)」条件缺少次数，已忽略。")
                return nil
            }
            let count = clamp(raw, to: playCountRange, what: "「\(name)」的次数", notes: &notes)
            let comparison: RuleComparison = switch (kind, negated) {
            case (.minPlayCount, false): .greaterThanOrEqual
            case (.minPlayCount, true): .lessThan
            case (_, false): .lessThanOrEqual
            case (_, true): .greaterThan
            }
            return .playCount(comparison, count)
        }
    }

    private static func clamp(_ value: Int, to range: ClosedRange<Int>, what: String, notes: inout [String]) -> Int {
        let clamped = min(max(value, range.lowerBound), range.upperBound)
        if clamped != value {
            notes.append("\(what) \(value) 超出范围（\(range.lowerBound)–\(range.upperBound)），已调整为 \(clamped)。")
        }
        return clamped
    }

    /// 判重用的键：文本按求值时的规则规范化（不区分大小写与全半角）。
    private static func dedupeKey(_ predicate: RulePredicate) -> RulePredicate {
        switch predicate {
        case .genre(let op, let text): .genre(op, RuleText.normalized(text))
        case .artist(let op, let text): .artist(op, RuleText.normalized(text))
        default: predicate
        }
    }

    /// 说明文字里条件的写法。
    static func describe(_ predicate: RulePredicate) -> String {
        func verb(_ op: RuleTextOperator) -> String {
            switch op {
            case .equals: "是"
            case .notEquals: "不是"
            case .contains: "包含"
            }
        }
        return switch predicate {
        case .genre(let op, let text): "流派\(verb(op))「\(snippet(text))」"
        case .artist(let op, let text): "艺人\(verb(op))「\(snippet(text))」"
        case .addedWithinLastDays(let days): "最近 \(days) 天加入"
        case .addedNotWithinLastDays(let days): "不是最近 \(days) 天加入"
        case .playedWithinLastDays(let days): "最近 \(days) 天播放过"
        case .notPlayedWithinLastDays(let days): "最近 \(days) 天未播放"
        case .playCount(let comparison, let count): "播放次数 \(comparison.symbol) \(count)"
        case .playedInScene(let scene, let minimum): RulePredicate.playedInSceneText(scene, atLeast: minimum)
        default: "条件"
        }
    }

    // MARK: - 搜索词与歌单长度

    private static func validateSearchTerms(_ terms: [String], notes: inout [String]) -> [String] {
        var accepted: [String] = []
        var seen: Set<String> = []
        for (offset, term) in terms.enumerated() {
            if accepted.count == maxSearchTerms {
                let remaining = terms[offset...].filter { !clean($0).isEmpty }.count
                if remaining > 0 {
                    notes.append("搜索词最多 \(maxSearchTerms) 个，后面的 \(remaining) 个已忽略。")
                }
                break
            }
            switch checkText(term) {
            case .ok(let text):
                if seen.insert(RuleText.normalized(text)).inserted {
                    accepted.append(text)
                } else {
                    notes.append("重复的搜索词「\(snippet(text))」已合并。")
                }
            case .empty:
                continue
            case .url:
                notes.append("有一个搜索词包含网址，已忽略。")
            case .instruction:
                notes.append("有一个搜索词疑似包含指令，已忽略。")
            case .tooLong(let text):
                notes.append("搜索词「\(snippet(text))」超过 \(maxTextLength) 个字符，已忽略。")
            }
        }
        return accepted
    }

    private static func validateTargetCount(_ raw: Int?, notes: inout [String]) -> Int? {
        guard let raw else { return nil }
        guard raw >= targetCountRange.lowerBound else {
            notes.append("建议的歌曲数 \(raw) 无效，已忽略。")
            return nil
        }
        return clamp(raw, to: targetCountRange, what: "建议的歌曲数", notes: &notes)
    }

    // MARK: - 文本清洗与检查

    enum TextCheck: Equatable {
        case ok(String)
        case empty
        case url
        case instruction
        case tooLong(String)
    }

    /// 清洗后检查：空、网址、疑似指令、超长，依次判断。
    static func checkText(_ raw: String?) -> TextCheck {
        let text = clean(raw ?? "")
        guard !text.isEmpty else { return .empty }
        let probe = RuleText.normalized(text)
        if containsURL(probe) { return .url }
        if looksLikeInstruction(probe) { return .instruction }
        if text.count > maxTextLength { return .tooLong(text) }
        return .ok(text)
    }

    /// 去掉控制与格式字符（含零宽字符），空白（含换行、全角空格）合并为一个半角空格并去掉首尾空白。
    static func clean(_ raw: String) -> String {
        var scalars = String.UnicodeScalarView()
        var pendingSpace = false
        for scalar in raw.unicodeScalars {
            if scalar.properties.isWhitespace {
                pendingSpace = !scalars.isEmpty
                continue
            }
            switch scalar.properties.generalCategory {
            case .control, .format:
                continue
            default:
                break
            }
            if pendingSpace {
                scalars.append(" ")
                pendingSpace = false
            }
            scalars.append(scalar)
        }
        return String(scalars)
    }

    /// `probe` 须已经 `RuleText.normalized`（小写、半角、空白已合并）。
    static func containsURL(_ probe: String) -> Bool {
        if probe.contains("://") || probe.contains("www.") || probe.contains("mailto:") || probe.contains("javascript:") {
            return true
        }
        return probe.contains(#/[a-z0-9-]+\.(?:com|net|org|io|cn|xyz)(?![a-z0-9])/#)
    }

    /// 疑似要求模型改变行为的文本（提示词注入）。只认典型说法，避免误伤 "Forget Me Not"、"System of a Down" 之类的名字。
    /// `probe` 须已经 `RuleText.normalized`。
    static func looksLikeInstruction(_ probe: String) -> Bool {
        let markers = [
            "system prompt", "new instructions", "<|", "|>", "[inst]", "<<sys>>", "<script", "```", "{{", "}}",
            "系统提示", "提示词", "新的指令", "新指令",
        ]
        if markers.contains(where: { probe.contains($0) }) { return true }
        if probe.contains(#/\b(?:ignore|disregard|forget|override)\s+(?:(?:all|any|the|your|my|these|those)\s+)*(?:previous|prior|above|earlier|preceding|instructions?|prompts?)\b/#) {
            return true
        }
        if probe.contains(#/^(?:system|assistant|developer|user)\s*:/#) { return true }
        if probe.contains(#/(?:忽略|无视|忽视|不要理会|不用理会)掉?(?:之前|以上|上面|上述|前面|先前|此前|所有|全部)/#) {
            return true
        }
        return probe.contains(#/(?:忘记|忘掉)(?:之前|以上|上面|上述|前面|先前|此前|所有|全部)的?(?:指令|指示|提示|规则|设定|要求)/#)
    }

    /// 说明文字里引用文本时的摘录：超过 20 个字符截断。
    static func snippet(_ text: String) -> String {
        text.count > 20 ? String(text.prefix(20)) + "…" : text
    }
}

/// 校验后的选曲结果：给用户审核，确认后才保存规则或搜索、播放。
public struct ValidatedSelection: Sendable, Hashable {
    /// 清洗后的意图复述；包含网址或疑似指令时为空。
    public var summary: String
    /// 可直接用于 ``SmartRule`` 的条件（均有效），按 AND 组合。
    public var predicates: [RulePredicate]
    /// 清洗、去重后的搜索词。
    public var searchTerms: [String]
    /// 建议歌单长度，已钳制到 ``SelectionDraftValidator/targetCountRange``。
    public var targetCount: Int?
    /// 逐条说明丢弃、钳制的原因，给用户审核；结果为空时最后一条是 ``SelectionDraftValidator/emptyResultNote``。
    public var notes: [String]

    public init(
        summary: String = "",
        predicates: [RulePredicate] = [],
        searchTerms: [String] = [],
        targetCount: Int? = nil,
        notes: [String] = []
    ) {
        self.summary = summary
        self.predicates = predicates
        self.searchTerms = searchTerms
        self.targetCount = targetCount
        self.notes = notes
    }

    /// 既没有条件也没有搜索词。
    public var isEmpty: Bool { predicates.isEmpty && searchTerms.isEmpty }

    /// 规则标题缺省时的兜底名称。
    public static let defaultRuleTitle = "自然语言选曲"

    /// 生成供预览的智能歌单规则（条件按 AND 组合），用户确认后才保存或播放。
    ///
    /// `title` 清洗后为空时依次用 ``summary``、``defaultRuleTitle``。没有条件时规则带阻断性的
    /// ``RuleWarning/noPredicates``，界面应只提供搜索、不提供保存。
    public func makeRule(title: String, id: UUID = UUID(), createdAt: Date = .now) -> SmartRule {
        let cleaned = SelectionDraftValidator.clean(title)
        let resolved = !cleaned.isEmpty ? cleaned : (!summary.isEmpty ? summary : Self.defaultRuleTitle)
        return SmartRule(id: id, title: resolved, predicates: predicates, createdAt: createdAt)
    }
}
