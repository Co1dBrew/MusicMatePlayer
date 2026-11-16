import Foundation
import MusicMateCore

/// 每日推荐的本机缓存（`StoreKey.dailyRecommendations`，`JSONFileStore`；文件损坏时由 `JSONFileStore` 隔离、按没有缓存处理）。
///
/// - `current`：最近一次生成的推荐。是当天的、且不是离线兜底（`.libraryOnlyOffline`）时当天直接用，不再生成。
/// - `previous`：`current` 之前那一天的推荐；当天重试生成时用它排除前一天的歌（`DailyMixComposer` 的 `previousDay`）。
nonisolated struct DailyRecommendationsCache: Codable, Sendable, Hashable {
    var current: DailyMix?
    var previous: DailyMix?

    init(current: DailyMix? = nil, previous: DailyMix? = nil) {
        self.current = current
        self.previous = previous
    }

    /// `day` 当天可直接用的推荐：`current` 是当天的，且不是离线兜底（离线生成的下次 `load()` 重试）。
    func usableMix(for day: String) -> DailyMix? {
        guard let current, current.isCurrent(day: day), current.note != .libraryOnlyOffline else { return nil }
        return current
    }

    /// 生成 `day` 的推荐时要排除的“前一天”的曲目：`current` 不是当天的就用它，否则（当天重试）用 `previous`。
    func previousDayTracks(for day: String) -> [TrackRef] {
        let reference = current?.isCurrent(day: day) == true ? previous : current
        return reference?.items.map(\.track) ?? []
    }

    /// 存入新生成的 `mix`：它成为 `current`；原来的 `current` 不是同一天的就移为 `previous`，同一天的（重试）直接替换。
    func storing(_ mix: DailyMix) -> DailyRecommendationsCache {
        if let current, !current.isCurrent(day: mix.day) {
            return DailyRecommendationsCache(current: mix, previous: current)
        }
        return DailyRecommendationsCache(current: mix, previous: previous)
    }
}

extension DailyRecommendationsCache {
    /// 删除每日推荐缓存：它由收听日志、搜索与识曲记录算出，清除这些记录后调用（下次进入每日推荐重新生成）。
    /// 删除失败只记日志，不影响清除记录本身的结果。
    @MainActor static func discard(in store: JSONFileStore, log: AppLog) {
        do {
            try store.remove(forKey: .dailyRecommendations)
        } catch {
            log.error(.store, "dailyRecommendations discard failed: \(AppLog.code(of: error))")
        }
    }
}

extension StoreKey {
    /// 每日推荐的缓存（`DailyRecommendationsCache`；写入时排除备份，见 `DailyRecommendationsModel`）。
    static let dailyRecommendations = StoreKey(rawValue: "dailyRecommendations")
}
