import Foundation
import MusicMateCore

/// 能接入 iCloud 同步的本机记录 store（搜索记录、识曲记录）。
@MainActor
protocol SyncedHistoryStore: AnyObject {
    associatedtype Entry: SyncAppendOnlyElement

    /// 本机最多留几条；云端状态按同样的条数修剪。
    static var maxEntryCount: Int { get }
    /// 本机记录（同步用的形式，见 `syncNormalized`）；文件读不了时为 `nil`。
    var syncEntries: [Entry]? { get }
    /// 每次写入成功后调用（含写回）；用户清除时附清除时间。
    var onSyncChange: (@MainActor (_ clearedAt: Date?) -> Void)? { get set }
    /// 写回别的设备的记录（不看开关）：与本机记录合并，去掉早于 `clearedBefore` 的，照本机规则修剪后保存。
    func applySynced(_ entries: [Entry], clearedBefore: Date?)
}

/// 搜索记录 / 识曲记录接入 iCloud 同步（FR-SYNC-01）：各一条记录（`searchHistory`、`recognitionHistory`），状态是
/// `SyncAppendOnlySet`（只追加；搜索按规范化的搜索词去重、同词取较新的，识曲按识别时间 + 歌名 + 艺人）。
///
/// - 本机 → 状态：把本机记录都 `insert` 进去（已有的不变），没有本机删除：本机修剪掉的不算删除，读不了文件时什么也不加。
/// - 清除：store 的 `clearAll()` 成功后报来清除时间（明确信号）；协调器收到通知就同步算差分，所以只在这次 `onChange` 期间
///   `clear(before:)`，没在跟踪时（从没开启过同步）不同步。清除在所有设备生效，之后新记的照常同步。
/// - 云端状态按本机同样的条数上限确定性修剪（按记录时间新的在前、再按 ID），单条记录不会无限增长；修剪不算删除。
/// - 写回：`applySynced`（不看“记录搜索与识曲记录”开关）；写回后的记录都在状态里，写回引起的通知差分不出变化，不回声。
@MainActor
final class HistorySyncAdapter<Store: SyncedHistoryStore>: SyncAdapter {
    typealias State = SyncAppendOnlySet<Store.Entry>

    let store: Store
    let recordID: SyncRecordID
    var onChange: (@MainActor (_ ids: Set<SyncRecordID>?) -> Void)?
    var recordType: SyncRecordType { recordID.type }

    /// 只在 `onChange` 调用期间有值：本机刚做的清除。
    private var pendingClear: Date?

    init(store: Store, recordID: SyncRecordID) {
        self.store = store
        self.recordID = recordID
        store.onSyncChange = { [weak self] clearedAt in
            guard let self else { return }
            pendingClear = clearedAt
            onChange?([self.recordID])
            pendingClear = nil
        }
    }

    /// 按本机上限修剪：新的在前（时间相同按 ID），留前 `maxEntryCount` 条；清除时间不变。
    static func trimmed(_ state: State) -> State {
        guard state.count > Store.maxEntryCount else { return state }
        return State(state.newestFirst.prefix(Store.maxEntryCount), clearedBefore: state.clearedBefore)
    }

    // MARK: SyncAdapter

    func currentRecordIDs() -> Set<SyncRecordID> {
        (store.syncEntries ?? []).isEmpty && pendingClear == nil ? [] : [recordID]
    }

    func initialPayloads(origin: String) -> [SyncRecordID: State] {
        guard let entries = store.syncEntries, !entries.isEmpty else { return [:] }
        return [recordID: Self.trimmed(State(entries))]
    }

    func updatedPayload(previous: State?, for id: SyncRecordID, now: Date, origin: String) -> State? {
        guard id == recordID else { return previous }
        let entries = store.syncEntries ?? []
        guard previous != nil || !entries.isEmpty || pendingClear != nil else { return previous }
        var state = previous ?? State()
        if let pendingClear { state.clear(before: pendingClear) }
        for entry in entries {
            state.insert(entry)
        }
        return Self.trimmed(state)
    }

    func merge(_ local: State, _ remote: State) -> State {
        Self.trimmed(local.merged(with: remote))
    }

    func apply(_ state: State, for id: SyncRecordID) {
        guard id == recordID else { return }
        store.applySynced(state.newestFirst, clearedBefore: state.clearedBefore)
    }
}

extension SyncRecordID {
    /// 搜索记录（`SearchHistoryStore`）。
    nonisolated static let searchHistory = SyncRecordID(type: .searchHistory, name: "searchHistory")
    /// 识曲记录（`RecognitionHistoryStore`）。
    nonisolated static let recognitionHistory = SyncRecordID(type: .recognitionHistory, name: "recognitionHistory")
}

extension SearchHistoryStore: SyncedHistoryStore {}
extension RecognitionHistoryStore: SyncedHistoryStore {}

extension SearchHistoryEntry {
    /// 同步用的形式：时间取整到秒（本机存储读回的精度），同一条记录读回前后相等。
    nonisolated var syncNormalized: SearchHistoryEntry {
        var entry = self
        entry.date = syncDate
        return entry
    }
}

extension RecognitionHistoryEntry {
    /// 同步用的形式：时间取整到秒（本机存储读回的精度），同一条记录读回前后相等。
    nonisolated var syncNormalized: RecognitionHistoryEntry {
        var entry = self
        entry.date = syncDate
        return entry
    }
}
