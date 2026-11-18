import Foundation

/// 同步设置的值。复杂的设置（如天气位置）由 App 编成 JSON 放进 `.data`（可用 ``json(_:)`` / ``decoded(_:)``）。
///
/// 编码时用一个键标明类型（如 `{"bool": true}`、`{"double": 2}`），不靠 JSON 字面量猜类型：
/// `2.0` 不会读回成整数，`Data` 不会读回成字符串。
public enum SyncValue: Sendable, Hashable, Codable {
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case data(Data)

    public var boolValue: Bool? {
        guard case .bool(let value) = self else { return nil }
        return value
    }

    public var intValue: Int? {
        guard case .int(let value) = self else { return nil }
        return value
    }

    public var doubleValue: Double? {
        guard case .double(let value) = self else { return nil }
        return value
    }

    public var stringValue: String? {
        guard case .string(let value) = self else { return nil }
        return value
    }

    public var dataValue: Data? {
        guard case .data(let value) = self else { return nil }
        return value
    }

    /// 把任意可编码的值编成 `.data`（键排序，同一个值编出的字节相同，“值没变”的判断才可靠）。
    public static func json<T: Encodable>(_ value: T) throws -> SyncValue {
        try .data(SyncCoding.makeEncoder().encode(value))
    }

    /// 从 `.data` 解出值；不是 `.data` 时为 `nil`。
    public func decoded<T: Decodable>(_ type: T.Type) throws -> T? {
        guard let data = dataValue else { return nil }
        return try SyncCoding.makeDecoder().decode(type, from: data)
    }

    private enum CodingKeys: String, CodingKey {
        case bool, int, double, string, data
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let value = try container.decodeIfPresent(Bool.self, forKey: .bool) {
            self = .bool(value)
        } else if let value = try container.decodeIfPresent(Int.self, forKey: .int) {
            self = .int(value)
        } else if let value = try container.decodeIfPresent(Double.self, forKey: .double) {
            self = .double(value)
        } else if let value = try container.decodeIfPresent(String.self, forKey: .string) {
            self = .string(value)
        } else if let value = try container.decodeIfPresent(Data.self, forKey: .data) {
            self = .data(value)
        } else {
            throw DecodingError.dataCorrupted(DecodingError.Context(
                codingPath: decoder.codingPath,
                debugDescription: "SyncValue 没有认识的类型键"
            ))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .bool(let value): try container.encode(value, forKey: .bool)
        case .int(let value): try container.encode(value, forKey: .int)
        case .double(let value): try container.encode(value, forKey: .double)
        case .string(let value): try container.encode(value, forKey: .string)
        case .data(let value): try container.encode(value, forKey: .data)
        }
    }
}

/// 同步的设置（FR-SYNC-01）：按字段 LWW。两台设备改不同字段都保留；改同一字段取时间戳较晚的
/// （时间相同按设备标识，见 ``SyncStamp``）。字段键由 App 定义（字符串常量），这里不关心含义。
///
/// 首次开启同步时，本机已有的设置建议用较早的时间（如 `Date.distantPast`）写入，
/// 免得新设备上的默认值盖过别的设备上用户改过的设置。
public struct SyncSettingsState: Sendable, Hashable, Codable {
    public private(set) var fields: [String: LWWRegister<SyncValue>]

    public init(fields: [String: LWWRegister<SyncValue>] = [:]) {
        self.fields = fields
    }

    /// 字段的当前值；没有这个字段为 `nil`。
    public subscript(key: String) -> SyncValue? {
        fields[key]?.value
    }

    /// 本机修改一个字段（规则见 ``LWWRegister/set(_:at:origin:)``）。
    public mutating func set(_ value: SyncValue, for key: String, at date: Date, origin: String) {
        if fields[key] != nil {
            fields[key]?.set(value, at: date, origin: origin)
        } else {
            fields[key] = LWWRegister(value, modifiedAt: date, origin: origin)
        }
    }

    public func merged(with other: SyncSettingsState) -> SyncSettingsState {
        SyncSettingsState(fields: fields.merging(other.fields) { $0.merged(with: $1) })
    }

    public mutating func merge(_ other: SyncSettingsState) {
        self = merged(with: other)
    }

    private enum CodingKeys: String, CodingKey {
        case fields
    }

    /// 解码容错：解不开的字段（如以后的版本新增的值类型）跳过，其余照常读出。
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let raw = try container.decodeIfPresent([String: SyncLossy<LWWRegister<SyncValue>>].self, forKey: .fields) ?? [:]
        fields = raw.compactMapValues(\.value)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(fields, forKey: .fields)
    }
}
