#if DEBUG_PANEL
import Foundation

/// 内存里的“云”（单测、调试面板）：一个 iCloud 账户的私有数据库。几个 `MockSyncTransport` 共用一个，
/// 就是同一账户下的几台设备。
///
/// 每次保存给记录一个新的变更标签；带着过期的标签保存视为冲突，返回服务器版本（像 CloudKit 的 serverRecordChanged）。
/// `deleteAll()` 删掉全部记录并换一代（像删掉记录区域）：之前拉取过的设备下次拉取时收到“云端数据已删除”。
@MainActor
final class MockCloud {
    nonisolated struct Stored: Sendable, Hashable {
        var payload: Data
        var changeTag: Int
    }

    nonisolated struct ChangeToken: Sendable, Hashable {
        var generation: Int
        var sequence: Int
    }

    nonisolated struct Change: Sendable, Hashable {
        var record: SyncRecord
        var changeTag: Int
    }

    nonisolated enum SaveResult: Sendable, Hashable {
        case saved(changeTag: Int)
        case conflict(server: SyncRecord, changeTag: Int)
    }

    /// 云端的全部记录。
    private(set) var records: [SyncRecordID: Stored] = [:]
    /// iCloud 空间不足：发送全部失败（记录留在各设备的待发送里）。
    var isQuotaExceeded = false
    /// 成功保存的次数。
    private(set) var saveCount = 0

    private var generation = 0
    private var sequence = 0

    init() {}

    func payload(for id: SyncRecordID) -> Data? {
        records[id]?.payload
    }

    /// 保存一条记录；`knownTag` 是设备上次见到的变更标签（新记录为 `nil`），与服务器上的不同即冲突。
    func save(_ record: SyncRecord, knownTag: Int?) -> SaveResult {
        if let stored = records[record.id], stored.changeTag != knownTag {
            return .conflict(server: SyncRecord(id: record.id, payload: stored.payload), changeTag: stored.changeTag)
        }
        sequence += 1
        records[record.id] = Stored(payload: record.payload, changeTag: sequence)
        saveCount += 1
        return .saved(changeTag: sequence)
    }

    /// `token` 之后的变更（`nil` 为全部），以及期间云端数据是否被整个删过。
    func changes(since token: ChangeToken?) -> (zoneDeleted: Bool, changes: [Change], token: ChangeToken) {
        let sameGeneration = token?.generation == generation
        let after = sameGeneration ? (token?.sequence ?? 0) : 0
        let changes = records
            .filter { $0.value.changeTag > after }
            .sorted { $0.value.changeTag < $1.value.changeTag }
            .map { Change(record: SyncRecord(id: $0.key, payload: $0.value.payload), changeTag: $0.value.changeTag) }
        return (token != nil && !sameGeneration, changes, ChangeToken(generation: generation, sequence: sequence))
    }

    /// 删除全部数据。
    func deleteAll() {
        records.removeAll()
        generation += 1
    }
}

/// 假的同步传输（单测、调试面板）：一台设备与 `MockCloud` 之间的收发。
///
/// 故障注入：`isOffline`（离线，`.network`）、`accountStatus`（未登录、受限等；开始工作后改变时通知委托）、
/// 云端的 `isQuotaExceeded`（空间不足）。冲突靠两台设备先后修改同一条记录自然产生。
@MainActor
final class MockSyncTransport: SyncTransport {
    let cloud: MockCloud
    weak var delegate: (any SyncTransportDelegate)?

    /// 这台设备离线：拉取、发送、删除都失败。
    var isOffline = false
    /// 这台设备的 iCloud 账户状态。
    var accountStatus: SyncAccountStatus = .available {
        didSet {
            guard isStarted, accountStatus != oldValue else { return }
            delegate?.syncTransport(didReceive: .accountChanged(accountStatus))
        }
    }

    private(set) var isStarted = false
    private(set) var pendingRecordIDs: Set<SyncRecordID> = []
    /// 拉取 / 发送（有待发送时）的次数，保存成功与冲突的记录数。
    private(set) var fetchCount = 0
    private(set) var sendCount = 0
    private(set) var savedRecordCount = 0
    private(set) var conflictCount = 0

    private var knownTags: [SyncRecordID: Int] = [:]
    private var token: MockCloud.ChangeToken?

    init(cloud: MockCloud = MockCloud()) {
        self.cloud = cloud
    }

    func checkAccountStatus() async -> SyncAccountStatus {
        accountStatus
    }

    func start() {
        isStarted = true
    }

    func stop() {
        isStarted = false
        pendingRecordIDs.removeAll()
        knownTags.removeAll()
        token = nil
    }

    func enqueue(_ ids: some Sequence<SyncRecordID>) {
        pendingRecordIDs.formUnion(ids)
    }

    func dequeue(_ ids: some Sequence<SyncRecordID>) {
        pendingRecordIDs.subtract(ids)
    }

    func fetchChanges() async throws {
        try checkReachable()
        fetchCount += 1
        let result = cloud.changes(since: token)
        if result.zoneDeleted {
            knownTags.removeAll()
            delegate?.syncTransport(didReceive: .cloudDataDeleted)
            // 协调器据此关闭了同步。
            guard isStarted else { return }
        }
        token = result.token
        let fresh = result.changes.filter { knownTags[$0.record.id] != $0.changeTag }
        for change in fresh {
            knownTags[change.record.id] = change.changeTag
        }
        guard !fresh.isEmpty else { return }
        delegate?.syncTransport(didReceive: .fetched(fresh.map(\.record)))
    }

    func sendChanges() async throws {
        try checkReachable()
        guard !pendingRecordIDs.isEmpty else { return }
        if cloud.isQuotaExceeded {
            throw SyncTransportError.unavailable(.quotaExceeded)
        }
        sendCount += 1
        var saved: [SyncRecordID] = []
        var conflicts: [SyncRecord] = []
        for id in pendingRecordIDs.sorted() {
            pendingRecordIDs.remove(id)
            guard let payload = delegate?.syncTransport(payloadFor: id) else { continue }
            switch cloud.save(SyncRecord(id: id, payload: payload), knownTag: knownTags[id]) {
            case .saved(let changeTag):
                knownTags[id] = changeTag
                saved.append(id)
            case .conflict(let server, let changeTag):
                knownTags[id] = changeTag
                conflicts.append(server)
            }
        }
        savedRecordCount += saved.count
        conflictCount += conflicts.count
        delegate?.syncTransport(didReceive: .sent(saved: saved, conflicts: conflicts))
    }

    func deleteAllData() async throws {
        try checkReachable()
        cloud.deleteAll()
        pendingRecordIDs.removeAll()
        knownTags.removeAll()
        token = nil
    }

    private func checkReachable() throws(SyncTransportError) {
        if case .unavailable(let reason) = accountStatus {
            throw .unavailable(reason)
        }
        if isOffline {
            throw .unavailable(.network)
        }
    }
}
#endif
