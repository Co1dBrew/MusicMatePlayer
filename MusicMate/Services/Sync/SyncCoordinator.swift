import Foundation
import MusicMateCore
import Observation

/// 本机的同步设置：设备标识、开关、最近一次同步成功的时间。不随备份：恢复到另一台设备上时要换新的设备标识。
nonisolated struct SyncLocalState: Sendable, Hashable, Codable {
    var origin: String
    var isEnabled: Bool
    var lastSyncedAt: Date?
}

extension StoreKey {
    /// 本机的同步设置（`SyncLocalState`）。
    nonisolated static let syncLocalState = StoreKey(rawValue: "syncLocalState")
}

/// iCloud 同步协调器（FR-SYNC-01）：适配器登记、开关与状态、本机差分、远端合并与写回、去抖推送、删除云端数据。
///
/// - 本机改动：store 通知适配器 → `onChange` → 用元数据里的上一份状态差分 → 存元数据 → 交给传输（去抖后推送）。
///   关闭同步后仍跟踪（只是不推送），免得再开启时把本机删掉的东西从云端带回来；从没开启过时不跟踪。
/// - 远端记录（拉取或冲突时的服务器版本）：先补上 store 里还没跟踪到的本机改动，再合并 → 存元数据 → 写回 store；
///   合并结果比远端多时重新推送。写回引起的通知差分不出变化，不会回声。
/// - 首次开启：一般的记录开启时就用本机数据建初始状态，再与云端合并；以云端为准的（`prefersCloudOnFirstSync`，设置）
///   等拉取成功后才建，云端已有的原样采用。
/// - 日志只记记录类型、数量、状态与错误码，不记内容。
@MainActor
@Observable
final class SyncCoordinator {
    /// 同步状态（设置页显示）。
    nonisolated enum Status: Sendable, Hashable {
        /// 没开。
        case off
        /// 同步中。
        case syncing
        /// 已同步，附最近一次成功的时间。
        case synced(Date)
        /// 不可用，附原因。开启时就不可用的话开关保持关闭；已开启的稍后重试。
        case unavailable(SyncUnavailableReason)
    }

    /// 本机改动后等多久再推送（期间的改动合成一批）。
    static let defaultPushDelay: Duration = .seconds(3)
    /// 一次推送最多发几轮（冲突合并后重推）。
    static let maxSendRounds = 3

    private(set) var isEnabled: Bool
    private(set) var status: Status
    private(set) var lastSyncedAt: Date?

    /// 本机的设备标识：第一次用时随机生成，存本机（不随备份）。
    @ObservationIgnored let origin: String
    /// 每条记录的本机状态。
    @ObservationIgnored let metadata: SyncMetadataStore
    /// 已排定的去抖推送（或账户恢复后的同步）。
    @ObservationIgnored private(set) var scheduledSync: Task<Void, Never>?

    @ObservationIgnored private let transport: any SyncTransport
    @ObservationIgnored private let store: JSONFileStore
    @ObservationIgnored private let log: AppLog
    @ObservationIgnored private let now: @MainActor () -> Date
    @ObservationIgnored private let pushDelay: Duration
    @ObservationIgnored private let sleep: @MainActor (Duration) async throws -> Void
    @ObservationIgnored private let encoder = SyncCoding.makeEncoder()
    @ObservationIgnored private let decoder = SyncCoding.makeDecoder()
    @ObservationIgnored private var adapters: [SyncRecordType: any SyncAdapter] = [:]
    @ObservationIgnored private var scheduledFetch = false
    @ObservationIgnored private var operationDepth = 0

    init(
        store: JSONFileStore,
        transport: any SyncTransport,
        log: AppLog,
        now: @escaping @MainActor () -> Date = { .now },
        pushDelay: Duration = SyncCoordinator.defaultPushDelay,
        sleep: @escaping @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        let saved = store.load(SyncLocalState.self, forKey: .syncLocalState)
        let local = saved.flatMap { $0.origin.isEmpty ? nil : $0 }
            ?? SyncLocalState(origin: UUID().uuidString, isEnabled: false)
        self.store = store
        self.transport = transport
        self.log = log
        self.now = now
        self.pushDelay = pushDelay
        self.sleep = sleep
        self.origin = local.origin
        self.isEnabled = local.isEnabled
        self.lastSyncedAt = local.lastSyncedAt
        self.status = local.isEnabled ? (local.lastSyncedAt.map(Status.synced) ?? .syncing) : .off
        self.metadata = SyncMetadataStore(store: store, log: log)
        transport.delegate = self
        if saved != local {
            saveLocalState()
        }
    }

    // MARK: 适配器

    /// 登记一种记录的适配器（同一类型后登记的替换先登记的）。在开启 / 恢复同步之前调用。
    func register<Adapter: SyncAdapter>(_ adapter: Adapter) {
        let type = adapter.recordType
        adapter.onChange = { [weak self] ids in
            self?.localDidChange(type, ids: ids)
        }
        adapters[type] = adapter
    }

    // MARK: 开关

    /// 打开同步：先查账户；可用时为本机数据建初始状态、全部加入待发送，先拉后推。返回是否已开启。
    /// 以云端为准的记录（设置）不在这里建初始状态：拉取成功后，云端已有的原样采用，没有的才用本机的值（`syncNow()`）；
    /// 拉取失败（离线）时等之后哪次拉取成功再建。账户不可用时开关保持关闭，`status` 给出原因。
    @discardableResult
    func enable() async -> Bool {
        if isEnabled {
            await syncNow()
            return true
        }
        status = .syncing
        let account = await transport.checkAccountStatus()
        if isEnabled { return true }
        if case .unavailable(let reason) = account {
            status = .unavailable(reason)
            log.info(.sync, "enable unavailable: \(reason.rawValue)")
            return false
        }
        var ids = Set<SyncRecordID>()
        for adapter in adapters.values {
            ids.formUnion(prepareRecords(adapter))
        }
        isEnabled = true
        saveLocalState()
        transport.start()
        transport.enqueue(ids)
        log.info(.sync, "enabled: records=\(ids.count)")
        await syncNow()
        return true
    }

    /// 关闭同步：停止传输；本机数据与元数据保留，之后仍跟踪本机改动（不推送）。
    func disable() {
        let wasEnabled = isEnabled
        turnOff(clearingMetadata: false)
        if wasEnabled {
            log.info(.sync, "disabled")
        }
    }

    /// App 启动后调用：已开启时查账户、开始传输、拉取并推送。
    func resume() async {
        guard isEnabled else { return }
        status = .syncing
        let account = await transport.checkAccountStatus()
        guard isEnabled else { return }
        if case .unavailable(let reason) = account {
            status = .unavailable(reason)
            log.info(.sync, "resume unavailable: \(reason.rawValue)")
            return
        }
        transport.start()
        await syncNow()
    }

    /// 只查账户、不开启（关着时设置页进入、回到前台时调用）：不可用时 `status` 给出原因（未登录、空间不足、受限时设置页禁用开关），
    /// 可用时回到 `.off`。已开启、或 `enable()` 正在查账户（状态为同步中）时什么也不做。
    func refreshAvailability() async {
        guard !isEnabled, status != .syncing else { return }
        let account = await transport.checkAccountStatus()
        guard !isEnabled, status != .syncing else { return }
        switch account {
        case .available:
            status = .off
        case .unavailable(let reason):
            if status != .unavailable(reason) {
                log.info(.sync, "availability: \(reason.rawValue)")
            }
            status = .unavailable(reason)
        }
    }

    /// 删除 iCloud 中的数据：传输删掉云端全部数据 → 清元数据 → 关闭同步。本机数据不动。失败时什么也不改，抛出原因。
    func deleteCloudData() async throws(SyncTransportError) {
        cancelScheduledSync()
        do {
            try await transport.deleteAllData()
        } catch {
            let failure = SyncTransportError(error)
            log.error(.sync, "delete cloud data failed: \(failure.logCode)")
            throw failure
        }
        turnOff(clearingMetadata: true)
        log.info(.sync, "cloud data deleted")
    }

    // MARK: 同步

    /// 立即拉取并推送（已开启时）。拉取成功后给以云端为准、云端还没有的记录建初始状态。
    func syncNow() async {
        guard isEnabled else { return }
        cancelScheduledSync()
        await perform("sync") {
            try await self.transport.fetchChanges()
            self.seedCloudFirstRecords()
            try await self.sendPendingRounds()
        }
    }

    /// 立即推送待发送的记录，不等去抖（已开启时）。
    func pushNow() async {
        guard isEnabled else { return }
        cancelScheduledSync()
        await perform("push") {
            try await self.sendPendingRounds()
        }
    }

    // MARK: 本机改动

    private func localDidChange(_ type: SyncRecordType, ids: Set<SyncRecordID>?) {
        guard isEnabled || !metadata.isEmpty, let adapter = adapters[type] else { return }
        let changed = refreshRecords(adapter, ids: ids)
        guard !changed.isEmpty else { return }
        log.debug(.sync, "local change: \(type.rawValue) x\(changed.count)\(isEnabled ? "" : " (tracked while off)")")
        guard isEnabled else { return }
        transport.enqueue(changed)
        scheduleSync(fetch: false)
    }

    /// 开启时：已跟踪的记录与 store 比较补上改动，没跟踪过的用适配器给的初始状态（以云端为准的适配器除外：
    /// 拉取成功后才建，见 `seedCloudFirstRecords()`）。返回这种类型已跟踪的全部记录。
    private func prepareRecords<Adapter: SyncAdapter>(_ adapter: Adapter) -> Set<SyncRecordID> {
        let type = adapter.recordType
        let tracked = metadata.ids(of: type)
        for id in tracked.sorted() {
            refresh(adapter, id)
        }
        if !adapter.prefersCloudOnFirstSync {
            for (id, state) in adapter.initialPayloads(origin: origin) where id.type == type && !tracked.contains(id) {
                saveState(state, for: id)
            }
        }
        return metadata.ids(of: type)
    }

    /// 以云端为准的适配器（`prefersCloudOnFirstSync`）：拉取成功、云端已有的记录都已原样采用之后，给本机有、
    /// 仍没跟踪的记录（云端没有）建初始状态并加入待发送。先后开启的两台设备，后开的总是采用先开的值。
    private func seedCloudFirstRecords() {
        guard isEnabled else { return }
        var seeded: [SyncRecordID] = []
        for adapter in adapters.values where adapter.prefersCloudOnFirstSync {
            seeded += seedUntracked(adapter)
        }
        guard !seeded.isEmpty else { return }
        transport.enqueue(seeded)
        log.info(.sync, "seeded after fetch: records=\(seeded.count)")
    }

    private func seedUntracked<Adapter: SyncAdapter>(_ adapter: Adapter) -> [SyncRecordID] {
        let type = adapter.recordType
        let tracked = metadata.ids(of: type)
        guard !adapter.currentRecordIDs().isSubset(of: tracked) else { return [] }
        var seeded: [SyncRecordID] = []
        for (id, state) in adapter.initialPayloads(origin: origin).sorted(by: { $0.key < $1.key })
        where id.type == type && !tracked.contains(id) && saveState(state, for: id) {
            seeded.append(id)
        }
        return seeded
    }

    private func refreshRecords<Adapter: SyncAdapter>(_ adapter: Adapter, ids: Set<SyncRecordID>?) -> [SyncRecordID] {
        let type = adapter.recordType
        let targets = ids ?? adapter.currentRecordIDs().union(metadata.ids(of: type))
        var changed: [SyncRecordID] = []
        for id in targets.sorted() where id.type == type {
            if refresh(adapter, id) {
                changed.append(id)
            }
        }
        return changed
    }

    /// 用上一份状态与 store 差分；有变化时存元数据并返回 `true`。
    @discardableResult
    private func refresh<Adapter: SyncAdapter>(_ adapter: Adapter, _ id: SyncRecordID) -> Bool {
        let previous = loadState(Adapter.State.self, for: id)
        // 以云端为准的记录在拉取后建初始状态之前不跟踪（建初始状态时读本机当时的值；拉到云端的版本时原样采用）。
        if previous == nil, adapter.prefersCloudOnFirstSync { return false }
        guard let updated = adapter.updatedPayload(previous: previous, for: id, now: now(), origin: origin),
              updated != previous else { return false }
        return saveState(updated, for: id)
    }

    // MARK: 远端记录

    private func receiveRemote(_ records: [SyncRecord], label: String) {
        guard isEnabled else { return }
        var pushBack: [SyncRecordID] = []
        var settled: [SyncRecordID] = []
        var counts: [SyncRecordType: Int] = [:]
        var skipped = 0
        for record in records {
            guard let adapter = adapters[record.id.type], let needsPush = receive(adapter, record) else {
                skipped += 1
                continue
            }
            counts[record.id.type, default: 0] += 1
            if needsPush {
                pushBack.append(record.id)
            } else {
                settled.append(record.id)
            }
        }
        transport.dequeue(settled)
        transport.enqueue(pushBack)
        log.info(.sync, "\(label): \(Self.summary(counts)) pushBack=\(pushBack.count) skipped=\(skipped)")
        if !pushBack.isEmpty, operationDepth == 0 {
            scheduleSync(fetch: false)
        }
    }

    /// 合并一条远端记录：先补上 store 里还没跟踪到的本机改动，再合并、存元数据、写回。
    /// 返回合并结果是否比远端多（要推送）；解不出来时为 `nil`（不动待发送）。
    private func receive<Adapter: SyncAdapter>(_ adapter: Adapter, _ record: SyncRecord) -> Bool? {
        let remote: Adapter.State
        do {
            remote = try decoder.decode(Adapter.State.self, from: record.payload)
        } catch {
            log.error(.sync, "remote decode failed: \(record.id.type.rawValue) \(AppLog.code(of: error))")
            return nil
        }
        refresh(adapter, record.id)
        let local = loadState(Adapter.State.self, for: record.id)
        let merged = local.map { adapter.merge($0, remote) } ?? remote
        if merged != local {
            saveState(merged, for: record.id)
            adapter.apply(merged, for: record.id)
        }
        return merged != remote
    }

    private func accountDidChange(_ account: SyncAccountStatus) {
        guard isEnabled else { return }
        switch account {
        case .available:
            log.info(.sync, "account available")
            status = .syncing
            scheduleSync(fetch: true)
        case .unavailable(let reason):
            log.info(.sync, "account unavailable: \(reason.rawValue)")
            cancelScheduledSync()
            status = .unavailable(reason)
        }
    }

    // MARK: 执行

    private func perform(_ label: String, _ work: () async throws -> Void) async {
        operationDepth += 1
        defer { operationDepth -= 1 }
        status = .syncing
        do {
            try await work()
            guard isEnabled else { return }
            let date = now()
            lastSyncedAt = date
            saveLocalState()
            status = .synced(date)
        } catch {
            let failure = SyncTransportError(error)
            log.error(.sync, "\(label) failed: \(failure.logCode)")
            guard isEnabled else { return }
            status = .unavailable(failure.reason)
        }
    }

    private func sendPendingRounds() async throws {
        var rounds = 0
        while isEnabled, !transport.pendingRecordIDs.isEmpty, rounds < Self.maxSendRounds {
            rounds += 1
            try await transport.sendChanges()
        }
    }

    /// 去抖：等 `pushDelay` 后推送（`fetch` 时先拉取）；期间再排会重新计时。
    private func scheduleSync(fetch: Bool) {
        guard isEnabled else { return }
        scheduledFetch = scheduledFetch || fetch
        scheduledSync?.cancel()
        scheduledSync = Task { [weak self, delay = pushDelay] in
            guard !Task.isCancelled, let sleep = self?.sleep else { return }
            do {
                try await sleep(delay)
            } catch {
                return
            }
            guard !Task.isCancelled, let self else { return }
            let fetch = scheduledFetch
            scheduledSync = nil
            scheduledFetch = false
            if fetch {
                await syncNow()
            } else {
                await pushNow()
            }
        }
    }

    private func cancelScheduledSync() {
        scheduledSync?.cancel()
        scheduledSync = nil
        scheduledFetch = false
    }

    private func turnOff(clearingMetadata: Bool) {
        cancelScheduledSync()
        transport.stop()
        if clearingMetadata {
            metadata.removeAll()
            lastSyncedAt = nil
        }
        isEnabled = false
        saveLocalState()
        status = .off
    }

    // MARK: 存取

    private func loadState<State: Decodable>(_ type: State.Type, for id: SyncRecordID) -> State? {
        guard let payload = metadata.payload(for: id) else { return nil }
        do {
            return try decoder.decode(State.self, from: payload)
        } catch {
            log.error(.sync, "metadata decode failed: \(id.type.rawValue) \(AppLog.code(of: error))")
            return nil
        }
    }

    @discardableResult
    private func saveState<State: Encodable>(_ state: State, for id: SyncRecordID) -> Bool {
        do {
            metadata.setPayload(try encoder.encode(state), for: id)
            return true
        } catch {
            log.error(.sync, "state encode failed: \(id.type.rawValue) \(AppLog.code(of: error))")
            return false
        }
    }

    private func saveLocalState() {
        let state = SyncLocalState(origin: origin, isEnabled: isEnabled, lastSyncedAt: lastSyncedAt)
        do {
            try store.save(state, forKey: .syncLocalState, excludedFromBackup: true)
        } catch {
            log.error(.sync, "local state save failed: \(AppLog.code(of: error))")
        }
    }

    private static func summary(_ counts: [SyncRecordType: Int]) -> String {
        guard !counts.isEmpty else { return "none" }
        return counts.sorted { $0.key < $1.key }.map { "\($0.key.rawValue)=\($0.value)" }.joined(separator: ",")
    }
}

extension SyncCoordinator: SyncTransportDelegate {
    func syncTransport(payloadFor id: SyncRecordID) -> Data? {
        isEnabled ? metadata.payload(for: id) : nil
    }

    func syncTransport(didReceive event: SyncTransportEvent) {
        switch event {
        case .fetched(let records):
            receiveRemote(records, label: "fetched")
        case .sent(let saved, let conflicts):
            log.debug(.sync, "sent: saved=\(saved.count) conflicts=\(conflicts.count)")
            if !conflicts.isEmpty {
                receiveRemote(conflicts, label: "conflicts")
            }
        case .accountChanged(let account):
            accountDidChange(account)
        case .cloudDataDeleted:
            // 别处删除了云端数据：这台设备也停止同步（否则会把本机数据又传上去），本机数据保留。
            guard isEnabled else { return }
            log.info(.sync, "cloud data deleted elsewhere; sync turned off")
            turnOff(clearingMetadata: true)
        }
    }
}
