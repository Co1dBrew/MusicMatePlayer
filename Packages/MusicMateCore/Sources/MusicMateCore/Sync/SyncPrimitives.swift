import Foundation

// FR-SYNC-01：iCloud 同步的可合并状态。
//
// 每个同步对象在 CloudKit 里是一条记录，内容是本目录的某种“可合并状态”。两台设备离线各改各的，
// 联网后用 `merged(with:)` 合并：结果与合并顺序无关（交换律、结合律、幂等），不丢数据；
// 删除用墓碑，不靠删记录。传输（CloudKit）不在这里。
//
// 时间约定（所有同步类型通用）：
// - 修改时间就近取整到毫秒；编码成自 1970 年起的整数毫秒，不受编码器日期策略影响
//   （`JSONFileStore` 的 iso8601 只到秒，这里的时间照样保住毫秒，往返前后完全相等）。
// - 并列裁决：先比时间，时间相同比设备标识 `origin`（字典序，大者胜）；再相同（同一设备同一毫秒
//   写了不同的值，正常不会发生）比值的编码字节，任何情况下合并都是确定的。

// MARK: - 时间戳

/// 同步时间戳：修改时间（毫秒）+ 设备标识。先比时间，时间相同比 `origin` 的字典序。
public struct SyncStamp: Sendable, Hashable, Comparable {
    /// 修改时间，已就近取整到毫秒。
    public let date: Date
    /// 做出修改的设备标识（App 为每台设备生成一个固定值，如首次开启同步时生成的 UUID 字符串）。
    public let origin: String

    public init(date: Date, origin: String) {
        self.date = SyncTime.normalized(date)
        self.origin = origin
    }

    public static func < (lhs: SyncStamp, rhs: SyncStamp) -> Bool {
        lhs.date != rhs.date ? lhs.date < rhs.date : lhs.origin < rhs.origin
    }
}

// MARK: - LWW 寄存器

/// 最后写入者胜（LWW）的寄存器：一个值和它的修改时间戳。合并取时间戳较晚的一方（并列裁决见文件头）。
public struct LWWRegister<Value: Codable & Sendable & Equatable>: Sendable, Equatable, Codable {
    public private(set) var value: Value
    /// 修改时间，已就近取整到毫秒。
    public private(set) var modifiedAt: Date
    /// 做出这次修改的设备标识。
    public private(set) var origin: String

    public init(_ value: Value, modifiedAt: Date, origin: String) {
        self.value = value
        self.modifiedAt = SyncTime.normalized(modifiedAt)
        self.origin = origin
    }

    public var stamp: SyncStamp { SyncStamp(date: modifiedAt, origin: origin) }

    /// 本机修改。
    ///
    /// - 值没变时什么也不做（不刷新时间，免得无意义地盖过别处较新的修改）。
    /// - 本机时钟落后于现有值的修改时间时，取现有值 + 1 毫秒：用户在这台设备上看到某个值之后做的修改，
    ///   总要盖过这个值。
    public mutating func set(_ newValue: Value, at date: Date, origin newOrigin: String) {
        guard newValue != value else { return }
        modifiedAt = SyncTime.normalized(max(date, modifiedAt.addingTimeInterval(0.001)))
        value = newValue
        origin = newOrigin
    }

    public func merged(with other: LWWRegister) -> LWWRegister {
        other.wins(over: self) ? other : self
    }

    public mutating func merge(_ other: LWWRegister) {
        self = merged(with: other)
    }

    /// 时间较晚者胜；时间相同 `origin` 大者胜；再相同按值的编码字节序（大者胜）。
    func wins(over other: LWWRegister) -> Bool {
        if modifiedAt != other.modifiedAt { return modifiedAt > other.modifiedAt }
        if origin != other.origin { return origin > other.origin }
        guard value != other.value else { return false }
        return SyncTieBreak.isGreater(value, than: other.value)
    }

    private enum CodingKeys: String, CodingKey {
        case value, modifiedAt, origin
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        value = try container.decode(Value.self, forKey: .value)
        modifiedAt = try SyncTime.date(milliseconds: container.decode(Int64.self, forKey: .modifiedAt))
        origin = try container.decode(String.self, forKey: .origin)
    }

    /// `modifiedAt` 写成整数毫秒。
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(value, forKey: .value)
        try container.encode(SyncTime.milliseconds(modifiedAt), forKey: .modifiedAt)
        try container.encode(origin, forKey: .origin)
    }
}

extension LWWRegister: Hashable where Value: Hashable {}

// MARK: - 墓碑

/// 删除标记：删除时间（毫秒）+ 设备标识。同一对象的两个墓碑合并时取时间戳较晚的一个。
public struct SyncTombstone: Sendable, Hashable, Codable {
    /// 删除时间，已就近取整到毫秒。
    public let deletedAt: Date
    public let origin: String

    public init(deletedAt: Date, origin: String) {
        self.deletedAt = SyncTime.normalized(deletedAt)
        self.origin = origin
    }

    public var stamp: SyncStamp { SyncStamp(date: deletedAt, origin: origin) }

    public func merged(with other: SyncTombstone) -> SyncTombstone {
        other.stamp > stamp ? other : self
    }

    private enum CodingKeys: String, CodingKey {
        case deletedAt, origin
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        deletedAt = try SyncTime.date(milliseconds: container.decode(Int64.self, forKey: .deletedAt))
        origin = try container.decode(String.self, forKey: .origin)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(SyncTime.milliseconds(deletedAt), forKey: .deletedAt)
        try container.encode(origin, forKey: .origin)
    }
}

// MARK: - 整条 LWW

/// 整条按 LWW 同步的值（智能歌单规则、同步到 Apple Music 的记录、“猜你喜欢”的记忆等）。
///
/// 删除也是一次写入（值为 `nil` 的墓碑），同样按时间戳裁决：删除之后又有较晚的写入，值会回来；
/// 写入之后又有较晚的删除，就是删除状态。（歌单不同：歌单删除胜出，见 ``SyncPlaylistState``。）
public struct SyncWholeValue<Value: Codable & Sendable & Equatable>: Sendable, Equatable, Codable {
    public private(set) var register: LWWRegister<Value?>

    public init(_ value: Value, modifiedAt: Date, origin: String) {
        register = LWWRegister<Value?>(value, modifiedAt: modifiedAt, origin: origin)
    }

    private init(register: LWWRegister<Value?>) {
        self.register = register
    }

    /// 当前值；已删除为 `nil`。
    public var value: Value? { register.value }
    public var isDeleted: Bool { register.value == nil }
    public var modifiedAt: Date { register.modifiedAt }
    public var origin: String { register.origin }

    public mutating func set(_ value: Value, at date: Date, origin: String) {
        register.set(value, at: date, origin: origin)
    }

    public mutating func delete(at date: Date, origin: String) {
        register.set(nil, at: date, origin: origin)
    }

    public func merged(with other: SyncWholeValue) -> SyncWholeValue {
        SyncWholeValue(register: register.merged(with: other.register))
    }

    public mutating func merge(_ other: SyncWholeValue) {
        self = merged(with: other)
    }

    /// 与 ``LWWRegister`` 相同的格式（删除时 `value` 为 `null`）。
    public init(from decoder: any Decoder) throws {
        register = try LWWRegister<Value?>(from: decoder)
    }

    public func encode(to encoder: any Encoder) throws {
        try register.encode(to: encoder)
    }
}

extension SyncWholeValue: Hashable where Value: Hashable {}

// MARK: - 编码

/// 同步状态的编解码器：键排序（同一状态编出的字节相同），日期用默认策略（不截断）。
///
/// 同步类型自己的时间已写成整数毫秒、不受日期策略影响；但只追加集合里的元素（如 `ListeningEvent`）
/// 自带 `Date`，传输时请用这里的编解码器，不要用 iso8601（会截到秒）。
public enum SyncCoding {
    public static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    public static func makeDecoder() -> JSONDecoder {
        JSONDecoder()
    }
}

// MARK: - 内部工具

/// 毫秒取整与换算。就近取整（不是截断）：已取整的时间再取整不变，编码往返完全相等。
enum SyncTime {
    private static let limit: Double = 9_000_000_000_000_000

    static func milliseconds(_ date: Date) -> Int64 {
        let milliseconds = (date.timeIntervalSince1970 * 1000).rounded()
        guard milliseconds.isFinite else { return 0 }
        return Int64(min(max(milliseconds, -limit), limit))
    }

    static func date(milliseconds: Int64) -> Date {
        Date(timeIntervalSince1970: Double(milliseconds) / 1000)
    }

    static func normalized(_ date: Date) -> Date {
        Self.date(milliseconds: milliseconds(date))
    }

    /// 向下取整到秒（与 iso8601 存储读回的精度一致）。
    static func wholeSeconds(_ date: Date) -> Date {
        Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded(.down))
    }
}

/// 最后一级的确定性裁决：比较值的编码字节（键排序的 JSON）。
enum SyncTieBreak {
    static func isGreater<T: Encodable>(_ lhs: T, than rhs: T) -> Bool {
        bytes(of: rhs).lexicographicallyPrecedes(bytes(of: lhs))
    }

    private static func bytes<T: Encodable>(of value: T) -> Data {
        (try? SyncCoding.makeEncoder().encode(value)) ?? Data(String(describing: value).utf8)
    }
}

/// 可合并的类型（内部用，便于合并可选值）。
protocol SyncJoinable {
    func merged(with other: Self) -> Self
}

extension LWWRegister: SyncJoinable {}
extension SyncTombstone: SyncJoinable {}

/// 合并两个可选值：`nil` 视为“什么都没有”。
func syncJoin<T: SyncJoinable>(_ lhs: T?, _ rhs: T?) -> T? {
    guard let lhs else { return rhs }
    guard let rhs else { return lhs }
    return lhs.merged(with: rhs)
}

/// 容错解码：解不开（如以后的版本写入、本版本不认识的内容）时为 `nil`，由调用方跳过这一项。
struct SyncLossy<Wrapped: Decodable>: Decodable {
    let value: Wrapped?

    init(from decoder: any Decoder) {
        value = try? Wrapped(from: decoder)
    }
}
