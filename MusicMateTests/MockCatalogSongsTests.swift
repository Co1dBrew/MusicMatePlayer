import Foundation
import MusicMateCore
import Testing
@testable import MusicMate

/// 曲库取歌（每日推荐用）两种仓库共用的规则：limit、去重、艺人名匹配、TrackItem → RuleTrack。
@MainActor
struct CatalogSongFetchTests {
    @Test func clampsLimit() {
        #expect(CatalogSongFetch.clampedLimit(0) == 1)
        #expect(CatalogSongFetch.clampedLimit(-3) == 1)
        #expect(CatalogSongFetch.clampedLimit(30) == 30)
        #expect(CatalogSongFetch.clampedLimit(10_000) == CatalogSongFetch.maxLimit)
    }

    @Test func artistKeyIgnoresCaseWidthAndWhitespace() {
        let key = CatalogSongFetch.artistKey
        #expect(key("  The   Paper\tLANTERNS ") == key("the paper lanterns"))
        #expect(key("ＭＩＲＡ\u{3000}Solano") == key("mira solano"))
        // 保留变音符号（与 Core 规则文本一致）
        #expect(key("Amélie Novak") != key("Amelie Novak"))
    }

    @Test func bestArtistPrefersExactMatchElseFirst() {
        let names = ["Echo Atlas Band", "echo  ATLAS", "ECHO ATLAS"]
        #expect(CatalogSongFetch.bestArtist(in: names, named: " Echo Atlas ", nameOf: { $0 }) == "echo  ATLAS")
        #expect(CatalogSongFetch.bestArtist(in: names, named: "Echo Atl", nameOf: { $0 }) == "Echo Atlas Band")
        #expect(CatalogSongFetch.bestArtist(in: [String](), named: "Echo", nameOf: { $0 }) == nil)
    }

    @Test func uniquedByIDKeepsFirstOccurrenceInOrder() throws {
        let first = try Self.catalogTrack(id: "1", title: "A")
        let second = try Self.catalogTrack(id: "2", title: "B")
        var duplicate = first
        duplicate.title = "A again"
        #expect([first, second, duplicate, second].uniquedByID() == [first, second])
    }

    @Test func catalogTrackConvertsToRuleTrackWithAllFields() throws {
        let item = try Self.catalogTrack(id: "1700002001", title: "晨光序章")
        let track = item.ruleTrack
        #expect(track.ref.catalogId == "1700002001")
        #expect(track.ref.isrc == "CNMMD2100001")
        #expect(track.ref.libraryId == nil)
        #expect(track.title == "晨光序章")
        #expect(track.artistName == "林间信号")
        #expect(track.albumTitle == "新的一页")
        #expect(track.genreNames == ["流行", "音乐"])
        #expect(track.duration == 187)
        #expect(track.playCount == nil && track.lastPlayedDate == nil && track.libraryAddedDate == nil)
        #expect(LibrarySnapshot.ruleTrack(from: item) == track)
    }

    private static func catalogTrack(id: String, title: String) throws -> TrackItem {
        let ref = try #require(TrackRef(catalogId: id, isrc: "CNMMD2100001"))
        return TrackItem(
            id: id, ref: ref, title: title, artistName: "林间信号", albumTitle: "新的一页", duration: 187,
            genreNames: ["流行", "音乐"], releaseDate: Date(timeIntervalSince1970: 0), source: .catalog
        )
    }
}

#if DEBUG_PANEL
/// `MockMusicRepository` 的曲库取歌：确定的曲库新歌（不在资料库）、四个方法、`catalogMode` 故障注入。
@MainActor
struct MockCatalogSongsTests {
    private let repository = MockMusicRepository(latency: .zero)
    private var data: MockMusicData { repository.data }

    @Test func discoverySongsAreDeterministicAndNotInLibrary() async throws {
        let songs = data.discoverySongs
        #expect(songs.count == 60)
        #expect(Set(songs.map(\.id)).count == songs.count)
        #expect(Set(songs.map(\.title)).count == songs.count)
        #expect(songs.allSatisfy { $0.source == .catalog && $0.ref.libraryId == nil && $0.ref.catalogId == $0.id })
        #expect(songs.allSatisfy { $0.ref.isrc != nil && $0.genreNames.count == 2 && $0.duration != nil && $0.albumTitle != nil })
        #expect(songs.allSatisfy { $0.playCount == nil && $0.lastPlayedDate == nil && $0.libraryAddedDate == nil })

        // 不在资料库：ISRC、曲库 ID、（艺人，标题）都不与资料库歌曲及其曲库版本重合
        let knownISRCs = Set((data.librarySongs + data.catalogSongs).compactMap(\.ref.isrc))
        #expect(songs.allSatisfy { !knownISRCs.contains($0.ref.isrc ?? "") })
        let catalogIDs = Set(data.catalogSongs.map(\.id))
        #expect(songs.allSatisfy { !catalogIDs.contains($0.id) })
        let libraryKeys = Set(data.librarySongs.map { $0.artistName + "|" + $0.title })
        #expect(songs.allSatisfy { !libraryKeys.contains($0.artistName + "|" + $0.title) })

        // 10 位资料库艺人 + 10 位曲库新艺人，各 3 首；都是曲库艺人（相似艺人能推到他们）
        let byArtist = Dictionary(grouping: songs, by: \.artistName)
        let libraryArtists = Set(data.libraryArtists.map(\.name))
        let catalogArtists = Set(data.catalogArtists.map(\.name))
        #expect(byArtist.count == 20)
        #expect(byArtist.values.allSatisfy { $0.count == 3 })
        #expect(byArtist.keys.count(where: { libraryArtists.contains($0) }) == 10)
        #expect(byArtist.keys.allSatisfy { catalogArtists.contains($0) })

        // 确定；原有数据不变；能按引用解析回来
        #expect(MockMusicData(seed: MockMusicRepository.defaultSeed).discoverySongs == songs)
        #expect(data.catalogSongs.count == 400)
        let sample = Array(songs.prefix(3))
        let resolved = try await repository.resolveTracks(sample.map(\.ref))
        #expect(resolved == sample.map { Optional($0) })
    }

    @Test func topSongsMatchArtistNameIgnoringCaseAndSpaces() async throws {
        let cobalt = try await repository.catalogTopSongs(forArtistNamed: "  cobalt   HOURS ", limit: 10)
        #expect(cobalt.count == 3)
        #expect(cobalt == data.discoverySongs.filter { $0.artistName == "Cobalt Hours" })
        #expect(cobalt.allSatisfy { $0.source == .catalog && $0.ref.libraryId == nil })
        #expect(try await repository.catalogTopSongs(forArtistNamed: "林间信号", limit: 10).count == 3)
        // 曲库新艺人（资料库里没有）
        let newcomer = try await repository.catalogTopSongs(forArtistNamed: "POLAR drift", limit: 10)
        #expect(newcomer.count == 3)
        #expect(newcomer.allSatisfy { $0.artistName == "Polar Drift" })
        // limit 生效
        #expect(try await repository.catalogTopSongs(forArtistNamed: "Cobalt Hours", limit: 2) == Array(cobalt.prefix(2)))
        // 没有完全同名时取第一个搜索结果
        #expect(try await repository.catalogTopSongs(forArtistNamed: "cobalt", limit: 10) == cobalt)
        // 艺人在曲库但没有新歌、搜不到艺人：空数组
        #expect(try await repository.catalogTopSongs(forArtistNamed: "The Paper Lanterns", limit: 10).isEmpty)
        #expect(try await repository.catalogTopSongs(forArtistNamed: "完全不存在的艺人", limit: 10).isEmpty)
        // 空名字不发请求
        let before = repository.requestCount
        #expect(try await repository.catalogTopSongs(forArtistNamed: "  \n", limit: 10).isEmpty)
        #expect(repository.requestCount == before)
    }

    @Test func chartSongsAreThirtyMixedSongs() async throws {
        let chart = try await repository.catalogChartSongs(limit: 100)
        #expect(chart.count == MockMusicData.chartSongCount)
        #expect(Set(chart.map(\.id)).count == chart.count)
        #expect(chart.allSatisfy { $0.source == .catalog && $0.ref.libraryId == nil })
        let libraryArtists = Set(data.libraryArtists.map(\.name))
        #expect(chart.contains { libraryArtists.contains($0.artistName) })
        #expect(chart.contains { !libraryArtists.contains($0.artistName) })
        // limit 生效（小于 1 按 1 算）；确定
        #expect(try await repository.catalogChartSongs(limit: 5) == Array(chart.prefix(5)))
        #expect(try await repository.catalogChartSongs(limit: 0) == Array(chart.prefix(1)))
        #expect(try await MockMusicRepository(latency: .zero).catalogChartSongs(limit: 100) == chart)
    }

    @Test func searchMatchesTitleOrArtist() async throws {
        let byArtist = try await repository.catalogSongs(matching: "polar DRIFT", limit: 50)
        #expect(byArtist.count == 3)
        #expect(byArtist.allSatisfy { $0.artistName == "Polar Drift" })
        let song = try #require(data.discoverySongs.first)
        let head = String(song.title.prefix(2))
        let byTitle = try await repository.catalogSongs(matching: " \(head) ", limit: 50)
        #expect(byTitle.first == song)
        #expect(byTitle.allSatisfy { $0.title.contains(head) || $0.artistName.contains(head) })
        #expect(byTitle.allSatisfy { $0.source == .catalog && $0.ref.libraryId == nil })
        #expect(try await repository.catalogSongs(matching: "polar drift", limit: 1) == Array(byArtist.prefix(1)))
        #expect(try await repository.catalogSongs(matching: "没有这样的歌", limit: 10).isEmpty)
        let before = repository.requestCount
        #expect(try await repository.catalogSongs(matching: "   ", limit: 10).isEmpty)
        #expect(repository.requestCount == before)
    }

    @Test func songsInRecommendedItemsFollowAlbumAndPlaylistTracks() async throws {
        let items = try await repository.personalRecommendations().flatMap(\.items)
        let album = try #require(items.compactMap { if case .album(let album) = $0 { album } else { nil } }.first)
        let playlist = try #require(items.compactMap { if case .playlist(let playlist) = $0 { playlist } else { nil } }.first)
        let station = try #require(items.first { if case .station = $0 { true } else { false } })

        let albumSongs = try await repository.songs(in: .album(album), limit: 100)
        #expect(!albumSongs.isEmpty)
        #expect(try await repository.albumTracks(album) == albumSongs)
        let playlistSongs = try await repository.songs(in: .playlist(playlist), limit: 100)
        let playlistTracks = try await repository.playlistTracks(playlist)
        #expect(Array(playlistTracks.uniquedByID().prefix(100)) == playlistSongs)
        #expect((albumSongs + playlistSongs).allSatisfy { $0.source == .catalog && $0.ref.libraryId == nil })
        // limit 生效；确定
        #expect(try await repository.songs(in: .playlist(playlist), limit: 3) == Array(playlistSongs.prefix(3)))
        #expect(try await repository.songs(in: .album(album), limit: 100) == albumSongs)
        // 电台没有固定曲目，不发请求
        let before = repository.requestCount
        #expect(try await repository.songs(in: station, limit: 10).isEmpty)
        #expect(repository.requestCount == before)
        // 不存在的专辑
        let missing = AlbumItem(id: "mock-missing", title: "X", artistName: "Y", source: .catalog, trackCount: 1)
        await #expect(throws: MusicDataError.notFound) { try await repository.songs(in: .album(missing), limit: 10) }
    }

    @Test func catalogModeEmptyAndFailing() async throws {
        let album = try #require(data.catalogAlbums.first)

        repository.catalogMode = .empty
        #expect(try await repository.catalogTopSongs(forArtistNamed: "Cobalt Hours", limit: 10).isEmpty)
        #expect(try await repository.catalogChartSongs(limit: 10).isEmpty)
        #expect(try await repository.catalogSongs(matching: "polar", limit: 10).isEmpty)
        #expect(try await repository.songs(in: .album(album), limit: 10).isEmpty)

        // 一直失败，直到改回 normal；只作用于曲库取歌
        repository.catalogMode = .failing(.network)
        await #expect(throws: MusicDataError.network) { try await repository.catalogTopSongs(forArtistNamed: "Cobalt Hours", limit: 10) }
        await #expect(throws: MusicDataError.network) { try await repository.catalogChartSongs(limit: 10) }
        await #expect(throws: MusicDataError.network) { try await repository.catalogChartSongs(limit: 10) }
        await #expect(throws: MusicDataError.network) { try await repository.catalogSongs(matching: "polar", limit: 10) }
        await #expect(throws: MusicDataError.network) { try await repository.songs(in: .album(album), limit: 10) }
        #expect(try await repository.recentlyPlayed(limit: 5).isEmpty == false)
        #expect(try await repository.personalRecommendations().isEmpty == false)

        // 一次性错误注入同样作用于曲库取歌
        repository.catalogMode = .normal
        repository.failNextRequest(with: .unavailable)
        await #expect(throws: MusicDataError.unavailable) { try await repository.catalogChartSongs(limit: 10) }
        #expect(try await repository.catalogChartSongs(limit: 10).count == 10)
    }

    @Test func discoverySongsConvertToCompleteRuleTracks() {
        for song in data.discoverySongs {
            let track = song.ruleTrack
            #expect(track.ref == song.ref && track.ref.libraryId == nil && track.ref.catalogId == song.id && track.ref.isrc != nil)
            #expect(track.title == song.title && track.artistName == song.artistName && track.albumTitle == song.albumTitle)
            #expect(track.genreNames == song.genreNames && !track.genreNames.isEmpty)
            #expect(track.duration == song.duration && track.duration != nil && track.playCount == nil)
        }
    }
}
#endif
