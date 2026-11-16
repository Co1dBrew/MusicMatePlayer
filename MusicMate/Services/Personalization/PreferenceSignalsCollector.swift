import Foundation
import MusicMateCore

/// 汇总“猜你喜欢 / 每日推荐”的本机偏好信号（Core `PreferenceSignals`，交给 `PreferenceProfileBuilder`）。
/// AppEnvironment 持有唯一实例（`env.signalsCollector`，第一次用到时创建）。
///
/// - `library`：资料库快照（`env.librarySnapshot`，有效期内用缓存）的 `ruleTracks`；未授权或取不到时为空。
/// - `listeningEvents`：只在收听日志开启时取最近 `listeningLookbackDays` 天（`ListeningRecorder.events(since:)`）。
/// - `savedTracks`：本机歌单的全部条目（用户主动保存的，不看开关）；收藏歌单里的 `isFavorite = true`，其余 `false`。
///   同一首歌（`TrackRef.match`）既收藏又在别的歌单里时给两条（与 Core `SavedTrackSignal` 约定一致）；
///   在多个非收藏歌单里只算一条 `false`，取最近的加入时间。
/// - `searches` / `recognitions`：只在“记录搜索与识曲记录”（`PersonalizationSettings`）开启时取。
///
/// 感知“信号变了”：`changeToken` 是收听日志、两个开关、搜索 / 识曲记录与本机歌单各自 `changeToken` 的和
/// （各项只增不减，和也只增）。读取经过这些 `@Observable` 对象，SwiftUI 能追踪，界面写
/// `.task(id: env.signalsCollector.changeToken) { signals = await env.signalsCollector.collect() }` 即可。
/// 不计入：平常播放写入的收听记录（同 `ListeningRecorder.changeToken`）、资料库变化（快照按有效期刷新），下次进入页面时再取。
@MainActor
final class PreferenceSignalsCollector {
    /// 各来源的读法（注入，便于单测）。
    struct Sources {
        /// 资料库曲目；未授权、取不到时返回空。
        var library: @MainActor () async -> [RuleTrack]
        var isListeningLogEnabled: @MainActor () -> Bool
        /// 开始时间不早于参数的收听事件。
        var listeningEvents: @MainActor (_ since: Date) async -> [ListeningEvent]
        var localPlaylists: @MainActor () -> (playlists: [LocalPlaylist], favoritesPlaylistID: UUID?)
        var areRecommendationSignalsEnabled: @MainActor () -> Bool
        var searches: @MainActor () -> [SearchHistoryEntry]
        var recognitions: @MainActor () -> [RecognitionHistoryEntry]
        /// 合并的变化计数（见类型说明）。
        var changeToken: @MainActor () -> Int
    }

    /// 收听日志取最近多少天（与 `ListeningLogStore` 的保留期限一致）。
    nonisolated static let listeningLookbackDays = 365

    private let sources: Sources
    private let now: @MainActor () -> Date

    init(sources: Sources, now: @escaping @MainActor () -> Date = { .now }) {
        self.sources = sources
        self.now = now
    }

    /// App 用：从各服务读取。`library` 由调用方给（AppEnvironment 按授权与当前数据仓库读 `librarySnapshot`）。
    convenience init(
        listening: ListeningRecorder,
        personalization: PersonalizationSettings,
        searchHistory: SearchHistoryStore,
        recognitionHistory: RecognitionHistoryStore,
        localPlaylists: LocalPlaylistStore,
        library: @escaping @MainActor () async -> [RuleTrack],
        now: @escaping @MainActor () -> Date = { .now }
    ) {
        self.init(
            sources: Sources(
                library: library,
                isListeningLogEnabled: { listening.isEnabled },
                listeningEvents: { await listening.events(since: $0) },
                localPlaylists: { (localPlaylists.playlists, localPlaylists.favoritesPlaylistID) },
                areRecommendationSignalsEnabled: { personalization.recommendationSignalsEnabled },
                searches: { searchHistory.entries },
                recognitions: { recognitionHistory.entries },
                changeToken: {
                    listening.changeToken &+ personalization.changeToken &+ searchHistory.changeToken
                        &+ recognitionHistory.changeToken &+ localPlaylists.changeToken
                }
            ),
            now: now
        )
    }

    /// 信号或开关变了就变（只增）。
    var changeToken: Int { sources.changeToken() }

    /// 按当前设置收集一次；未开启的来源为空数组。
    func collect() async -> PreferenceSignals {
        let now = now()
        let signalsEnabled = sources.areRecommendationSignalsEnabled()
        let searches = signalsEnabled ? sources.searches() : []
        let recognitions = signalsEnabled ? sources.recognitions() : []
        let local = sources.localPlaylists()
        let savedTracks = Self.savedTracks(from: local.playlists, favoritesPlaylistID: local.favoritesPlaylistID)
        var listeningEvents: [ListeningEvent] = []
        if sources.isListeningLogEnabled() {
            let start = now.addingTimeInterval(-TimeInterval(Self.listeningLookbackDays) * 24 * 60 * 60)
            listeningEvents = await sources.listeningEvents(start)
        }
        let library = await sources.library()
        return PreferenceSignals(
            library: library,
            listeningEvents: listeningEvents,
            savedTracks: savedTracks,
            searches: searches,
            recognitions: recognitions
        )
    }

    /// 本机歌单条目 → 收藏 / 歌单信号：先是收藏歌单的（`isFavorite = true`），再是其余歌单的（按歌单顺序，`false`）。
    /// 两组各自去重：同一首歌在组内只留第一次出现的一条，加入时间取组内最近的；所以既收藏又在别的歌单里的歌有两条。
    nonisolated static func savedTracks(from playlists: [LocalPlaylist], favoritesPlaylistID: UUID?) -> [SavedTrackSignal] {
        signals(from: playlists.filter { $0.id == favoritesPlaylistID }, isFavorite: true)
            + signals(from: playlists.filter { $0.id != favoritesPlaylistID }, isFavorite: false)
    }

    /// 一组歌单的条目 → 信号（组内按 `TrackRef.match` 去重，加入时间取最近的）。
    private nonisolated static func signals(from playlists: [LocalPlaylist], isFavorite: Bool) -> [SavedTrackSignal] {
        var result: [SavedTrackSignal] = []
        // 各种 ID → 首次出现的位置（候选，再用 `TrackRef.match` 确认），免得两两比较。
        var indexByKey: [String: Int] = [:]
        for entry in playlists.flatMap(\.entries) {
            let keys = matchKeys(for: entry.ref)
            if let existing = keys.compactMap({ indexByKey[$0] }).first(where: { result[$0].track.match(entry.ref) == .same }) {
                result[existing].addedAt = max(result[existing].addedAt ?? entry.addedAt, entry.addedAt)
                continue
            }
            for key in keys where indexByKey[key] == nil {
                indexByKey[key] = result.count
            }
            result.append(SavedTrackSignal(
                track: entry.ref,
                title: entry.title,
                artistName: entry.artistName,
                albumTitle: entry.albumTitle,
                addedAt: entry.addedAt,
                isFavorite: isFavorite
            ))
        }
        return result
    }

    private nonisolated static func matchKeys(for ref: TrackRef) -> [String] {
        [ref.isrc.map { "isrc:\($0)" }, ref.catalogId.map { "catalog:\($0)" }, ref.libraryId.map { "library:\($0)" }]
            .compactMap { $0 }
    }
}
