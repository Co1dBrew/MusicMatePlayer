import Foundation
import MusicMateCore
import Observation

/// 识曲记录（“猜你喜欢 / 每日推荐”的偏好信号，Core `RecognitionHistoryEntry`）：只存本机的 `recognitionHistory.json`，
/// 不经 `AppLog`。AppEnvironment 持有唯一实例（`env.recognitionHistory`）。
///
/// - 只在“记录搜索与识曲记录”开启时写入（`isEnabled`）；关闭时 `record` 什么也不做，已有记录保留（清除见 `clearAll()`）。
/// - 按识别时间新的在前；同一首歌识别多次各记一条（重复识别本身就是信号）。
/// - 只留最近 `retentionDays` 天、最多 `maxEntryCount` 条：加载与每次保存时修剪（加载时修掉了就写回磁盘）。
/// - 每次修改先保存、成功后才更新内存并加 `changeToken`；保存失败只记错误码，内存保持原样。
@MainActor
@Observable
final class RecognitionHistoryStore {
    nonisolated static let maxEntryCount = 200
    nonisolated static let retentionDays = 365

    /// 全部记录，新的在前。
    private(set) var entries: [RecognitionHistoryEntry] = []
    /// 记录变了就加 1（写入、清除）。
    private(set) var changeToken = 0

    var count: Int { entries.count }

    @ObservationIgnored private let store: JSONFileStore
    @ObservationIgnored private let log: AppLog
    @ObservationIgnored private let now: @MainActor () -> Date
    @ObservationIgnored private let isEnabled: @MainActor () -> Bool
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
        let loaded = store.load(HistoryFile<RecognitionHistoryEntry>.self, forKey: .recognitionHistory)?.entries ?? []
        let pruned = Self.retention.pruned(loaded, now: now(), date: \.date)
        entries = pruned
        if pruned.count != loaded.count {
            do {
                try store.save(HistoryFile(entries: pruned), forKey: .recognitionHistory, excludedFromBackup: true)
            } catch {
                log.error(.store, "recognitionHistory prune save failed: \(AppLog.code(of: error))")
            }
        }
    }

    /// 记一条识曲结果（按 `entry.date` 插到对应位置）。开关关闭时不记。
    func record(_ entry: RecognitionHistoryEntry) {
        guard isEnabled() else { return }
        var updated = entries
        let index = updated.firstIndex { $0.date <= entry.date } ?? updated.endIndex
        updated.insert(entry, at: index)
        let pruned = Self.retention.pruned(updated, now: now(), date: \.date)
        guard pruned != entries else { return }
        do {
            try store.save(HistoryFile(entries: pruned), forKey: .recognitionHistory, excludedFromBackup: true)
        } catch {
            log.error(.store, "recognitionHistory save failed: \(AppLog.code(of: error))")
            return
        }
        entries = pruned
        changeToken &+= 1
    }

    /// 删除全部识曲记录（不看开关），成功后一并删除由它算出的每日推荐缓存。失败时记错误码并抛出，内存保持原样。
    func clearAll() throws {
        do {
            try store.remove(forKey: .recognitionHistory)
        } catch {
            log.error(.store, "recognitionHistory clear failed: \(AppLog.code(of: error))")
            throw error
        }
        DailyRecommendationsCache.discard(in: store, log: log)
        entries = []
        changeToken &+= 1
        log.info(.store, "recognitionHistory cleared")
    }
}

extension StoreKey {
    /// 识曲记录（`RecognitionHistoryStore`）。
    static let recognitionHistory = StoreKey(rawValue: "recognitionHistory")
}

extension RecognitionHistoryStore {
    /// 听歌识曲识别成功（`MusicRecognitionService` 的 `onMatched`）：按当前时间记一条（开关关闭时不写）。
    func record(_ song: RecognizedSong) {
        record(RecognitionHistoryEntry(recognized: song, date: now()))
    }
}

extension RecognitionHistoryEntry {
    /// 识别结果 → 识曲记录：曲库 ID / ISRC 有就带上；流派照搬 `RecognizedSong.genreNames`（没有为空）。
    nonisolated init(recognized song: RecognizedSong, date: Date) {
        self.init(
            title: song.title,
            artistName: song.artistName,
            genreNames: song.genreNames,
            track: song.track.flatMap { TrackRef(catalogId: $0.ref.catalogId, isrc: $0.ref.isrc) },
            date: date
        )
    }
}
