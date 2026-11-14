import Foundation

/// 本地保存的智能歌单规则（PRD 12.2 SmartRule）。只存本机，用户可编辑、删除。
///
/// 规则本身只是条件；"动态规则视图"每次用 ``RuleEvaluator`` 重新计算，写入 Apple Music 歌单见 ``SyncPlanner``。
public struct SmartRule: Sendable, Hashable, Identifiable, Codable {
    /// 当前格式版本。
    public static let currentSchemaVersion = 1

    public var id: UUID
    /// 规则名称（同步时用作歌单名）。
    public var title: String
    /// 条件，按 AND 组合（首版不支持 OR 与嵌套）。
    public var predicates: [RulePredicate]
    public var createdAt: Date
    /// 上次求值时间；`nil` 表示尚未求值。
    public var lastEvaluatedAt: Date?
    /// 写入时的格式版本；旧数据缺失时按 1 处理，读出后原样保留（不降级）。
    public var schemaVersion: Int

    public init(
        id: UUID = UUID(),
        title: String,
        predicates: [RulePredicate],
        createdAt: Date = .now,
        lastEvaluatedAt: Date? = nil,
        schemaVersion: Int = SmartRule.currentSchemaVersion
    ) {
        self.id = id
        self.title = title
        self.predicates = predicates
        self.createdAt = createdAt
        self.lastEvaluatedAt = lastEvaluatedAt
        self.schemaVersion = schemaVersion
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, predicates, createdAt, lastEvaluatedAt, schemaVersion
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        title = try container.decode(String.self, forKey: .title)
        predicates = try container.decodeIfPresent([RulePredicate].self, forKey: .predicates) ?? []
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        lastEvaluatedAt = try container.decodeIfPresent(Date.self, forKey: .lastEvaluatedAt)
        schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
    }

    /// 规则警告，见 ``RuleWarning/warnings(for:)``。
    public var warnings: [RuleWarning] { RuleWarning.warnings(for: predicates) }

    /// 是否有应阻止保存、同步的问题（没有条件、条件无效或无法识别）。
    public var hasBlockingWarnings: Bool { warnings.contains(where: \.isBlocking) }
}

/// 规则相关本地存储的错误。
public enum RuleStoreError: Error, Sendable, Hashable {
    /// 文件存在但当前读不了（如设备尚未解锁）：为免覆盖已有数据而拒绝写入，稍后重试。
    case unreadable
    /// 已存在同 id 的规则。
    case duplicateID
    /// 找不到要更新的规则。
    case notFound
}

extension StoreKey {
    /// 智能歌单规则（``SmartRuleStore``）。
    public static let smartRules = StoreKey(rawValue: "smartRules")
    /// 规则歌单同步记录（``PlaylistSyncRecordStore``）。
    public static let playlistSyncRecords = StoreKey(rawValue: "playlistSyncRecords")
}

/// 智能歌单规则的本地存储（经 ``JSONFileStore``，键 ``StoreKey/smartRules``）。
///
/// - 读取：文件损坏时回退为空，损坏文件由 `JSONFileStore` 隔离保留；文件读不了时也返回空。
/// - 写入：读改写在锁内完成；文件存在却读不了时抛 ``RuleStoreError/unreadable``，绝不覆盖原文件。
/// - 同步文件 I/O（规则很少），可在任意线程调用。
public final class SmartRuleStore: @unchecked Sendable {
    private let file: VersionedListFile<SmartRule>
    private let lock = NSLock()

    public init(fileStore: JSONFileStore) {
        file = VersionedListFile(fileStore: fileStore, key: .smartRules, version: 1)
    }

    /// 全部规则，按 `createdAt` 升序（相同时按 id）。
    public func all() -> [SmartRule] {
        lock.withLock {
            file.read().sorted { ($0.createdAt, $0.id.uuidString) < ($1.createdAt, $1.id.uuidString) }
        }
    }

    /// 按 id 查找规则。
    public func rule(id: UUID) -> SmartRule? {
        lock.withLock { file.read().first { $0.id == id } }
    }

    /// 新增规则；已有同 id 时抛 ``RuleStoreError/duplicateID``。
    public func add(_ rule: SmartRule) throws {
        try lock.withLock {
            try file.modify { rules in
                guard !rules.contains(where: { $0.id == rule.id }) else { throw RuleStoreError.duplicateID }
                rules.append(rule)
            }
        }
    }

    /// 按 id 整体替换规则；找不到时抛 ``RuleStoreError/notFound``。
    public func update(_ rule: SmartRule) throws {
        try lock.withLock {
            try file.modify { rules in
                guard let index = rules.firstIndex(where: { $0.id == rule.id }) else { throw RuleStoreError.notFound }
                rules[index] = rule
            }
        }
    }

    /// 删除规则，返回是否确有删除。不会连带删除同步记录，见 ``PlaylistSyncRecordStore/removeAll(forRule:)``。
    @discardableResult
    public func delete(id: UUID) throws -> Bool {
        try lock.withLock {
            try file.modify { rules in
                let countBefore = rules.count
                rules.removeAll { $0.id == id }
                return rules.count != countBefore
            }
        }
    }
}

/// 带版本号的列表文件 `{"version": n, "items": [...]}`：读改写，文件存在却读不了时拒绝覆盖。调用方负责加锁。
struct VersionedListFile<Element: Codable & Sendable>: Sendable {
    private struct Payload: Codable {
        var version: Int
        var items: [Element]
    }

    let fileStore: JSONFileStore
    let key: StoreKey
    let version: Int

    /// 全部条目；文件不存在、读不了或已损坏（已被隔离）时为空。
    func read() -> [Element] {
        fileStore.load(Payload.self, forKey: key)?.items ?? []
    }

    /// 读出、修改、写回。文件存在却读不了时抛 ``RuleStoreError/unreadable``、不覆盖；`body` 抛错时不写回。
    /// 文件损坏时 `JSONFileStore` 已把它隔离，按空列表继续。
    func modify<T>(_ body: (inout [Element]) throws -> T) throws -> T {
        var items: [Element]
        if let payload = fileStore.load(Payload.self, forKey: key) {
            items = payload.items
        } else if fileStore.exists(forKey: key) {
            throw RuleStoreError.unreadable
        } else {
            items = []
        }
        let result = try body(&items)
        try fileStore.save(Payload(version: version, items: items), forKey: key)
        return result
    }
}
