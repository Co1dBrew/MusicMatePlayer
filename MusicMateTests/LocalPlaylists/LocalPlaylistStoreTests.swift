import Foundation
import MusicMateCore
import Testing
@testable import MusicMate

@MainActor
struct LocalPlaylistStoreTests {
    private let fileStore = JSONFileStore(
        directory: URL.temporaryDirectory.appending(path: "LocalPlaylistStoreTests/\(UUID().uuidString)", directoryHint: .isDirectory)
    )

    private func makeStore() -> LocalPlaylistStore {
        LocalPlaylistStore(store: fileStore, log: AppLog())
    }

    private func song(_ id: String, isrc: String? = nil) -> TrackItem {
        TrackItem(id: id, ref: TrackRef(catalogId: id, isrc: isrc)!, title: "歌曲 \(id)", artistName: "测试艺人", duration: 180, source: .catalog)
    }

    @Test func newEntriesRecordAddedAtAndBumpChangeToken() throws {
        let addedAt = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let store = LocalPlaylistStore(store: fileStore, log: AppLog(), now: { addedAt })
        let playlist = try store.createPlaylist(name: "收集")
        let token = store.changeToken
        try store.add(song("1"), to: playlist.id)
        #expect(store.playlist(id: playlist.id)?.entries.first?.addedAt == addedAt)
        #expect(store.changeToken == token + 1)
        #expect(makeStore().playlist(id: playlist.id)?.entries.first?.addedAt == addedAt)
    }

    @Test func createsRenamesAndDeletesPlaylists() throws {
        let store = makeStore()
        let first = try store.createPlaylist(name: "  通勤  ")
        let second = try store.createPlaylist(name: "跑步")
        #expect(first.name == "通勤")
        #expect(store.playlists.map(\.id) == [second.id, first.id])

        #expect(throws: LocalPlaylistError.emptyName) { try store.createPlaylist(name: "   ") }
        #expect(throws: LocalPlaylistError.nameTooLong) {
            try store.createPlaylist(name: String(repeating: "长", count: LocalPlaylistStore.maxNameLength + 1))
        }

        try store.rename(id: first.id, to: "上班路上")
        #expect(store.playlist(id: first.id)?.name == "上班路上")
        try store.delete(id: second.id)
        #expect(store.playlists.map(\.id) == [first.id])
        #expect(throws: LocalPlaylistError.notFound) { try store.delete(id: second.id) }
    }

    @Test func addsWithoutDuplicatesAndRemoves() throws {
        let store = makeStore()
        let playlist = try store.createPlaylist(name: "收集")
        #expect(try store.add(song("1"), to: playlist.id))
        #expect(try store.add(song("2"), to: playlist.id))
        // 同一首歌不重复加入；ISRC 相同、曲库 ID 不同的也算同一首。
        #expect(try !store.add(song("1"), to: playlist.id))
        #expect(try store.add(song("3", isrc: "USAB12600001"), to: playlist.id))
        #expect(try !store.add(song("4", isrc: "USAB12600001"), to: playlist.id))
        #expect(store.playlist(id: playlist.id)?.entries.map(\.trackID) == ["3", "2", "1"])

        #expect(try store.remove(song("2").ref, from: playlist.id))
        #expect(try !store.remove(song("2").ref, from: playlist.id))
        #expect(store.playlist(id: playlist.id)?.tracks.map(\.id) == ["3", "1"])

        try store.moveEntries(in: playlist.id, from: IndexSet(integer: 1), to: 0)
        #expect(store.playlist(id: playlist.id)?.tracks.map(\.id) == ["1", "3"])
    }

    @Test func stationTracksCannotBeSaved() throws {
        let store = makeStore()
        let playlist = try store.createPlaylist(name: "收集")
        let id = PlayerCoordinator.unknownTrackPrefix + "abc"
        let unknown = TrackItem(id: id, ref: TrackRef(libraryId: id)!, title: "电台歌曲", artistName: "", source: .catalog)
        #expect(!LocalPlaylistStore.canSave(unknown))
        #expect(throws: LocalPlaylistError.trackNotSavable) { try store.add(unknown, to: playlist.id) }
        #expect(throws: LocalPlaylistError.trackNotSavable) { try store.toggleFavorite(unknown) }
        #expect(store.playlists.count == 1)
    }

    @Test func favoriteTogglesAndCreatesTheDefaultPlaylistOnFirstUse() throws {
        let store = makeStore()
        #expect(store.favoritesPlaylist == nil)
        #expect(try store.toggleFavorite(song("1")) == .added(playlistName: LocalPlaylistStore.defaultFavoritesName))
        let favorites = try #require(store.favoritesPlaylist)
        #expect(favorites.name == LocalPlaylistStore.defaultFavoritesName)
        #expect(store.isFavorite(song("1")))
        #expect(!store.isFavorite(song("2")))

        #expect(try store.toggleFavorite(song("1")) == .removed(playlistName: favorites.name))
        #expect(!store.isFavorite(song("1")))
        #expect(store.playlists.count == 1)

        // 换目标：之后收藏进新选的歌单。
        let other = try store.createPlaylist(name: "夜间")
        try store.setFavoritesPlaylist(id: other.id)
        #expect(try store.toggleFavorite(song("2")) == .added(playlistName: "夜间"))
        #expect(store.playlist(id: other.id)?.tracks.map(\.id) == ["2"])

        // 目标被删：目标清空，下次收藏重新新建。
        try store.delete(id: other.id)
        #expect(store.favoritesPlaylistID == nil)
        #expect(throws: LocalPlaylistError.notFound) { try store.setFavoritesPlaylist(id: other.id) }
    }

    @Test func stateSurvivesRelaunch() throws {
        let store = makeStore()
        let playlist = try store.createPlaylist(name: "收集")
        try store.add(song("1"), to: playlist.id)
        try store.setFavoritesPlaylist(id: playlist.id)

        let relaunched = makeStore()
        // 日期存盘只精确到秒，不直接比较整个值。
        #expect(relaunched.playlists.map(\.id) == store.playlists.map(\.id))
        #expect(relaunched.playlists.map(\.name) == ["收集"])
        #expect(relaunched.playlists.first?.entries.map(\.id) == store.playlists.first?.entries.map(\.id))
        #expect(relaunched.favoritesPlaylistID == playlist.id)
        #expect(relaunched.isFavorite(song("1")))
        let track = try #require(relaunched.playlists.first?.tracks.first)
        #expect(track.title == "歌曲 1")
        #expect(track.duration == 180)
        #expect(track.source == .catalog)
    }
}

@MainActor
struct LocalPlaylistLibraryRowsTests {
    private func playlist(_ name: String) -> LocalPlaylist {
        LocalPlaylist(id: UUID(), name: name, createdAt: Date(timeIntervalSince1970: 0))
    }

    @Test func emptyFilterShowsAll() {
        let all = [playlist("我的收藏"), playlist("Road Trip")]
        #expect(LocalPlaylistLibraryRows.visible(all, filterText: "  ").map(\.name) == ["我的收藏", "Road Trip"])
    }

    @Test func filterMatchesNameIgnoringCase() {
        let all = [playlist("我的收藏"), playlist("Road Trip")]
        #expect(LocalPlaylistLibraryRows.visible(all, filterText: "road").map(\.name) == ["Road Trip"])
        #expect(LocalPlaylistLibraryRows.visible(all, filterText: "没有").isEmpty)
    }
}
