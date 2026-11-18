import Foundation
import MusicMateCore

/// 收听日志（`ListeningRecorder`，存在 Core 的 `ListeningLogStore`）接入 iCloud 同步（FR-SYNC-01）：每个月一条记录
/// `listening-YYYY-MM`（按事件开始时间的 UTC 年月），另有一条 `listening-cleared` 只用它的清除时间当“全局清除时间”；
/// 状态都是 `SyncAppendOnlySet<ListeningEvent>`（只追加，按 `syncID` 去重，天气字段随事件原样同步）。
///
/// - 本机 → 状态：只追加，没有本机删除。记录器写入成功后报来新事件（`onSyncChange`），在 `onChange` 期间交给协调器差分；
///   本机按保留天数 / 条数修剪掉的事件不算删除（记录器不报，状态里照留）。
/// - 清除：记录器 `clearAll()` 成功后报来清除时间（明确信号，不靠“本机变空”去猜）。协调器收到通知就同步算差分、存元数据，
///   所以这里不另存待同步的清除：协调器在跟踪时，`onChange(nil)` 期间所有已跟踪的月桶与 `listening-cleared` 都按它 `clear(before:)`；
///   没在跟踪时（从没开启过同步）这次清除就不同步——开启之前做的清除不该删别的设备的数据，`initialPayloads` 也不带。
/// - 全局清除时间：本机跟踪期间清除的、或任何一条远端记录带来的更晚的清除时间，记在本机（`StoreKey.listeningSyncCleared`）。
///   得知更晚的清除时间时：本机删掉更早的事件，排一次全部重新比较，把已跟踪的月桶也按它修剪后推送（离线设备上传的旧月份
///   随之清掉）；写回任何月桶前先按它过滤，离线设备之后推上来的清除前旧事件不会复活。
/// - 状态 → 本机（写回）：写入本机还没有的事件（不看开关，超出保留期的不写、条数上限照旧）；写回不报给 `onSyncChange`，不回声。
/// - 本机事件在 actor 里，`initialPayloads` 读不到：开启时先不给初始状态，排一个任务读出全部事件当成本机新记的交给协调器。
@MainActor
final class ListeningSyncAdapter: SyncAdapter {
    typealias State = SyncAppendOnlySet<ListeningEvent>

    /// 全局清除时间的记录（不放事件）。
    static let clearedRecordID = SyncRecordID(type: .listeningBucket, name: SyncListeningBucket.prefix + "cleared")

    /// 月桶记录（键见 `SyncListeningBucket.key(for:)`）。
    static func recordID(bucket key: String) -> SyncRecordID {
        SyncRecordID(type: .listeningBucket, name: key)
    }

    let recorder: ListeningRecorder
    var onChange: (@MainActor (_ ids: Set<SyncRecordID>?) -> Void)?
    var recordType: SyncRecordType { .listeningBucket }

    /// 已知的全局清除时间。
    private(set) var clearedBefore: Date?

    private let fileStore: JSONFileStore
    /// 只在 `onChange` 调用期间有内容：本机刚记下的事件（按月桶）、本机刚做的清除。
    private var pendingEvents: [SyncRecordID: [ListeningEvent]] = [:]
    private var pendingClear: Date?
    /// 排队的异步工作（开启时读出全部事件、得知新的清除时间后重新比较）。
    private var work: Task<Void, Never>?

    init(recorder: ListeningRecorder, fileStore: JSONFileStore) {
        self.recorder = recorder
        self.fileStore = fileStore
        clearedBefore = fileStore.load(ListeningSyncMarker.self, forKey: .listeningSyncCleared)
            .map { Date(timeIntervalSince1970: $0.clearedBeforeSeconds) }
        recorder.onSyncChange = { [weak self] change in
            self?.recorderDidChange(change)
        }
    }

    /// 等排队的异步工作与收听日志的写入都做完（单测用）。
    func waitForPendingWork() async {
        await work?.value
        await recorder.waitForPendingWrites()
    }

    // MARK: SyncAdapter

    func currentRecordIDs() -> Set<SyncRecordID> {
        var ids = Set(pendingEvents.keys)
        if pendingClear != nil { ids.insert(Self.clearedRecordID) }
        return ids
    }

    /// 每次开启都读一遍：已在状态里的事件再加一次不变。不带开启之前做过的清除。
    func initialPayloads(origin: String) -> [SyncRecordID: State] {
        enqueueWork { adapter in
            adapter.deliverLocal(await adapter.recorder.events(since: .distantPast))
        }
        return [:]
    }

    func updatedPayload(previous: State?, for id: SyncRecordID, now: Date, origin: String) -> State? {
        guard id.type == .listeningBucket else { return previous }
        let isClearedRecord = id == Self.clearedRecordID
        let events = isClearedRecord ? [] : pendingEvents[id] ?? []
        guard previous != nil || !events.isEmpty || pendingClear != nil else { return previous }
        var state = previous ?? State()
        if let pendingClear {
            state.clear(before: pendingClear)
            // 协调器在跟踪：这次清除进了同步，记成全局清除时间（用状态里取整后的时间）。
            if isClearedRecord, let cutoff = state.clearedBefore { remember(cutoff) }
        }
        if let clearedBefore { state.clear(before: clearedBefore) }
        for event in events {
            state.insert(event)
        }
        return state
    }

    func merge(_ local: State, _ remote: State) -> State {
        local.merged(with: remote)
    }

    func apply(_ state: State, for id: SyncRecordID) {
        guard id.type == .listeningBucket else { return }
        if let cutoff = state.clearedBefore, clearedBefore.map({ cutoff > $0 }) ?? true {
            // 别的设备清除了收听日志：本机删掉更早的事件；这一批处理完后重新比较全部记录，已跟踪的月桶按它修剪后推送。
            remember(cutoff)
            recorder.applySyncedClear(before: cutoff)
            enqueueWork { adapter in adapter.onChange?(nil) }
        }
        guard id != Self.clearedRecordID else { return }
        let cutoff = clearedBefore
        let events = state.elements.values.filter { event in cutoff.map { event.startAt >= $0 } ?? true }
        recorder.applySynced(events.sorted { $0.startAt < $1.startAt })
    }

    // MARK: 内部

    private func recorderDidChange(_ change: ListeningLogChange) {
        switch change {
        case .appended(let events):
            deliverLocal(events)
        case .cleared(let date):
            pendingClear = date
            onChange?(nil)
            pendingClear = nil
        }
    }

    /// 把本机事件按月桶交给协调器差分。
    private func deliverLocal(_ events: [ListeningEvent]) {
        guard !events.isEmpty else { return }
        for (key, group) in SyncListeningBucket.grouped(events) {
            pendingEvents[Self.recordID(bucket: key), default: []] += group
        }
        onChange?(Set(pendingEvents.keys))
        pendingEvents = [:]
    }

    private func remember(_ date: Date) {
        guard clearedBefore.map({ date > $0 }) ?? true else { return }
        clearedBefore = date
        // 存不下时本次运行仍按新的清除时间；下次收到带清除时间的记录会再记。
        try? fileStore.save(
            ListeningSyncMarker(clearedBeforeSeconds: date.timeIntervalSince1970),
            forKey: .listeningSyncCleared,
            excludedFromBackup: true
        )
    }

    /// 排在之前的异步工作之后，在主线程上做（不在协调器处理远端记录的中途）。
    private func enqueueWork(_ body: @escaping @MainActor (ListeningSyncAdapter) async -> Void) {
        let previous = work
        work = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            await body(self)
        }
    }
}

extension StoreKey {
    /// 收听日志同步已知的全局清除时间（`ListeningSyncAdapter`）。
    static let listeningSyncCleared = StoreKey(rawValue: "listeningSyncCleared")
}

/// 全局清除时间存成秒数（`JSONFileStore` 的日期只到秒，这里要与状态里的毫秒精确一致）。
private nonisolated struct ListeningSyncMarker: Codable {
    var clearedBeforeSeconds: Double
}
