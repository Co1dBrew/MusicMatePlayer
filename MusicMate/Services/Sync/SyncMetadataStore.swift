import Foundation
import MusicMateCore

/// 本机为每条同步记录另存的一份可合并状态（FR-SYNC-01 的差分跟踪）：store 变了时拿它与当前数据比较，
/// 才知道增删改了什么（删掉的对象 store 里已经没有，只有这里还记得，才能写出墓碑）。
///
/// 每条记录一个文件（`syncMetadata.<类型>.<名字>`）加一个索引（`syncMetadata`），都不随备份：
/// 恢复到新设备后重新开启同步时从本机数据重建，与云端合并。读过的内容在内存里留一小部分。
@MainActor
final class SyncMetadataStore {
    private nonisolated struct Entry: Codable {
        var id: SyncRecordID
        var payload: Data
    }

    /// 内存里最多留几条记录的内容（收听日志一个月一条，可能较大）。
    static let cacheLimit = 32

    /// 已跟踪的全部记录。
    private(set) var allIDs: Set<SyncRecordID>

    private let store: JSONFileStore
    private let log: AppLog
    private var cache: [SyncRecordID: Data] = [:]

    init(store: JSONFileStore, log: AppLog) {
        self.store = store
        self.log = log
        allIDs = Set(store.load([SyncRecordID].self, forKey: .syncMetadataIndex) ?? [])
    }

    var isEmpty: Bool { allIDs.isEmpty }

    func ids(of type: SyncRecordType) -> Set<SyncRecordID> {
        allIDs.filter { $0.type == type }
    }

    /// 一条记录的状态（`SyncCoding` 编码）；没跟踪过或读不出时为 `nil`。
    func payload(for id: SyncRecordID) -> Data? {
        guard allIDs.contains(id) else { return nil }
        if let cached = cache[id] { return cached }
        guard let entry = store.load(Entry.self, forKey: .syncMetadata(id)), entry.id == id else { return nil }
        remember(entry.payload, for: id)
        return entry.payload
    }

    /// 存一条记录的状态。写文件失败只记日志（内存里仍是新的）。
    func setPayload(_ payload: Data, for id: SyncRecordID) {
        remember(payload, for: id)
        do {
            try store.save(Entry(id: id, payload: payload), forKey: .syncMetadata(id), excludedFromBackup: true)
        } catch {
            log.error(.sync, "metadata save failed: \(id.type.rawValue) \(AppLog.code(of: error))")
        }
        if allIDs.insert(id).inserted {
            saveIndex()
        }
    }

    /// 清空（删除 iCloud 中的数据后）。
    func removeAll() {
        for id in allIDs {
            do {
                try store.remove(forKey: .syncMetadata(id))
            } catch {
                log.error(.sync, "metadata remove failed: \(id.type.rawValue) \(AppLog.code(of: error))")
            }
        }
        allIDs.removeAll()
        cache.removeAll()
        do {
            try store.remove(forKey: .syncMetadataIndex)
        } catch {
            log.error(.sync, "metadata index remove failed: \(AppLog.code(of: error))")
        }
    }

    private func remember(_ payload: Data, for id: SyncRecordID) {
        if cache[id] == nil, cache.count >= Self.cacheLimit {
            cache.removeAll()
        }
        cache[id] = payload
    }

    private func saveIndex() {
        do {
            try store.save(allIDs.sorted(), forKey: .syncMetadataIndex, excludedFromBackup: true)
        } catch {
            log.error(.sync, "metadata index save failed: \(AppLog.code(of: error))")
        }
    }
}

extension StoreKey {
    /// 同步元数据的索引（已跟踪的记录 ID，见 `SyncMetadataStore`）。
    nonisolated static let syncMetadataIndex = StoreKey(rawValue: "syncMetadata")

    /// 一条记录的同步元数据。
    nonisolated static func syncMetadata(_ id: SyncRecordID) -> StoreKey {
        StoreKey(rawValue: "syncMetadata.\(id.type.rawValue).\(id.name)")
    }
}
