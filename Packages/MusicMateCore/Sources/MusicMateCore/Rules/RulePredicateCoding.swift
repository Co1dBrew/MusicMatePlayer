import Foundation

// RulePredicate 的 JSON 形如 {"kind":"playCount","op":"greaterThan","value":5}：
//   genre / artist   → op: equals | notEquals | contains，text
//   addedDate        → op: withinLastDays | notWithinLastDays（days），before | after（date）
//   lastPlayed       → op: withinLastDays | notWithinLastDays（days）
//   playCount        → op: RuleComparison 的 rawValue，value
//   listeningWeather → op: playedAtLeast，scene（WeatherScene 的 rawValue），value（次数下限）（1.4 起）
//
// 版本兼容：不认识的 kind / op、字段不全或不是对象时，解码为 .unsupported 并保留原始 JSON，
// 再编码时原样写回。这样旧版 App 打开新版写入的规则不会丢条件，也不会因为一个条件让整份规则文件解码失败。
// 1.4 之前的版本读到 listeningWeather 走的就是这条路；本版本读到不认识的情境（更新版本新增的）同样如此。

extension RulePredicate: Codable {
    private enum CodingKeys: String, CodingKey {
        case kind, op, text, days, date, value, scene
    }

    public init(from decoder: any Decoder) throws {
        if let known = try? Self.decodeKnown(from: decoder) {
            self = known
        } else {
            self = .unsupported(UnsupportedRulePredicate(raw: try RuleJSONValue(from: decoder)))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        if case .unsupported(let unsupported) = self {
            try unsupported.raw.encode(to: encoder)
            return
        }
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(field.rawValue, forKey: .kind)
        switch self {
        case .genre(let op, let text), .artist(let op, let text):
            try container.encode(op.rawValue, forKey: .op)
            try container.encode(text, forKey: .text)
        case .addedWithinLastDays(let days), .playedWithinLastDays(let days):
            try container.encode("withinLastDays", forKey: .op)
            try container.encode(days, forKey: .days)
        case .addedNotWithinLastDays(let days), .notPlayedWithinLastDays(let days):
            try container.encode("notWithinLastDays", forKey: .op)
            try container.encode(days, forKey: .days)
        case .addedBefore(let date):
            try container.encode("before", forKey: .op)
            try container.encode(date, forKey: .date)
        case .addedAfter(let date):
            try container.encode("after", forKey: .op)
            try container.encode(date, forKey: .date)
        case .playCount(let comparison, let threshold):
            try container.encode(comparison.rawValue, forKey: .op)
            try container.encode(threshold, forKey: .value)
        case .playedInScene(let scene, let minimum):
            try container.encode("playedAtLeast", forKey: .op)
            try container.encode(scene.rawValue, forKey: .scene)
            try container.encode(minimum, forKey: .value)
        case .unsupported:
            break
        }
    }

    /// 只认当前版本定义的条件；其他情况抛错，由调用方转成 ``unsupported(_:)``。
    private static func decodeKnown(from decoder: any Decoder) throws -> RulePredicate {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try container.decode(String.self, forKey: .kind)
        let op = try container.decode(String.self, forKey: .op)
        func days() throws -> Int { try container.decode(Int.self, forKey: .days) }
        func date() throws -> Date { try container.decode(Date.self, forKey: .date) }

        switch (RuleField(rawValue: kind), op) {
        case (.genre?, _), (.artist?, _):
            guard let textOperator = RuleTextOperator(rawValue: op) else { break }
            let text = try container.decode(String.self, forKey: .text)
            return kind == RuleField.genre.rawValue ? .genre(textOperator, text) : .artist(textOperator, text)
        case (.addedDate?, "withinLastDays"):
            return .addedWithinLastDays(try days())
        case (.addedDate?, "notWithinLastDays"):
            return .addedNotWithinLastDays(try days())
        case (.addedDate?, "before"):
            return .addedBefore(try date())
        case (.addedDate?, "after"):
            return .addedAfter(try date())
        case (.lastPlayed?, "withinLastDays"):
            return .playedWithinLastDays(try days())
        case (.lastPlayed?, "notWithinLastDays"):
            return .notPlayedWithinLastDays(try days())
        case (.playCount?, _):
            guard let comparison = RuleComparison(rawValue: op) else { break }
            return .playCount(comparison, try container.decode(Int.self, forKey: .value))
        case (.listeningWeather?, "playedAtLeast"):
            guard let scene = WeatherScene(rawValue: try container.decode(String.self, forKey: .scene)) else { break }
            return .playedInScene(scene, atLeast: try container.decode(Int.self, forKey: .value))
        default:
            break
        }
        throw DecodingError.dataCorruptedError(
            forKey: .kind, in: container, debugDescription: "不支持的条件：\(kind) / \(op)"
        )
    }
}

/// 当前版本无法解释的条件，保留原始 JSON 以便原样写回。
public struct UnsupportedRulePredicate: Sendable, Hashable {
    let raw: RuleJSONValue

    init(raw: RuleJSONValue) {
        self.raw = raw
    }

    /// 原始 JSON 中的 `kind`（若有），供界面提示"此条件需要更新版本的 App"。
    public var kind: String? {
        guard case .object(let object) = raw, case .string(let kind)? = object["kind"] else { return nil }
        return kind
    }
}

/// 任意 JSON 值，用于原样保留不认识的条件。
enum RuleJSONValue: Sendable, Hashable, Codable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([RuleJSONValue])
    case object([String: RuleJSONValue])

    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([RuleJSONValue].self) {
            self = .array(value)
        } else {
            self = .object(try container.decode([String: RuleJSONValue].self))
        }
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }
}
