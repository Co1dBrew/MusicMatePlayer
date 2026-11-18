import Foundation
import MusicMateCore
import Observation

/// 搜索记录（“猜你喜欢 / 每日推荐”的偏好信号，Core `SearchHistoryEntry`）：只存本机的 `searchHistory.json`，不经 `AppLog`
/// （日志只记事件类型与错误码，不记搜索词）。AppEnvironment 持有唯一实例（`env.searchHistory`）。
///
/// - 只在“记录搜索与识曲记录”开启时写入（`isEnabled`，App 里读 `PersonalizationSettings.recommendationSignalsEnabled`）；
///   关闭时 `record` 系列什么也不做，已有记录保留（清除见 `clearAll()`）。
/// - 新的在前。同一搜索词（去首尾空白、不区分大小写）再搜时移到最前，时间与写法换成这次的，已挂的选择保留；
///   所以每个词只有一条。
/// - 只留最近 `retentionDays` 天、最多 `maxEntryCount` 条：加载与每次保存时修剪（加载时修掉了就写回磁盘）。
/// - 每次修改先保存、成功后才更新内存并加 `changeToken`；保存失败只记错误码，内存保持原样。
@MainActor
@Observable
final class SearchHistoryStore {
    nonisolated static let maxEntryCount = 200
    nonisolated static let retentionDays = 180

    /// 全部记录，新的在前。
    private(set) var entries: [SearchHistoryEntry] = []
    /// 记录变了就加 1（写入、清除）；依赖搜索记录的界面观察它（或 `PreferenceSignalsCollector.changeToken`）重算。
    private(set) var changeToken = 0

    var count: Int { entries.count }

    @ObservationIgnored private let store: JSONFileStore
    @ObservationIgnored private let log: AppLog
    @ObservationIgnored private let now: @MainActor () -> Date
    @ObservationIgnored private let isEnabled: @MainActor () -> Bool
    /// iCloud 同步（FR-SYNC-01，`HistorySyncAdapter` 设置）：每次写入成功后调用（含写回）；`clearAll()` 时附清除时间。
    @ObservationIgnored var onSyncChange: (@MainActor (_ clearedAt: Date?) -> Void)?
    /// 记录文件读得出来（或还没有）。读不了（如设备尚未解锁）时同步不比较、不写回；保存或清除成功后为 true。
    @ObservationIgnored private var isReadable = true
    private nonisolated static let retention = HistoryRetention(maxCount: maxEntryCount, days: retentionDays)

    init(
        store: JSONFileStore,
        log: AppLog,
        now: @escaping @MainActor () -> Date = { .now },
        isEnabled: @escaping @MainActor () -> Bool
    ) {
        self.store = store
        self.log = log
        self.now = now
        self.isEnabled = isEnabled
        let file = store.load(HistoryFile<SearchHistoryEntry>.self, forKey: .searchHistory)
        isReadable = file != nil || !store.exists(forKey: .searchHistory)
        let loaded = file?.entries ?? []
        let pruned = Self.retention.pruned(loaded, now: now(), date: \.date)
        entries = pruned
        if pruned.count != loaded.count {
            do {
                try store.save(HistoryFile(entries: pruned), forKey: .searchHistory, excludedFromBackup: true)
            } catch {
                log.error(.store, "searchHistory prune save failed: \(AppLog.code(of: error))")
            }
        }
    }

    // MARK: 读取

    /// 最近的搜索词（新的在前，已去重），最多 `limit` 个。
    func recentQueries(limit: Int) -> [String] {
        entries.prefix(max(0, limit)).map(\.query)
    }

    // MARK: 记录（开关关闭时不写）

    /// 记一次搜索：这个词已有记录时移到最前并更新时间与写法（保留已挂的选择），否则新建。空白搜索词不记。
    func record(query: String) {
        guard isEnabled() else { return }
        let text = Self.trimmed(query)
        guard !text.isEmpty else { return }
        var updated = entries
        var entry = SearchHistoryEntry(query: text, date: now())
        if let index = Self.index(of: text, in: updated) {
            entry.selection = updated.remove(at: index).selection
        }
        updated.insert(entry, at: 0)
        commit(updated)
    }

    /// 从这个词的搜索结果里打开 / 播放了条目：挂到该词最新一条记录上（覆盖之前的选择，时间不变）；
    /// 还没有这个词的记录时新建一条。空白搜索词不记。
    func recordSelection(_ selection: SearchHistoryEntry.Selection, forQuery query: String) {
        guard isEnabled() else { return }
        let text = Self.trimmed(query)
        guard !text.isEmpty else { return }
        var updated = entries
        if let index = Self.index(of: text, in: updated) {
            guard updated[index].selection != selection else { return }
            updated[index].selection = selection
        } else {
            updated.insert(SearchHistoryEntry(query: text, date: now(), selection: selection), at: 0)
        }
        commit(updated)
    }

    // MARK: 清除

    /// 删除全部搜索记录（不看开关），成功后一并删除由它算出的每日推荐缓存。失败时记错误码并抛出，内存保持原样。
    func clearAll() throws {
        do {
            try store.remove(forKey: .searchHistory)
        } catch {
            log.error(.store, "searchHistory clear failed: \(AppLog.code(of: error))")
            throw error
        }
        DailyRecommendationsCache.discard(in: store, log: log)
        entries = []
        isReadable = true
        changeToken &+= 1
        log.info(.store, "searchHistory cleared")
        onSyncChange?(now())
    }

    // MARK: iCloud 同步（FR-SYNC-01）

    /// 同步用的本机记录（时间取整到秒）；文件读不了时为 nil。
    var syncEntries: [SearchHistoryEntry]? {
        isReadable ? entries.map(\.syncNormalized) : nil
    }

    /// 写回别的设备的记录（不看开关）：与本机记录合并（同一个词取较新的），去掉早于 `clearedBefore` 的（有设备清除过），
    /// 照本机规则修剪后保存。文件读不了时不写，免得盖掉读不出来的记录。
    func applySynced(_ synced: [SearchHistoryEntry], clearedBefore: Date?) {
        guard isReadable else { return }
        var merged = SyncAppendOnlySet(entries.map(\.syncNormalized), clearedBefore: clearedBefore)
        for entry in synced {
            merged.insert(entry)
        }
        commit(merged.newestFirst)
    }

    // MARK: 内部

    /// 修剪后保存，成功才更新内存并加 `changeToken`；修剪后与现有记录相同时什么也不做。
    private func commit(_ updated: [SearchHistoryEntry]) {
        let pruned = Self.retention.pruned(updated, now: now(), date: \.date)
        guard pruned != entries else { return }
        do {
            try store.save(HistoryFile(entries: pruned), forKey: .searchHistory, excludedFromBackup: true)
        } catch {
            log.error(.store, "searchHistory save failed: \(AppLog.code(of: error))")
            return
        }
        entries = pruned
        isReadable = true
        changeToken &+= 1
        onSyncChange?(nil)
    }

    private nonisolated static func trimmed(_ query: String) -> String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 同一搜索词（已去首尾空白，比较时不区分大小写）最新一条的位置。
    private nonisolated static func index(of text: String, in entries: [SearchHistoryEntry]) -> Int? {
        entries.firstIndex { trimmed($0.query).caseInsensitiveCompare(text) == .orderedSame }
    }
}

extension StoreKey {
    /// 搜索记录（`SearchHistoryStore`）。
    static let searchHistory = StoreKey(rawValue: "searchHistory")
}

// MARK: - 搜索 / 识曲记录共用

/// 记录的保留规则：只留最近 `maxAge` 内、最多 `maxCount` 条。
nonisolated struct HistoryRetention: Sendable {
    let maxCount: Int
    let maxAge: TimeInterval

    init(maxCount: Int, days: Int) {
        self.maxCount = maxCount
        self.maxAge = TimeInterval(days) * 24 * 60 * 60
    }

    /// 去掉早于 `now - maxAge` 的，再取前 `maxCount` 条（`entries` 为新的在前）。
    func pruned<Entry>(_ entries: [Entry], now: Date, date: (Entry) -> Date) -> [Entry] {
        let cutoff = now.addingTimeInterval(-maxAge)
        return Array(entries.filter { date($0) >= cutoff }.prefix(maxCount))
    }
}

/// 记录文件（`<key>.json`）的格式。
nonisolated struct HistoryFile<Entry: Codable>: Codable {
    var version = 1
    var entries: [Entry]
}
