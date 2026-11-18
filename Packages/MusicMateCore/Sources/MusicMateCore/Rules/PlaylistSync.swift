import CryptoKit
import Foundation

/// 规则歌单的同步方式（PRD FR-LIB-02 同步语义，由 M0 能力矩阵二选一）。两种方式都只操作本 App 创建的歌单。
public enum PlaylistSyncMode: String, Sendable, Hashable, Codable, CaseIterable {
    /// 分支 A：用当前命中结果替换歌单内容（"同步后与规则一致"）。
    case replace
    /// 分支 B：只追加新命中的歌曲，不移除已不匹配的（"只增不减"）。
    case append
}

/// 一次成功同步的记录（PRD 12.2 PlaylistSyncRecord），用于去重与防重复提交。只存本机。
///
/// 只在写入**成功后**保存（见 ``SyncPlan/committedRecord(ruleID:destinationPlaylistID:syncedAt:)``）；
/// 写入失败时保持旧记录，重试会得到同样的计划。
public struct PlaylistSyncRecord: Sendable, Hashable, Codable {
    public var ruleID: UUID
    /// 目标歌单 ID（本 App 创建的歌单）。
    public var destinationPlaylistID: String
    public var syncMode: PlaylistSyncMode
    /// 上次同步时命中快照的哈希，见 ``SnapshotHasher``。
    public var snapshotHash: String
    public var lastSyncAt: Date
    /// 按本 App 的记录，目标歌单里由同步写入的曲目：replace 为上次的完整列表，append 为历次追加的累计。
    public var syncedTrackKeys: [TrackRef]

    public init(
        ruleID: UUID,
        destinationPlaylistID: String,
        syncMode: PlaylistSyncMode,
        snapshotHash: String,
        lastSyncAt: Date,
        syncedTrackKeys: [TrackRef]
    ) {
        self.ruleID = ruleID
        self.destinationPlaylistID = destinationPlaylistID
        self.syncMode = syncMode
        self.snapshotHash = snapshotHash
        self.lastSyncAt = lastSyncAt
        self.syncedTrackKeys = syncedTrackKeys
    }
}

/// 命中快照的稳定哈希：各曲目 ``TrackRef/preferredKey`` 去重、排序后做 SHA-256（小写十六进制）。
/// 与输入顺序、重复项无关。
public enum SnapshotHasher {
    public static func hash(of refs: some Sequence<TrackRef>) -> String {
        var hasher = SHA256()
        for key in Set(refs.map(\.preferredKey)).sorted() {
            hasher.update(data: Data(key.utf8))
            hasher.update(data: Data([0x0A]))
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

/// 写入前给用户二次确认的影响范围。
public struct SyncImpact: Sendable, Hashable {
    /// 将新增到歌单的曲目数。
    public var addedCount: Int
    /// 将从歌单移除的曲目数（只有 replace 会移除）。
    public var removedCount: Int
    /// 同步后歌单的曲目数（按本 App 的同步记录估算，不含用户在别处手动加入的歌）。
    public var totalCount: Int

    public init(addedCount: Int, removedCount: Int, totalCount: Int) {
        self.addedCount = addedCount
        self.removedCount = removedCount
        self.totalCount = totalCount
    }
}

/// ``SyncPlanner`` 给出的同步计划。
public struct SyncPlan: Sendable, Hashable {
    public enum Operation: Sendable, Hashable {
        /// 无需写入：快照与上次相同（防重复提交），或没有要新增 / 移除的曲目。
        case noChange
        /// 用 `tracks` 完整替换歌单内容（已去重，保持命中顺序）。
        case replaceAll(tracks: [TrackRef])
        /// 向歌单追加 `tracks`（只含未同步过的曲目）。
        case append(tracks: [TrackRef])
    }

    public let operation: Operation
    public let mode: PlaylistSyncMode
    /// 本次命中快照的哈希。
    public let snapshotHash: String
    /// 将新增的曲目。
    public let added: [TrackRef]
    /// 将移除的曲目（只有 replace）。
    public let removed: [TrackRef]
    /// 写入成功后，按本 App 记录目标歌单里由同步写入的曲目。
    public let resultingTrackKeys: [TrackRef]

    /// 影响范围摘要。
    public var impact: SyncImpact {
        SyncImpact(addedCount: added.count, removedCount: removed.count, totalCount: resultingTrackKeys.count)
    }

    /// 是否需要写入；为 `false` 时直接提示"已是最新"，不要提交。
    public var requiresWrite: Bool { operation != .noChange }

    /// 写入**成功后**应保存的同步记录。写入失败时不要调用（保持旧记录，重试得到同样计划）。
    public func committedRecord(ruleID: UUID, destinationPlaylistID: String, syncedAt: Date) -> PlaylistSyncRecord {
        PlaylistSyncRecord(
            ruleID: ruleID,
            destinationPlaylistID: destinationPlaylistID,
            syncMode: mode,
            snapshotHash: snapshotHash,
            lastSyncAt: syncedAt,
            syncedTrackKeys: resultingTrackKeys
        )
    }
}

/// 规划规则歌单同步（纯逻辑，不访问 MusicKit）。同样的输入总得到同样的计划。
public enum SyncPlanner {
    /// 规划一次同步。
    ///
    /// - Parameters:
    ///   - record: 该规则与目标歌单的上次同步记录；`nil` 表示首次同步（即将新建歌单），此时总要写入。
    ///   - matched: 本次命中的曲目引用（如 ``RuleEvaluation/matchedRefs``），顺序即写入顺序。
    ///   - mode: 同步方式。
    ///
    /// - 有记录、方式相同且快照哈希相同 → ``SyncPlan/Operation/noChange``（防重复提交）。
    /// - replace → 用去重后的命中列表完整替换；有记录且没有增删时为 noChange。
    /// - append → 只追加未同步过的曲目，不移除已不匹配的；有记录且没有新增时为 noChange。
    /// - 去重一律用 ``TrackRef/match(_:)``：`.same` 视为同一首；`.undetermined` 不视为重复。
    ///   命中列表内部也按此去重，保留先出现的。
    public static func plan(
        record: PlaylistSyncRecord?,
        matched: some Sequence<TrackRef>,
        mode: PlaylistSyncMode
    ) -> SyncPlan {
        let matched = Array(matched)
        let snapshotHash = SnapshotHasher.hash(of: matched)
        let previous = record?.syncedTrackKeys ?? []
        let noChange = SyncPlan(
            operation: .noChange, mode: mode, snapshotHash: snapshotHash,
            added: [], removed: [], resultingTrackKeys: previous
        )

        if let record, record.syncMode == mode, record.snapshotHash == snapshotHash {
            return noChange
        }

        let target = deduplicated(matched)
        let previousIndex = TrackRefIndex(previous)
        let added = target.filter { !previousIndex.containsSame(as: $0) }

        switch mode {
        case .replace:
            let targetIndex = TrackRefIndex(target)
            let removed = previous.filter { !targetIndex.containsSame(as: $0) }
            if record != nil, added.isEmpty, removed.isEmpty {
                return noChange
            }
            return SyncPlan(
                operation: .replaceAll(tracks: target), mode: .replace, snapshotHash: snapshotHash,
                added: added, removed: removed, resultingTrackKeys: target
            )
        case .append:
            if record != nil, added.isEmpty {
                return noChange
            }
            return SyncPlan(
                operation: .append(tracks: added), mode: .append, snapshotHash: snapshotHash,
                added: added, removed: [], resultingTrackKeys: previous + added
            )
        }
    }

    /// 按 ``TrackRef/match(_:)`` 去重，保留先出现的。
    static func deduplicated(_ refs: [TrackRef]) -> [TrackRef] {
        var index = TrackRefIndex()
        var result: [TrackRef] = []
        result.reserveCapacity(refs.count)
        for ref in refs where !index.containsSame(as: ref) {
            index.insert(ref)
            result.append(ref)
        }
        return result
    }
}

/// 按 ID 建索引，在常数时间内回答"是否存在已插入的 `e` 使 `e.match(ref) == .same`"，
/// 结果与逐对调用 ``TrackRef/match(_:)`` 一致（比对顺序 ISRC → catalogId → libraryId，取第一个双方都有的 ID 种类）。
struct TrackRefIndex {
    private var isrcs: Set<String> = []
    private var catalogIDs: Set<String> = []
    private var catalogIDsWithoutISRC: Set<String> = []
    private var libraryIDs: Set<String> = []
    private var libraryIDsWithoutISRC: Set<String> = []
    private var libraryIDsWithoutCatalog: Set<String> = []
    private var libraryIDsWithoutISRCAndCatalog: Set<String> = []

    init() {}

    init(_ refs: some Sequence<TrackRef>) {
        for ref in refs {
            insert(ref)
        }
    }

    mutating func insert(_ ref: TrackRef) {
        if let isrc = ref.isrc {
            isrcs.insert(isrc)
        }
        if let catalogID = ref.catalogId {
            catalogIDs.insert(catalogID)
            if ref.isrc == nil { catalogIDsWithoutISRC.insert(catalogID) }
        }
        if let libraryID = ref.libraryId {
            libraryIDs.insert(libraryID)
            if ref.isrc == nil { libraryIDsWithoutISRC.insert(libraryID) }
            if ref.catalogId == nil { libraryIDsWithoutCatalog.insert(libraryID) }
            if ref.isrc == nil, ref.catalogId == nil { libraryIDsWithoutISRCAndCatalog.insert(libraryID) }
        }
    }

    func containsSame(as ref: TrackRef) -> Bool {
        // 双方都有 ISRC：只看 ISRC。
        if let isrc = ref.isrc, isrcs.contains(isrc) {
            return true
        }
        // 第一个共同种类是 catalogId：双方不同时有 ISRC。
        if let catalogID = ref.catalogId {
            let pool = ref.isrc == nil ? catalogIDs : catalogIDsWithoutISRC
            if pool.contains(catalogID) { return true }
        }
        // 第一个共同种类是 libraryId：双方不同时有 ISRC，也不同时有 catalogId。
        if let libraryID = ref.libraryId {
            let pool = switch (ref.isrc != nil, ref.catalogId != nil) {
            case (false, false): libraryIDs
            case (true, false): libraryIDsWithoutISRC
            case (false, true): libraryIDsWithoutCatalog
            case (true, true): libraryIDsWithoutISRCAndCatalog
            }
            if pool.contains(libraryID) { return true }
        }
        return false
    }
}

/// 同步记录的本地存储（经 ``JSONFileStore``，键 ``StoreKey/playlistSyncRecords``），每个（规则, 目标歌单）一条。
/// 读写语义同 ``SmartRuleStore``：损坏回退为空并隔离，读不了时拒绝覆盖。
/// iCloud 同步（FR-SYNC-01）：每次写入成功后经 ``onChange`` 通知变了的键（含同步写回）；别的设备来的记录照常用
/// ``save(_:)`` / ``remove(ruleID:destinationPlaylistID:)`` 写回；差分用 ``allIfReadable()``。
public final class PlaylistSyncRecordStore: @unchecked Sendable {
    /// 一条记录的键。
    public typealias Key = (ruleID: UUID, destinationPlaylistID: String)

    private let file: VersionedListFile<PlaylistSyncRecord>
    private let lock = NSLock()
    private var changeHandler: (@Sendable (_ keys: [Key]) -> Void)?

    public init(fileStore: JSONFileStore) {
        file = VersionedListFile(fileStore: fileStore, key: .playlistSyncRecords, version: 1)
    }

    /// 记录写入成功后调用（保存、删除、同步写回），参数是变了的记录的键。在执行写入的线程上、锁外调用。
    public var onChange: (@Sendable (_ keys: [Key]) -> Void)? {
        get { lock.withLock { changeHandler } }
        set { lock.withLock { changeHandler = newValue } }
    }

    /// 全部记录，最近同步的在前。
    public func all() -> [PlaylistSyncRecord] {
        lock.withLock {
            file.read().sorted {
                ($0.lastSyncAt, $0.destinationPlaylistID) > ($1.lastSyncAt, $1.destinationPlaylistID)
            }
        }
    }

    /// 同 ``all()``，但文件存在却读不了时为 `nil`：同步差分用，读不了不能当成记录都被删了。
    public func allIfReadable() -> [PlaylistSyncRecord]? {
        lock.withLock {
            file.readIfAvailable()?.sorted {
                ($0.lastSyncAt, $0.destinationPlaylistID) > ($1.lastSyncAt, $1.destinationPlaylistID)
            }
        }
    }

    private func notifyChange(_ keys: [Key]) {
        guard !keys.isEmpty, let handler = onChange else { return }
        handler(keys)
    }

    /// 某规则的全部记录，最近同步的在前。
    public func records(forRule ruleID: UUID) -> [PlaylistSyncRecord] {
        all().filter { $0.ruleID == ruleID }
    }

    /// 某规则写入某歌单的记录。
    public func record(ruleID: UUID, destinationPlaylistID: String) -> PlaylistSyncRecord? {
        lock.withLock {
            file.read().first { $0.ruleID == ruleID && $0.destinationPlaylistID == destinationPlaylistID }
        }
    }

    /// 保存记录，替换同一规则与目标歌单的旧记录。只在写入成功后调用。
    public func save(_ record: PlaylistSyncRecord) throws {
        try lock.withLock {
            try file.modify { records in
                records.removeAll {
                    $0.ruleID == record.ruleID && $0.destinationPlaylistID == record.destinationPlaylistID
                }
                records.append(record)
            }
        }
        notifyChange([(record.ruleID, record.destinationPlaylistID)])
    }

    /// 删除一条记录（如目标歌单已不存在），返回是否确有删除。
    @discardableResult
    public func remove(ruleID: UUID, destinationPlaylistID: String) throws -> Bool {
        let removed = try lock.withLock {
            try file.modify { records in
                let countBefore = records.count
                records.removeAll { $0.ruleID == ruleID && $0.destinationPlaylistID == destinationPlaylistID }
                return records.count != countBefore
            }
        }
        if removed {
            notifyChange([(ruleID, destinationPlaylistID)])
        }
        return removed
    }

    /// 删除某规则的全部记录（删除规则时调用），返回删除条数。
    @discardableResult
    public func removeAll(forRule ruleID: UUID) throws -> Int {
        let removedKeys: [Key] = try lock.withLock {
            try file.modify { records in
                let keys = records.filter { $0.ruleID == ruleID }.map { ($0.ruleID, $0.destinationPlaylistID) }
                records.removeAll { $0.ruleID == ruleID }
                return keys
            }
        }
        notifyChange(removedKeys)
        return removedKeys.count
    }
}
