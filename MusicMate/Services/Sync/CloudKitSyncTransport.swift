import CloudKit
import Foundation
import MusicMateCore
import Synchronization

// FR-SYNC-01：CloudKit 私有数据库上的同步传输（CKSyncEngine）。
//
// - 记录在私有库的自定义区域 `MusicMate` 里：记录名就是 `SyncRecordID.name`（适配器生成，已带类型前缀），记录类型是
//   `SyncRecordType.rawValue`；内容（可合并状态的字节）写进临时文件，作为 CKAsset 字段 `payload` 上传（不占记录 1 MB 的
//   上限），这条记录的发送结果回来后删掉临时文件。
// - 持久化（Core `JSONFileStore`，都不随备份）：引擎状态（`.stateUpdate` 时存，含待发送变更与拉取进度，重启后待发送还在）；
//   每条记录的类型与最近一次服务器版本的系统字段（`encodeSystemFields`，下次发送用它重建 CKRecord、带上变更标签，
//   免得每次都 serverRecordChanged）；引擎还没建时（同步开着但账户不可用，没 `start()`）加入的、或因空间不足暂缓的记录 ID。
// - `CKContainer` 与引擎只在 `checkAccountStatus()` / `start()` / `deleteAllData()` 里才创建：没有 iCloud entitlement 的构建
//   一创建就崩（模拟器构建不签名，`AppEnvironment` 在模拟器上不用本类）。
// - 并发：协议方法在主线程；引擎的委托方法在主线程外（`@concurrent`），读写 CKAsset 文件、编系统字段、存状态都在那边做，
//   共享状态放在 `Mutex` 里；只有向协调器要内容、交事件时才回主线程。
// - 推送：引擎自己找 / 建数据库订阅并在收到推送后安排拉取（App 需要 `aps-environment` 与后台模式 `remote-notification`）。
// - 冲突（serverRecordChanged）只把服务器版本交给协调器合并，传输自己不重推。记录从不整条删除（删除是内容里的墓碑），
//   服务器上删记录的通知忽略。

/// 用 CKSyncEngine 实现的同步传输（真机；模拟器用 Mock 或 `UnavailableSyncTransport`）。
final class CloudKitSyncTransport: SyncTransport {
    /// Info.plist 里 CloudKit 容器标识的键（值如 `iCloud.<前缀>.musicmate`，构建时由 `BUNDLE_ID_PREFIX` 展开）。
    nonisolated static let infoPlistKey = "MMCloudKitContainerIdentifier"
    /// 私有库里的记录区域。
    nonisolated static let zoneName = "MusicMate"
    /// 内容字段（CKAsset）。
    nonisolated static let payloadKey = "payload"

    nonisolated static var zoneID: CKRecordZone.ID {
        CKRecordZone.ID(zoneName: zoneName, ownerName: CKCurrentUserDefaultName)
    }

    /// 一条记录在本机记下的信息（按记录名存）。
    nonisolated struct RecordEntry: Codable, Sendable, Hashable {
        var type: SyncRecordType
        /// 最近一次服务器版本的系统字段；还没上传过或已失效时为 `nil`。
        var systemFields: Data?
        /// 那个版本的变更标签（拉取时认出本机已经见过的版本）。
        var changeTag: String?
    }

    /// 主线程与引擎委托（主线程外）共用的状态。
    private nonisolated struct Shared {
        var engine: CKSyncEngine?
        var records: [String: RecordEntry] = [:]
        /// 不在引擎待发送里、但仍算待发送的记录（引擎还没建，或空间不足暂缓）；下次 `start()` / `sendChanges()` 补进引擎。
        var held: Set<SyncRecordID> = []
        /// 记录名 → 正在上传的临时文件。
        var tempFiles: [String: URL] = [:]
        /// 已放进发送批次、结果还没回来的记录；其间又加入待发送的记在 `dirtyInFlight`，保存成功后重新排上。
        var inFlight: Set<String> = []
        var dirtyInFlight: Set<String> = []
        /// 这一批里协调器没给内容的记录名（批次建好后移出待发送）。
        var skipped: [String] = []
        /// 本轮发送里最要紧的失败（`sendChanges()` 结束时抛出）。
        var sendFailure: SyncTransportError?
        var isDeletingZone = false
    }

    weak var delegate: (any SyncTransportDelegate)?

    private let containerIdentifier: String?
    private let store: JSONFileStore
    private let log: AppLog
    private let tempDirectory: URL
    private let shared: Mutex<Shared>
    private var container: CKContainer?

    init(
        store: JSONFileStore,
        log: AppLog,
        infoDictionary: [String: Any]? = Bundle.main.infoDictionary,
        tempDirectory: URL = FileManager.default.temporaryDirectory.appending(path: "CloudKitSync", directoryHint: .isDirectory)
    ) {
        self.containerIdentifier = Self.containerIdentifier(infoDictionary: infoDictionary)
        self.store = store
        self.log = log
        self.tempDirectory = tempDirectory
        let records = store.load([String: RecordEntry].self, forKey: .cloudKitSyncRecords) ?? [:]
        let held = Set(store.load([SyncRecordID].self, forKey: .cloudKitSyncHeld) ?? [])
        shared = Mutex(Shared(records: records, held: held))
    }

    /// App 的 Info.plist 里配了容器标识。
    static var isConfigured: Bool {
        containerIdentifier(infoDictionary: Bundle.main.infoDictionary) != nil
    }

    // MARK: SyncTransport

    var pendingRecordIDs: Set<SyncRecordID> {
        let (engine, held) = shared.withLock { ($0.engine, $0.held) }
        guard let engine else { return held }
        let names = engine.state.pendingRecordZoneChanges.compactMap { change -> String? in
            guard case .saveRecord(let recordID) = change else { return nil }
            return recordID.recordName
        }
        return shared.withLock { s in
            var ids = s.held
            for name in names {
                if let entry = s.records[name] {
                    ids.insert(SyncRecordID(type: entry.type, name: name))
                }
            }
            return ids
        }
    }

    func checkAccountStatus() async -> SyncAccountStatus {
        guard let container = containerIfConfigured() else { return .unavailable(.temporarilyUnavailable) }
        do {
            return Self.accountStatus(from: try await container.accountStatus())
        } catch {
            let failure = Self.transportError(from: error)
            log.error(.sync, "ck account status failed: \(failure.logCode)")
            return .unavailable(failure.reason)
        }
    }

    func start() {
        guard currentEngine == nil else { return }
        guard let container = containerIfConfigured() else {
            log.error(.sync, "ck start skipped: no container identifier")
            return
        }
        let saved = store.load(CKSyncEngine.State.Serialization.self, forKey: .cloudKitSyncEngineState)
        var configuration = CKSyncEngine.Configuration(
            database: container.privateCloudDatabase,
            stateSerialization: saved,
            delegate: self
        )
        configuration.automaticallySync = true
        let engine = CKSyncEngine(configuration)
        let (held, hasTempFiles) = shared.withLock { s in
            s.engine = engine
            let held = s.held
            if !held.isEmpty {
                s.held = []
                saveHeld([])
            }
            return (held, !s.tempFiles.isEmpty)
        }
        if saved == nil {
            engine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: Self.zoneID))])
        }
        if !held.isEmpty {
            engine.state.add(pendingRecordZoneChanges: held.sorted().map { .saveRecord(Self.recordID(for: $0)) })
        }
        if !hasTempFiles {
            try? FileManager.default.removeItem(at: tempDirectory)
        }
        log.info(.sync, "ck engine started: restored=\(saved != nil) held=\(held.count)")
    }

    func stop() {
        let (engine, files) = shared.withLock { s in
            let current = (s.engine, Array(s.tempFiles.values))
            s = Shared()
            clearPersistedState()
            return current
        }
        removeFiles(files)
        if let engine {
            Task { await engine.cancelOperations() }
        }
    }

    func enqueue(_ ids: some Sequence<SyncRecordID>) {
        let ids = Set(ids)
        guard !ids.isEmpty else { return }
        let engine = shared.withLock { s -> CKSyncEngine? in
            var recordsChanged = false
            for id in ids {
                if s.records[id.name]?.type != id.type {
                    s.records[id.name] = RecordEntry(type: id.type)
                    recordsChanged = true
                }
                if s.inFlight.contains(id.name) {
                    s.dirtyInFlight.insert(id.name)
                }
            }
            if recordsChanged {
                saveRecords(s.records)
            }
            if s.engine == nil {
                s.held.formUnion(ids)
                saveHeld(s.held)
            } else if !s.held.isDisjoint(with: ids) {
                s.held.subtract(ids)
                saveHeld(s.held)
            }
            return s.engine
        }
        engine?.state.add(pendingRecordZoneChanges: ids.sorted().map { .saveRecord(Self.recordID(for: $0)) })
    }

    func dequeue(_ ids: some Sequence<SyncRecordID>) {
        let ids = Set(ids)
        guard !ids.isEmpty else { return }
        let engine = shared.withLock { s -> CKSyncEngine? in
            s.dirtyInFlight.subtract(ids.map(\.name))
            if !s.held.isDisjoint(with: ids) {
                s.held.subtract(ids)
                saveHeld(s.held)
            }
            return s.engine
        }
        engine?.state.remove(pendingRecordZoneChanges: ids.sorted().map { .saveRecord(Self.recordID(for: $0)) })
    }

    func fetchChanges() async throws {
        let engine = try requireEngine()
        do {
            try await engine.fetchChanges()
        } catch {
            throw Self.transportError(from: error)
        }
    }

    func sendChanges() async throws {
        let engine = try requireEngine()
        let held = shared.withLock { s in
            let held = s.held
            if !held.isEmpty {
                s.held = []
                saveHeld([])
            }
            s.sendFailure = nil
            return held
        }
        if !held.isEmpty {
            engine.state.add(pendingRecordZoneChanges: held.sorted().map { .saveRecord(Self.recordID(for: $0)) })
        }
        do {
            try await engine.sendChanges()
        } catch {
            throw Self.transportError(from: error)
        }
        let failure = shared.withLock { s in
            let failure = s.sendFailure
            s.sendFailure = nil
            return failure
        }
        if let failure {
            throw failure
        }
    }

    func deleteAllData() async throws {
        guard let container = containerIfConfigured() else {
            throw SyncTransportError.unavailable(.temporarilyUnavailable)
        }
        shared.withLock { $0.isDeletingZone = true }
        defer { shared.withLock { $0.isDeletingZone = false } }
        do {
            _ = try await container.privateCloudDatabase.deleteRecordZone(withID: Self.zoneID)
        } catch let error as CKError where error.code == .zoneNotFound || error.code == .userDeletedZone {
            // 云端本来就没有这个区域。
        } catch {
            throw Self.transportError(from: error)
        }
        stop()
        log.info(.sync, "ck zone deleted")
    }

    // MARK: 主线程

    private var currentEngine: CKSyncEngine? {
        shared.withLock { $0.engine }
    }

    private func requireEngine() throws -> CKSyncEngine {
        guard let engine = currentEngine else { throw SyncTransportError.unavailable(.temporarilyUnavailable) }
        return engine
    }

    /// 第一次用到时才创建容器（没有 iCloud entitlement 的构建一创建就崩）。
    private func containerIfConfigured() -> CKContainer? {
        if let container { return container }
        guard let containerIdentifier else { return nil }
        let container = CKContainer(identifier: containerIdentifier)
        self.container = container
        return container
    }

    private func payload(for id: SyncRecordID) -> Data? {
        delegate?.syncTransport(payloadFor: id)
    }

    private func deliver(_ event: SyncTransportEvent) {
        delegate?.syncTransport(didReceive: event)
    }

    // MARK: 存取（任意线程）

    private nonisolated func isCurrent(_ engine: CKSyncEngine) -> Bool {
        shared.withLock { $0.engine === engine }
    }

    private nonisolated func saveRecords(_ records: [String: RecordEntry]) {
        save(records, forKey: .cloudKitSyncRecords)
    }

    private nonisolated func saveHeld(_ held: Set<SyncRecordID>) {
        if held.isEmpty {
            remove(.cloudKitSyncHeld)
        } else {
            save(held.sorted(), forKey: .cloudKitSyncHeld)
        }
    }

    private nonisolated func save<Value: Encodable>(_ value: Value, forKey key: StoreKey) {
        do {
            try store.save(value, forKey: key, excludedFromBackup: true)
        } catch {
            log.error(.sync, "ck save failed: \(key.rawValue) \(AppLog.code(of: error))")
        }
    }

    private nonisolated func remove(_ key: StoreKey) {
        do {
            try store.remove(forKey: key)
        } catch {
            log.error(.sync, "ck remove failed: \(key.rawValue) \(AppLog.code(of: error))")
        }
    }

    private nonisolated func clearPersistedState() {
        remove(.cloudKitSyncEngineState)
        remove(.cloudKitSyncRecords)
        remove(.cloudKitSyncHeld)
    }

    private nonisolated func removeFiles(_ urls: [URL]) {
        for url in urls {
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// 清掉本传输记下的一切（记录类型与系统字段、暂缓的待发送、引擎状态、临时文件），引擎本身留着
    /// （换账户时引擎自己重置；云端数据被删时协调器随后会 `stop()`）。
    private nonisolated func reset(ifCurrent engine: CKSyncEngine) {
        let files = shared.withLock { s -> [URL]? in
            guard s.engine === engine else { return nil }
            let files = Array(s.tempFiles.values)
            s = Shared(engine: s.engine, isDeletingZone: s.isDeletingZone)
            clearPersistedState()
            return files
        }
        guard let files else { return }
        removeFiles(files)
    }
}

// MARK: - CKSyncEngineDelegate（主线程外）

extension CloudKitSyncTransport: nonisolated CKSyncEngineDelegate {
    @concurrent
    nonisolated func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) async {
        guard isCurrent(syncEngine) else { return }
        switch event {
        case .stateUpdate(let update):
            shared.withLock { s in
                guard s.engine === syncEngine else { return }
                save(update.stateSerialization, forKey: .cloudKitSyncEngineState)
            }
        case .accountChange(let change):
            await handleAccountChange(change.changeType, engine: syncEngine)
        case .fetchedDatabaseChanges(let changes):
            guard let deletion = changes.deletions.first(where: { $0.zoneID.zoneName == Self.zoneName }),
                  !shared.withLock({ $0.isDeletingZone }) else { return }
            log.info(.sync, "ck zone gone on server: \(Self.reasonName(deletion.reason))")
            reset(ifCurrent: syncEngine)
            await deliver(.cloudDataDeleted)
        case .fetchedRecordZoneChanges(let changes):
            await handleFetched(changes, engine: syncEngine)
        case .sentRecordZoneChanges(let sent):
            await handleSent(sent, engine: syncEngine)
        case .sentDatabaseChanges(let sent):
            let failures = sent.failedZoneSaves.map { Self.transportError(from: $0.error) }
            guard let failure = Self.mostSevere(failures) else { return }
            log.error(.sync, "ck zone save failed: \(failure.logCode)")
            shared.withLock { s in
                s.sendFailure = Self.mostSevere([failure] + [s.sendFailure].compactMap { $0 })
            }
        case .didSendChanges:
            let files = shared.withLock { s -> [URL] in
                guard s.engine === syncEngine else { return [] }
                let files = Array(s.tempFiles.values)
                s.tempFiles = [:]
                s.inFlight = []
                s.dirtyInFlight = []
                return files
            }
            removeFiles(files)
        default:
            break
        }
    }

    @concurrent
    nonisolated func nextRecordZoneChangeBatch(
        _ context: CKSyncEngine.SendChangesContext,
        syncEngine: CKSyncEngine
    ) async -> CKSyncEngine.RecordZoneChangeBatch? {
        guard isCurrent(syncEngine) else { return nil }
        let scope = context.options.scope
        let pending = syncEngine.state.pendingRecordZoneChanges.filter { scope.contains($0) }
        guard !pending.isEmpty else { return nil }
        let batch = await CKSyncEngine.RecordZoneChangeBatch(pendingChanges: pending) { recordID in
            await self.recordToSend(recordID)
        }
        // 协调器没给内容的记录（已不存在、同步已关）移出待发送，否则每次都会再排进批次。
        let skipped = shared.withLock { s in
            let skipped = s.skipped
            s.skipped = []
            return skipped
        }
        if !skipped.isEmpty {
            syncEngine.state.remove(pendingRecordZoneChanges: skipped.map { .saveRecord(Self.recordID(named: $0)) })
            log.info(.sync, "ck batch skipped records without payload: \(skipped.count)")
        }
        guard let batch, !batch.recordsToSave.isEmpty || !batch.recordIDsToDelete.isEmpty else { return nil }
        return batch
    }

    /// 发送时建一条记录：向协调器要内容，写临时文件，用存下的系统字段重建。
    private nonisolated func recordToSend(_ recordID: CKRecord.ID) async -> CKRecord? {
        let name = recordID.recordName
        guard let entry = shared.withLock({ $0.records[name] }) else {
            shared.withLock { $0.skipped.append(name) }
            return nil
        }
        let id = SyncRecordID(type: entry.type, name: name)
        guard let payload = await payload(for: id) else {
            shared.withLock { $0.skipped.append(name) }
            return nil
        }
        let url = tempDirectory.appending(path: "\(UUID().uuidString).payload", directoryHint: .notDirectory)
        do {
            try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
            try payload.write(to: url, options: .atomic)
        } catch {
            // 留在待发送里，下次再试。
            log.error(.sync, "ck asset write failed: \(AppLog.code(of: error))")
            return nil
        }
        let replaced = shared.withLock { s in
            s.inFlight.insert(name)
            s.dirtyInFlight.remove(name)
            return s.tempFiles.updateValue(url, forKey: name)
        }
        if let replaced {
            removeFiles([replaced])
        }
        return Self.makeRecord(id: id, assetURL: url, systemFields: entry.systemFields)
    }

    private nonisolated func handleAccountChange(
        _ change: CKSyncEngine.Event.AccountChange.ChangeType,
        engine: CKSyncEngine
    ) async {
        switch change {
        case .signIn:
            // 账户变化时引擎会重置自己的状态、清掉已加入的待发送：重新排上区域与本机知道的全部记录（Apple 示例的做法）。
            let names = shared.withLock { s in s.engine === engine ? s.records.keys.sorted() : [] }
            engine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: Self.zoneID))])
            engine.state.add(pendingRecordZoneChanges: names.map { .saveRecord(Self.recordID(named: $0)) })
            log.info(.sync, "ck account signed in: requeued=\(names.count)")
            await deliver(.accountChanged(.available))
        case .signOut:
            reset(ifCurrent: engine)
            log.info(.sync, "ck account signed out")
            await deliver(.accountChanged(.unavailable(.noAccount)))
        case .switchAccounts:
            // 换了账户：本机的同步状态属于上一个账户，按“云端数据没了”交给协调器（关同步、清元数据，本机数据保留）。
            reset(ifCurrent: engine)
            log.info(.sync, "ck account switched")
            await deliver(.cloudDataDeleted)
        @unknown default:
            log.info(.sync, "ck account change: unknown")
        }
    }

    private nonisolated func handleFetched(
        _ changes: CKSyncEngine.Event.FetchedRecordZoneChanges,
        engine: CKSyncEngine
    ) async {
        var candidates: [(record: SyncRecord, entry: RecordEntry)] = []
        var unreadable = 0
        for modification in changes.modifications {
            let ckRecord = modification.record
            guard let record = Self.syncRecord(from: ckRecord) else {
                unreadable += 1
                continue
            }
            let entry = RecordEntry(
                type: record.id.type,
                systemFields: Self.encodeSystemFields(of: ckRecord),
                changeTag: ckRecord.recordChangeTag
            )
            candidates.append((record, entry))
        }
        let fresh = shared.withLock { s -> [SyncRecord] in
            guard s.engine === engine else { return [] }
            var fresh: [SyncRecord] = []
            for (record, entry) in candidates {
                // 本机自己保存过的版本（变更标签相同）不再交给协调器。
                if let tag = entry.changeTag, s.records[record.id.name]?.changeTag == tag { continue }
                s.records[record.id.name] = entry
                fresh.append(record)
            }
            if !fresh.isEmpty {
                saveRecords(s.records)
            }
            return fresh
        }
        if unreadable > 0 {
            log.error(.sync, "ck fetched unreadable records: \(unreadable)")
        }
        log.debug(.sync, "ck fetched: modified=\(changes.modifications.count) fresh=\(fresh.count) deleted=\(changes.deletions.count)")
        guard !fresh.isEmpty else { return }
        await deliver(.fetched(fresh))
    }

    private nonisolated func handleSent(
        _ sent: CKSyncEngine.Event.SentRecordZoneChanges,
        engine: CKSyncEngine
    ) async {
        var saved: [SyncRecordID] = []
        var conflicts: [SyncRecord] = []
        var updates: [String: RecordEntry] = [:]
        var clearedFields: [String] = []
        var requeue: [String] = []
        var held: [SyncRecordID] = []
        var failures: [SyncTransportError] = []
        var needsZone = false
        var zoneDeleted = false
        var names: [String] = []

        for record in sent.savedRecords {
            guard let id = Self.syncRecordID(for: record.recordID, recordType: record.recordType) else { continue }
            names.append(id.name)
            updates[id.name] = RecordEntry(
                type: id.type,
                systemFields: Self.encodeSystemFields(of: record),
                changeTag: record.recordChangeTag
            )
            saved.append(id)
        }
        for failure in sent.failedRecordSaves {
            let record = failure.record
            guard let id = Self.syncRecordID(for: record.recordID, recordType: record.recordType) else { continue }
            names.append(id.name)
            switch failure.error.code {
            case .serverRecordChanged:
                if let server = failure.error.serverRecord, let remote = Self.syncRecord(from: server) {
                    updates[id.name] = RecordEntry(
                        type: id.type,
                        systemFields: Self.encodeSystemFields(of: server),
                        changeTag: server.recordChangeTag
                    )
                    conflicts.append(remote)
                } else {
                    held.append(id)
                    failures.append(Self.transportError(from: failure.error))
                }
            case .zoneNotFound:
                needsZone = true
                clearedFields.append(id.name)
                requeue.append(id.name)
            case .unknownItem:
                clearedFields.append(id.name)
                requeue.append(id.name)
            case .assetFileNotFound, .assetFileModified, .batchRequestFailed:
                requeue.append(id.name)
            case .userDeletedZone:
                zoneDeleted = true
            case .networkFailure, .networkUnavailable, .zoneBusy, .serviceUnavailable, .requestRateLimited,
                 .notAuthenticated, .accountTemporarilyUnavailable, .operationCancelled:
                // 引擎自己会重试（记录留在它的待发送里）。
                failures.append(Self.transportError(from: failure.error))
            default:
                // 含空间不足：暂缓到下次 `sendChanges()`（不让引擎自动反复重试）。
                held.append(id)
                failures.append(Self.transportError(from: failure.error))
            }
        }

        if zoneDeleted {
            log.info(.sync, "ck zone deleted by user")
            reset(ifCurrent: engine)
            await deliver(.cloudDataDeleted)
            return
        }

        let outcome = shared.withLock { s -> (files: [URL], requeue: [String], isDeletingZone: Bool)? in
            guard s.engine === engine else { return nil }
            for name in clearedFields {
                s.records[name]?.systemFields = nil
                s.records[name]?.changeTag = nil
            }
            s.records.merge(updates) { _, new in new }
            if !clearedFields.isEmpty || !updates.isEmpty {
                saveRecords(s.records)
            }
            // 放进批次之后又改过的记录：保存的是旧内容，重新排上。
            let dirty = saved.map(\.name).filter { s.dirtyInFlight.contains($0) }
            s.inFlight.subtract(names)
            s.dirtyInFlight.subtract(names)
            if !held.isEmpty {
                s.held.formUnion(held)
                saveHeld(s.held)
            }
            s.sendFailure = Self.mostSevere(failures + [s.sendFailure].compactMap { $0 })
            let files = names.compactMap { s.tempFiles.removeValue(forKey: $0) }
            return (files, dirty, s.isDeletingZone)
        }
        guard let outcome else { return }
        removeFiles(outcome.files)
        if !held.isEmpty {
            engine.state.remove(pendingRecordZoneChanges: held.map { .saveRecord(Self.recordID(for: $0)) })
        }
        if !outcome.isDeletingZone {
            if needsZone {
                engine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: Self.zoneID))])
            }
            let names = requeue + outcome.requeue
            if !names.isEmpty {
                engine.state.add(pendingRecordZoneChanges: names.map { .saveRecord(Self.recordID(named: $0)) })
            }
        }
        if let failure = Self.mostSevere(failures) {
            log.error(.sync, "ck send failures: \(failures.count) first=\(failure.logCode) held=\(held.count)")
        }
        log.debug(.sync, "ck sent: saved=\(saved.count) conflicts=\(conflicts.count) requeued=\(requeue.count + outcome.requeue.count)")
        guard !saved.isEmpty || !conflicts.isEmpty else { return }
        await deliver(.sent(saved: saved, conflicts: conflicts))
    }
}

// MARK: - 纯函数（单测直接测）

extension CloudKitSyncTransport {
    /// 从 Info.plist 字典取容器标识：去掉首尾空白；必须以 `iCloud.` 开头且后面非空，不含没展开的 `$(`。
    nonisolated static func containerIdentifier(infoDictionary: [String: Any]?) -> String? {
        guard let raw = infoDictionary?[infoPlistKey] as? String else { return nil }
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = "iCloud."
        guard value.hasPrefix(prefix), value.count > prefix.count, !value.contains("$(") else { return nil }
        return value
    }

    /// CloudKit 错误 → 传输错误。`partialFailure` 取内部错误里最要紧的；说不清的记成 `ck<错误码>`。
    nonisolated static func transportError(from error: any Error) -> SyncTransportError {
        if let error = error as? SyncTransportError { return error }
        guard let ckError = error as? CKError else { return SyncTransportError(error) }
        switch ckError.code {
        case .notAuthenticated:
            return .unavailable(.noAccount)
        case .quotaExceeded:
            return .unavailable(.quotaExceeded)
        case .networkUnavailable, .networkFailure:
            return .unavailable(.network)
        case .managedAccountRestricted:
            return .unavailable(.restricted)
        case .accountTemporarilyUnavailable, .serviceUnavailable, .requestRateLimited, .zoneBusy:
            return .unavailable(.temporarilyUnavailable)
        case .partialFailure:
            let inner = (ckError.partialErrorsByItemID ?? [:]).values.map { transportError(from: $0) }
            return mostSevere(inner) ?? .other(code: "ck\(ckError.code.rawValue)")
        default:
            return .other(code: "ck\(ckError.code.rawValue)")
        }
    }

    /// 几个错误里最要紧的（未登录 > 受限 > 空间不足 > 网络 > 暂时不可用 > 其他；同级按错误码排）。
    nonisolated static func mostSevere(_ errors: [SyncTransportError]) -> SyncTransportError? {
        func rank(_ error: SyncTransportError) -> Int {
            switch error {
            case .unavailable(.noAccount): 0
            case .unavailable(.restricted): 1
            case .unavailable(.quotaExceeded): 2
            case .unavailable(.network): 3
            case .unavailable(.temporarilyUnavailable): 4
            case .other: 5
            }
        }
        return errors.min { lhs, rhs in
            rank(lhs) != rank(rhs) ? rank(lhs) < rank(rhs) : lhs.logCode < rhs.logCode
        }
    }

    nonisolated static func accountStatus(from status: CKAccountStatus) -> SyncAccountStatus {
        switch status {
        case .available: .available
        case .noAccount: .unavailable(.noAccount)
        case .restricted: .unavailable(.restricted)
        case .couldNotDetermine, .temporarilyUnavailable: .unavailable(.temporarilyUnavailable)
        @unknown default: .unavailable(.temporarilyUnavailable)
        }
    }

    nonisolated static func recordID(for id: SyncRecordID) -> CKRecord.ID {
        recordID(named: id.name)
    }

    nonisolated static func recordID(named name: String) -> CKRecord.ID {
        CKRecord.ID(recordName: name, zoneID: zoneID)
    }

    /// CloudKit 记录 ID + 记录类型 → 同步记录 ID；不在本区域或类型不认识时为 `nil`。
    nonisolated static func syncRecordID(for recordID: CKRecord.ID, recordType: CKRecord.RecordType) -> SyncRecordID? {
        guard recordID.zoneID.zoneName == zoneName, let type = SyncRecordType(rawValue: recordType) else { return nil }
        return SyncRecordID(type: type, name: recordID.recordName)
    }

    /// 要发送的 CKRecord：有本记录的系统字段就在它上面改（带上变更标签），否则新建；内容放进 CKAsset。
    nonisolated static func makeRecord(id: SyncRecordID, assetURL: URL, systemFields: Data?) -> CKRecord {
        let recordID = recordID(for: id)
        let record: CKRecord
        if let systemFields, let restored = Self.record(fromSystemFields: systemFields),
           restored.recordID == recordID, restored.recordType == id.type.rawValue {
            record = restored
        } else {
            record = CKRecord(recordType: id.type.rawValue, recordID: recordID)
        }
        record[payloadKey] = CKAsset(fileURL: assetURL)
        return record
    }

    /// 收到的 CKRecord → 同步记录（读 CKAsset 文件）；不是本 App 的记录或读不出内容时为 `nil`。
    nonisolated static func syncRecord(from record: CKRecord) -> SyncRecord? {
        guard let id = syncRecordID(for: record.recordID, recordType: record.recordType),
              let asset = record[payloadKey] as? CKAsset,
              let url = asset.fileURL,
              let payload = try? Data(contentsOf: url) else { return nil }
        return SyncRecord(id: id, payload: payload)
    }

    nonisolated static func encodeSystemFields(of record: CKRecord) -> Data {
        let coder = NSKeyedArchiver(requiringSecureCoding: true)
        record.encodeSystemFields(with: coder)
        coder.finishEncoding()
        return coder.encodedData
    }

    nonisolated static func record(fromSystemFields data: Data) -> CKRecord? {
        guard let coder = try? NSKeyedUnarchiver(forReadingFrom: data) else { return nil }
        coder.requiresSecureCoding = true
        defer { coder.finishDecoding() }
        return CKRecord(coder: coder)
    }

    private nonisolated static func reasonName(_ reason: CKDatabase.DatabaseChange.Deletion.Reason) -> String {
        switch reason {
        case .deleted: "deleted"
        case .purged: "purged"
        case .encryptedDataReset: "encryptedDataReset"
        @unknown default: "unknown"
        }
    }
}

extension StoreKey {
    /// CKSyncEngine 的状态（含待发送变更与拉取进度）。
    nonisolated static let cloudKitSyncEngineState = StoreKey(rawValue: "cloudKitSync.engineState")
    /// 记录名 → 类型与最近一次服务器版本的系统字段。
    nonisolated static let cloudKitSyncRecords = StoreKey(rawValue: "cloudKitSync.records")
    /// 不在引擎待发送里、但仍算待发送的记录 ID。
    nonisolated static let cloudKitSyncHeld = StoreKey(rawValue: "cloudKitSync.held")
}
