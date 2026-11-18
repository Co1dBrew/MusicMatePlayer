import Foundation

/// 只追加集合的元素（收听日志、识曲记录、搜索记录）：能算出跨设备稳定的同步 ID 与记录时间。
public protocol SyncAppendOnlyElement: Codable, Sendable, Equatable {
    /// 同步 ID：同一条记录在每台设备上算出的值必须相同。存进集合后按存下的 ID 走，解码时不重算。
    var syncID: String { get }
    /// 记录时间：同一 ID 有多个版本时取较新的；早于集合的 `clearedBefore` 的记录丢掉。
    var syncDate: Date { get }
    /// 记录时间相同时的次级偏好，大的优先；默认 0。
    var syncPriority: Int { get }
}

extension SyncAppendOnlyElement {
    public var syncPriority: Int { 0 }
}

/// 只追加集合（FR-SYNC-01：收听日志、搜索与识曲记录只追加，按记录 ID 去重）。
///
/// - 合并：按 ID 求并集；同一 ID 两边的版本不同时，取 `syncDate` 较新的，再按 `syncPriority`、编码字节序裁决。
///   搜索记录的 ID 是规范化后的搜索词，所以同一个词只留一条、取较新的。
/// - 清除：`clearedBefore` 合并时取较晚者，早于它的记录丢掉——一台设备清除后，别的设备上的旧记录
///   合并进来也不会回来；清除之后新记的保留。保留期（如 180 天）也可以用 ``clear(before:)`` 表达。
public struct SyncAppendOnlySet<Element: SyncAppendOnlyElement>: Sendable, Equatable, Codable {
    /// 全部记录，按同步 ID。
    public private(set) var elements: [String: Element]
    /// 早于这个时间（毫秒）的记录都已清除；没清除过为 `nil`。
    public private(set) var clearedBefore: Date?

    public init() {
        elements = [:]
        clearedBefore = nil
    }

    public init(_ elements: some Sequence<Element>, clearedBefore: Date? = nil) {
        self.init()
        if let clearedBefore {
            clear(before: clearedBefore)
        }
        for element in elements {
            insert(element)
        }
    }

    public var count: Int { elements.count }

    /// 全部记录，新的在前（时间相同按 ID）。
    public var newestFirst: [Element] {
        elements
            .sorted { lhs, rhs in
                lhs.value.syncDate != rhs.value.syncDate ? lhs.value.syncDate > rhs.value.syncDate : lhs.key < rhs.key
            }
            .map(\.value)
    }

    public func contains(id: String) -> Bool {
        elements[id] != nil
    }

    /// 加一条；早于 `clearedBefore` 的不收。已有同 ID 的记录时按合并规则留一个版本。
    public mutating func insert(_ element: Element) {
        if let clearedBefore, element.syncDate < clearedBefore { return }
        let id = element.syncID
        elements[id] = elements[id].map { Self.preferred($0, element) } ?? element
    }

    /// 清除早于 `date` 的记录（“清除全部”传当前时间）。只会往后推，不会往前。
    public mutating func clear(before date: Date) {
        let cutoff = SyncTime.normalized(date)
        if let clearedBefore, clearedBefore >= cutoff { return }
        clearedBefore = cutoff
        elements = elements.filter { $0.value.syncDate >= cutoff }
    }

    public func merged(with other: SyncAppendOnlySet) -> SyncAppendOnlySet {
        var result = SyncAppendOnlySet()
        result.elements = elements.merging(other.elements) { Self.preferred($0, $1) }
        if let cutoff = [clearedBefore, other.clearedBefore].compactMap({ $0 }).max() {
            result.clear(before: cutoff)
        }
        return result
    }

    public mutating func merge(_ other: SyncAppendOnlySet) {
        self = merged(with: other)
    }

    /// 同一 ID 的两个版本留哪个：`syncDate` 较新的；相同取 `syncPriority` 大的；再相同按编码字节序。
    /// 先比时间保证“清除”与合并可交换（被清掉的版本不会比留下的版本新）。
    static func preferred(_ lhs: Element, _ rhs: Element) -> Element {
        if lhs == rhs { return lhs }
        if lhs.syncDate != rhs.syncDate { return lhs.syncDate > rhs.syncDate ? lhs : rhs }
        if lhs.syncPriority != rhs.syncPriority { return lhs.syncPriority > rhs.syncPriority ? lhs : rhs }
        return SyncTieBreak.isGreater(lhs, than: rhs) ? lhs : rhs
    }

    private enum CodingKeys: String, CodingKey {
        case elements, clearedBefore
    }

    /// 解码容错：解不开的记录跳过；按存下的 ID 读回，不重算。
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let raw = try container.decodeIfPresent([String: SyncLossy<Element>].self, forKey: .elements) ?? [:]
        elements = raw.compactMapValues(\.value)
        clearedBefore = nil
        if let milliseconds = try container.decodeIfPresent(Int64.self, forKey: .clearedBefore) {
            clear(before: SyncTime.date(milliseconds: milliseconds))
        }
    }

    /// `clearedBefore` 写成整数毫秒。元素自带的日期按编码器策略写，请用 ``SyncCoding``。
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(elements, forKey: .elements)
        try container.encodeIfPresent(clearedBefore.map(SyncTime.milliseconds), forKey: .clearedBefore)
    }
}

// MARK: - 派生 ID（不改模型）

extension ListeningEvent: SyncAppendOnlyElement {
    /// 同步 ID：开始时间（毫秒）+ 曲目首选键，如 `1763380000123|isrc:USAB12600001`。
    ///
    /// 收听日志本机存储（`ListeningLogStore`，默认 JSONEncoder）不截断日期，读回前后 ID 不变；
    /// 一台设备同一时刻只有一个收听会话，开始时间到毫秒再加曲目足以区分。记录写下后不改 `track`。
    public var syncID: String {
        "\(SyncTime.milliseconds(startAt))|\(track.preferredKey)"
    }

    public var syncDate: Date { startAt }

    /// 所在的月桶（见 ``SyncListeningBucket``）。
    public var syncBucketKey: String {
        SyncListeningBucket.key(for: startAt)
    }
}

extension RecognitionHistoryEntry: SyncAppendOnlyElement {
    /// 同步 ID：识别时间（整秒）+ 歌名 + 艺人，以 U+001F 分隔。
    ///
    /// 用整秒而不是毫秒：识曲记录本机存在 `JSONFileStore`（iso8601，只到秒），读回后毫秒就没了，
    /// 用毫秒会让同一条记录读回前后 ID 不同、同步后重复。一次识曲要好几秒，整秒足以区分。
    public var syncID: String {
        "\(SyncTime.milliseconds(syncDate) / 1000)\u{1F}\(title)\u{1F}\(artistName)"
    }

    /// 识别时间向下取整到秒（与本机存储精度一致）。
    public var syncDate: Date {
        SyncTime.wholeSeconds(date)
    }
}

extension SearchHistoryEntry: SyncAppendOnlyElement {
    /// 同步 ID：规范化后的搜索词（见 ``SyncSearchQuery``）——同一个词只留一条。
    public var syncID: String {
        SyncSearchQuery.key(for: query)
    }

    /// 搜索时间向下取整到秒（本机存在 `JSONFileStore`，只到秒）；同一个词取较新的。
    public var syncDate: Date {
        SyncTime.wholeSeconds(date)
    }

    /// 同一秒内挂了选择的优先（App 记选择时不改时间）。
    public var syncPriority: Int {
        selection == nil ? 0 : 1
    }
}

/// 搜索词规范化，与 App `SearchHistoryStore` 判断“同一个词”的规则一致：去首尾空白（含换行），
/// 不区分大小写（它用 `caseInsensitiveCompare`；这里用同一套大小写折叠，得到能当字典键的形式）。
public enum SyncSearchQuery {
    public static func key(for query: String) -> String {
        query
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: .caseInsensitive, locale: nil)
    }
}

/// 收听日志的月桶：每个月一条同步记录，键如 `listening-2026-11`。按事件开始时间的 UTC 年月，
/// 与 `ListeningLogStore` 的分文件规则（`2026-11.jsonl`）一致。
///
/// “清除全部收听日志”要作用到所有月份：App 宜另存一个全局的清除时间，合并任何月桶前先对它
/// ``SyncAppendOnlySet/clear(before:)``，免得离线设备上传本机不知道的旧月份桶。
public enum SyncListeningBucket {
    public static let prefix = "listening-"

    public static func key(for date: Date) -> String {
        let components = calendar.dateComponents([.year, .month], from: date)
        return prefix + padded(components.year ?? 0, width: 4) + "-" + padded(components.month ?? 1, width: 2)
    }

    /// 按月桶分组。
    public static func grouped(_ events: some Sequence<ListeningEvent>) -> [String: [ListeningEvent]] {
        Dictionary(grouping: events) { $0.syncBucketKey }
    }

    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }()

    private static func padded(_ value: Int, width: Int) -> String {
        let digits = String(value)
        return String(repeating: "0", count: max(0, width - digits.count)) + digits
    }
}
