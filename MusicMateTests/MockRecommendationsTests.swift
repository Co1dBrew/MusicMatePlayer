#if DEBUG_PANEL
import Foundation
import MusicMateCore
import Testing
@testable import MusicMate

/// 推荐与电台（1.2，FR-REC-02）：`MockMusicRepository` 的新方法与故障注入、`RecommendationShelf.displayable(_:)`。
@MainActor
struct MockRecommendationsTests {
    private let repository = MockMusicRepository(latency: .zero)

    @Test func displayableDedupesItemsAndDropsEmptyShelves() {
        let station = RecommendedItem.station(StationItem(id: "1", name: "A"))
        let album = RecommendedItem.album(AlbumItem(id: "1", title: "B", artistName: "X", source: .catalog, trackCount: 1))
        #expect(station.id != album.id)
        let shelves = [
            RecommendationShelf(id: "s1", items: [station, album, station]),
            RecommendationShelf(id: "s2", title: "空", items: []),
            RecommendationShelf(id: "s1", items: [album]),
            RecommendationShelf(id: "s3", title: "T", items: [album]),
        ]
        let result = RecommendationShelf.displayable(shelves)
        #expect(result.map(\.id) == ["s1", "s3"])
        #expect(result.first?.items == [station, album])
    }

    @Test func recommendationShelvesAreDeterministicAndMixed() async throws {
        let shelves = try await repository.personalRecommendations()
        // 假数据里的空货架被丢掉
        #expect(shelves.map(\.id) == ["mock-rec-for-you", "mock-rec-playlists", "mock-rec-stations"])
        #expect(shelves.allSatisfy { !$0.items.isEmpty && $0.title != nil })
        #expect(shelves.allSatisfy { Set($0.items.map(\.id)).count == $0.items.count })
        #expect(shelves.first?.reason != nil)
        #expect(shelves.first?.nextRefreshDate != nil)

        let items = shelves.flatMap(\.items)
        let albums = items.compactMap { if case .album(let album) = $0 { album } else { nil } }
        let playlists = items.compactMap { if case .playlist(let playlist) = $0 { playlist } else { nil } }
        let stations = items.compactMap { if case .station(let station) = $0 { station } else { nil } }
        #expect(!albums.isEmpty && albums.allSatisfy { $0.source == .catalog })
        #expect(!playlists.isEmpty && playlists.allSatisfy { $0.source == .catalog })
        #expect(stations.count == 5)
        #expect(stations.allSatisfy { $0.isPlayable })
        #expect(stations.count { $0.isLive } == 1)

        let again = try await MockMusicRepository(latency: .zero).personalRecommendations()
        #expect(again == shelves)
        #expect(repository.requestCount == 1)
    }

    @Test func similarArtistsAndStations() async throws {
        let catalogArtist = try #require(repository.data.catalogArtists.first)
        let similar = try await repository.similarArtists(catalogArtist)
        #expect(similar.count == MockMusicRepository.similarArtistCount)
        #expect(!similar.contains { $0.id == catalogArtist.id })
        #expect(similar.allSatisfy { $0.source == .catalog })
        #expect(Set(similar.map(\.id)).count == similar.count)

        // 资料库艺人按同名的曲库艺人算
        let libraryArtist = try #require(repository.data.libraryArtists.first { $0.name == catalogArtist.name })
        #expect(try await repository.similarArtists(libraryArtist) == similar)
        let station = try #require(try await repository.artistStation(libraryArtist))
        #expect(try await repository.artistStation(catalogArtist) == station)
        #expect(station.isPlayable)
        #expect(!station.isLive)

        let unknown = ArtistItem(id: "no-such-artist", name: "Nobody", source: .catalog)
        await #expect(throws: MusicDataError.notFound) { try await repository.similarArtists(unknown) }
        await #expect(throws: MusicDataError.notFound) { try await repository.artistStation(unknown) }

        // 歌曲电台：曲库歌曲、有 ISRC 的资料库歌曲有；没有 ISRC 的资料库歌曲换不到曲库歌曲，为 nil
        let catalogSong = try #require(repository.data.catalogSongs.first)
        #expect(try await repository.trackStation(catalogSong) != nil)
        let withISRC = try #require(repository.data.librarySongs.first { $0.ref.isrc != nil })
        let libraryStation = try #require(try await repository.trackStation(withISRC))
        #expect(libraryStation.id.hasPrefix("ra.mock-song-"))
        let withoutISRC = try #require(repository.data.librarySongs.first { $0.ref.isrc == nil })
        #expect(try await repository.trackStation(withoutISRC) == nil)
        let unknownTrack = TrackItem(id: "no-such-song", ref: TrackRef(catalogId: "no-such-song")!, title: "X", artistName: "Y", source: .catalog)
        await #expect(throws: MusicDataError.notFound) { try await repository.trackStation(unknownTrack) }
    }

    @Test func emptyAndFailingModes() async throws {
        let artist = try #require(repository.data.catalogArtists.first)
        let track = try #require(repository.data.catalogSongs.first)

        repository.recommendationsMode = .empty
        #expect(try await repository.personalRecommendations().isEmpty)
        #expect(try await repository.similarArtists(artist).isEmpty)
        #expect(try await repository.artistStation(artist) == nil)
        #expect(try await repository.trackStation(track) == nil)

        // 一直失败，直到改回 normal；其他请求不受影响
        repository.recommendationsMode = .failing(.network)
        await #expect(throws: MusicDataError.network) { try await repository.personalRecommendations() }
        await #expect(throws: MusicDataError.network) { try await repository.personalRecommendations() }
        await #expect(throws: MusicDataError.network) { try await repository.similarArtists(artist) }
        await #expect(throws: MusicDataError.network) { try await repository.artistStation(artist) }
        await #expect(throws: MusicDataError.network) { try await repository.trackStation(track) }
        #expect(try await repository.recentlyPlayed(limit: 5).isEmpty == false)

        // 一次性错误注入同样作用于推荐
        repository.recommendationsMode = .normal
        repository.failNextRequest(with: .unavailable)
        await #expect(throws: MusicDataError.unavailable) { try await repository.personalRecommendations() }
        #expect(try await repository.personalRecommendations().count == 3)
    }
}
#endif
