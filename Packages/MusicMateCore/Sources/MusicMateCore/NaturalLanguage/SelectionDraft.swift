import Foundation

/// 端上模型根据用户的自然语言描述生成的选曲草稿（PRD FR-REC-04）。
///
/// 模型只生成条件与搜索词：草稿必须先经 ``SelectionDraftValidator/validate(_:)`` 校验、清洗，再展示给用户审核；
/// 搜索、保存与播放一律由用户触发。
///
/// 字段全是基本类型，便于 App 端用结构化生成填充（镜像成 `@Generable` 类型后逐字段转换），或从模型输出的 JSON 解码。
/// JSON 解码是宽松的：缺少的键取默认值；数字写成字符串、布尔写成字符串、单个值没包成数组等常见偏差会被接受；
/// 无法识别的内容不在解码阶段报错，而是留给校验器丢弃并写明原因。
public struct SelectionDraft: Sendable, Hashable, Codable {
    /// 一句话复述用户意图，展示给用户核对。
    public var summary: String
    /// 筛选条件，按 AND 组合；校验后最多保留 ``SelectionDraftValidator/maxConditions`` 个。
    public var conditions: [ConditionDraft]
    /// 给曲库搜索用的关键词；校验后最多保留 ``SelectionDraftValidator/maxSearchTerms`` 个。
    public var searchTerms: [String]
    /// 建议的歌单长度（歌曲数）；`nil` 表示没有建议。
    public var targetCount: Int?

    public init(
        summary: String = "",
        conditions: [ConditionDraft] = [],
        searchTerms: [String] = [],
        targetCount: Int? = nil
    ) {
        self.summary = summary
        self.conditions = conditions
        self.searchTerms = searchTerms
        self.targetCount = targetCount
    }

    private enum CodingKeys: String, CodingKey {
        case summary, conditions, searchTerms, targetCount
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        summary = container.lenientString(forKey: .summary) ?? ""
        targetCount = container.lenientInt(forKey: .targetCount)

        // 条件：数组里不是对象的元素记为缺少类型的条件，交给校验器说明；单个对象当作一个元素的数组。
        if var array = try? container.nestedUnkeyedContainer(forKey: .conditions) {
            var items: [ConditionDraft] = []
            while !array.isAtEnd {
                if let item = try? array.decode(ConditionDraft.self) {
                    items.append(item)
                } else if (try? array.decode(SkippedValue.self)) != nil {
                    items.append(ConditionDraft(kind: ""))
                } else {
                    break
                }
            }
            conditions = items
        } else if let single = try? container.decode(ConditionDraft.self, forKey: .conditions) {
            conditions = [single]
        } else {
            conditions = []
        }

        // 搜索词：数字按文本接受，其他类型的元素跳过；单个字符串当作一个元素的数组。
        if var array = try? container.nestedUnkeyedContainer(forKey: .searchTerms) {
            var items: [String] = []
            while !array.isAtEnd {
                if let text = try? array.decode(String.self) {
                    items.append(text)
                } else if let number = try? array.decode(Int.self) {
                    items.append(String(number))
                } else if (try? array.decode(SkippedValue.self)) == nil {
                    break
                }
            }
            searchTerms = items
        } else if let single = container.lenientString(forKey: .searchTerms) {
            searchTerms = [single]
        } else {
            searchTerms = []
        }
    }
}

/// 草稿中的一个筛选条件。各类型的含义与取反规则见 ``Kind``。
public struct ConditionDraft: Sendable, Hashable, Codable {
    /// 条件类型，取 ``Kind`` 的 `rawValue`（匹配时不区分大小写，忽略 `_`、`-` 与空格）；无法识别时由校验器丢弃并说明。
    public var kind: String
    /// 文本参数：`genre`、`artist` 用。
    public var textValue: String?
    /// 数值参数：天数（`addedWithinDays`、`notPlayedWithinDays`、`playedWithinDays`）
    /// 或播放次数（`minPlayCount`、`maxPlayCount`）。
    public var numberValue: Int?
    /// 是否对条件取反；`nil` 视为否。
    public var isNegated: Bool?

    public init(kind: String, textValue: String? = nil, numberValue: Int? = nil, isNegated: Bool? = nil) {
        self.kind = kind
        self.textValue = textValue
        self.numberValue = numberValue
        self.isNegated = isNegated
    }

    public init(_ kind: Kind, textValue: String? = nil, numberValue: Int? = nil, isNegated: Bool? = nil) {
        self.init(kind: kind.rawValue, textValue: textValue, numberValue: numberValue, isNegated: isNegated)
    }

    /// 草稿支持的条件类型。`rawValue` 即草稿里的 `kind`，可直接给结构化生成当候选值
    /// （如 `Kind.allCases.map(\.rawValue)`）。
    public enum Kind: String, Sendable, Hashable, CaseIterable {
        /// 流派包含 `textValue`；取反：没有一个流派名是 `textValue`。
        case genre
        /// 艺人名包含 `textValue`；取反：艺人名不是 `textValue`。
        case artist
        /// 最近 `numberValue` 天内加入资料库；取反：不是最近这些天加入的。
        case addedWithinDays
        /// 最近 `numberValue` 天未播放；取反：最近这些天播放过。
        case notPlayedWithinDays
        /// 最近 `numberValue` 天播放过；取反：最近这些天未播放。
        case playedWithinDays
        /// 播放次数 ≥ `numberValue`；取反：< `numberValue`。
        case minPlayCount
        /// 播放次数 ≤ `numberValue`；取反：> `numberValue`。
        case maxPlayCount

        /// 宽松匹配草稿里的类型字符串：不区分大小写，忽略 `_`、`-` 与空白。
        public init?(draftValue: String) {
            let key = String(draftValue.lowercased().filter { !$0.isWhitespace && $0 != "_" && $0 != "-" })
            guard let kind = Self.allCases.first(where: { $0.rawValue.lowercased() == key }) else { return nil }
            self = kind
        }

        /// 界面与说明文字里的名称。
        public var displayName: String {
            switch self {
            case .genre: "流派"
            case .artist: "艺人"
            case .addedWithinDays: "最近加入"
            case .notPlayedWithinDays: "最近未播放"
            case .playedWithinDays: "最近播放过"
            case .minPlayCount: "最少播放次数"
            case .maxPlayCount: "最多播放次数"
            }
        }
    }

    private enum CodingKeys: String, CodingKey {
        case kind, textValue, numberValue, isNegated
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        kind = container.lenientString(forKey: .kind) ?? ""
        textValue = container.lenientString(forKey: .textValue)
        numberValue = container.lenientInt(forKey: .numberValue)
        isNegated = container.lenientBool(forKey: .isNegated)
    }
}

/// 解码时用来跳过数组里无法识别的元素。
private struct SkippedValue: Decodable {
    init(from decoder: any Decoder) throws {}
}

private extension KeyedDecodingContainer {
    /// 字符串；整数按文本接受（艺人名可能是纯数字）。
    func lenientString(forKey key: Key) -> String? {
        if let text = try? decodeIfPresent(String.self, forKey: key) { return text }
        if let number = try? decodeIfPresent(Int.self, forKey: key) { return String(number) }
        return nil
    }

    /// 整数；接受小数（四舍五入）与数字字符串。极端值先收到 ±10⁹，再由校验器钳制到各自范围。
    func lenientInt(forKey key: Key) -> Int? {
        if let number = try? decodeIfPresent(Int.self, forKey: key) { return number }
        if let number = try? decodeIfPresent(Double.self, forKey: key) { return Self.integer(from: number) }
        if let text = try? decodeIfPresent(String.self, forKey: key) {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return Int(trimmed) ?? Double(trimmed).flatMap(Self.integer(from:))
        }
        return nil
    }

    /// 布尔；接受 0 / 1 与 "true" / "false" / "yes" / "no" 等字符串。
    func lenientBool(forKey key: Key) -> Bool? {
        if let flag = try? decodeIfPresent(Bool.self, forKey: key) { return flag }
        if let number = try? decodeIfPresent(Int.self, forKey: key) { return number != 0 }
        if let text = try? decodeIfPresent(String.self, forKey: key) {
            switch text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "true", "yes", "1": return true
            case "false", "no", "0": return false
            default: return nil
            }
        }
        return nil
    }

    static func integer(from number: Double) -> Int? {
        guard number.isFinite else { return nil }
        return Int(min(max(number.rounded(), -1e9), 1e9))
    }
}
