import Foundation
import MusicMateCore
import Testing
@testable import MusicMate

/// 每日推荐页“添加到歌单”：全部可播放条目（或选择模式下选中的）一次加入 MusicMate 歌单，已在歌单里的跳过并计数。
@MainActor
struct DailyRecommendationsAddToPlaylistTests {
    private let fileStore = JSONFileStore(
        directory: URL.temporaryDirectory.appending(
            path: "DailyRecommendationsAddToPlaylistTests/\(UUID().uuidString)", directoryHint: .isDirectory
        )
    )

    /// Mock 资料库里前 5 首可播放的歌（各不相同）。
    private static let songs = Array(MockMusicRepository(latency: .zero).data.librarySongs.filter(\.isPlayable).prefix(5))

    /// 第 i 首的条目；`resolved: false` 为不可播放的占位。
    private static func entry(_ index: Int, resolved: Bool = true) -> DailyRecommendationEntry {
        let song = songs[index]
        let item = DailyMixItem(
            track: song.ref, title: song.title, artistName: song.artistName, isInLibrary: true,
            source: .library(reasonMessage: "你常听")
        )
        return DailyRecommendationEntry(
            track: resolved ? song : DailyRecommendationsModel.placeholder(for: item), item: item, isResolved: resolved
        )
    }

    private func makeStore() -> LocalPlaylistStore {
        LocalPlaylistStore(store: fileStore, log: AppLog())
    }

    @Test func addsAllPlayableEntriesAndSkipsOnesAlreadyInPlaylist() throws {
        let store = makeStore()
        let playlist = try store.createPlaylist(name: "通勤")
        let entries = [Self.entry(0), Self.entry(1, resolved: false), Self.entry(2), Self.entry(3)]
        let playable = DailyRecommendationsPresentation.playableTracks(entries)
        #expect(playable.map(\.id) == [Self.songs[0].id, Self.songs[2].id, Self.songs[3].id])
        try store.add(Self.songs[2], to: playlist.id)

        let result = try store.addAll(playable, to: playlist.id)
        #expect(result == LocalPlaylistBatchAddResult(playlistName: "通勤", added: 2, skipped: 1))
        #expect(result.notice == "已添加 2 首到「通勤」（1 首已在歌单里，已跳过）")
        // 新加入的按显示顺序排在最前；占位条目没有加入。
        let refs = try #require(store.playlist(id: playlist.id)).entries.map(\.ref)
        #expect(refs.map(\.preferredKey) == [Self.songs[0], Self.songs[3], Self.songs[2]].map(\.ref.preferredKey))
        #expect(!refs.contains { $0.match(Self.songs[1].ref) == .same })
    }

    @Test func noticeDescribesAddedAndAllSkipped() {
        #expect(LocalPlaylistBatchAddResult(playlistName: "我的收藏", added: 3, skipped: 0).notice == "已添加 3 首到「我的收藏」")
        #expect(LocalPlaylistBatchAddResult(playlistName: "我的收藏", added: 0, skipped: 2).notice == "这些歌曲已经都在「我的收藏」里")
    }

    @Test func selectionModeAddsOnlySelectedTracksInDisplayOrder() throws {
        let store = makeStore()
        let favorites = try store.createPlaylist(name: "我的收藏")
        let playable = DailyRecommendationsPresentation.playableTracks((0 ..< 5).map { Self.entry($0) })
        let selection = TrackSelectionModel()
        selection.begin()
        // 全选 / 取消全选。
        selection.selectAll(playable)
        #expect(selection.containsAll(playable))
        selection.clear()
        #expect(selection.isEmpty)

        selection.toggle(playable[3])
        selection.toggle(playable[1])
        let picked = selection.selectedTracks(orderedBy: playable)
        #expect(picked.map(\.id) == [playable[1].id, playable[3].id])
        let result = try store.addAll(picked, to: favorites.id)
        #expect(result == LocalPlaylistBatchAddResult(playlistName: "我的收藏", added: 2, skipped: 0))
        #expect(store.playlist(id: favorites.id)?.entries.map(\.ref.preferredKey) == picked.map(\.ref.preferredKey))
    }
}
