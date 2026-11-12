#if DEBUG_PANEL
import Foundation
import MusicMateCore
import Testing
@testable import MusicMate

@MainActor
struct MockMusicRepositoryTests {
    /// 测试不需要模拟延迟。
    private let repository = MockMusicRepository(latency: .zero)

    // MARK: 数据生成

    @Test func splitMix64MatchesReferenceAndIsDeterministic() {
        var reference = SplitMix64(seed: 0)
        #expect(reference.next() == 0xE220_A839_7B1D_CDAF)
        #expect(reference.next() == 0x6E78_9E6A_A1B9_65F4)
        #expect(reference.next() == 0x06C4_5D18_8009_454F)

        var first = SplitMix64(seed: 42)
        var second = SplitMix64(seed: 42)
        #expect((0 ..< 64).map { _ in first.next() } == (0 ..< 64).map { _ in second.next() })

        var rng = SplitMix64(seed: 7)
        #expect((0 ..< 500).allSatisfy { _ in (3 ... 9).contains(rng.int(in: 3 ... 9)) })
        #expect((0 ..< 500).allSatisfy { _ in (0 ..< 1).contains(rng.unit()) })
        let shuffled = rng.shuffled(Array(0 ..< 50))
        #expect(shuffled.sorted() == Array(0 ..< 50))
        #expect(shuffled != Array(0 ..< 50))
    }

    @Test func sameSeedProducesSameData() {
        let first = MockMusicData(seed: 99)
        let second = MockMusicData(seed: 99)
        #expect(first.librarySongs == second.librarySongs)
        #expect(first.libraryAlbums == second.libraryAlbums)
        #expect(first.libraryArtists == second.libraryArtists)
        #expect(first.libraryPlaylists == second.libraryPlaylists)
        #expect(first.catalogSongs == second.catalogSongs)
        #expect(first.catalogPlaylists == second.catalogPlaylists)
        #expect(first.playlistTrackIDs == second.playlistTrackIDs)

        let other = MockMusicData(seed: 100)
        #expect(first.librarySongs != other.librarySongs)
        #expect(MockMusicRepository().data.librarySongs == MockMusicData(seed: MockMusicRepository.defaultSeed).librarySongs)
        #expect(MockMusicRepository().latency == .milliseconds(250))
    }

    @Test func dataShapeMatchesSpec() {
        let data = repository.data
        #expect(data.librarySongs.count == 300)
        #expect(data.libraryAlbums.count == 40)
        #expect(data.libraryArtists.count == 25)
        #expect(data.libraryPlaylists.count == 8)
        #expect(data.catalogSongs.count == 400)
        #expect(data.libraryAlbums.reduce(0) { $0 + $1.trackCount } == 300)
        #expect(Set(data.librarySongs.map(\.id)).count == 300)
        #expect(Set(data.catalogSongs.map(\.id)).count == 400)

        let songs = data.librarySongs
        func ratio(_ count: Int) -> Double { Double(count) / Double(songs.count) }
        #expect((0.08 ... 0.22).contains(ratio(songs.count { $0.playCount == nil })))
        #expect((0.17 ... 0.33).contains(ratio(songs.count { $0.lastPlayedDate == nil })))
        #expect((0.12 ... 0.28).contains(ratio(songs.count { $0.ref.isrc == nil })))
        #expect(songs.contains { $0.playCount == 0 })
        #expect(songs.allSatisfy { $0.source == .library && $0.ref.libraryId == $0.id && $0.libraryAddedDate != nil })
        #expect(data.catalogSongs.allSatisfy {
            $0.source == .catalog && $0.ref.catalogId == $0.id && $0.ref.isrc != nil
                && $0.playCount == nil && $0.lastPlayedDate == nil && $0.libraryAddedDate == nil
        })

        let artworks = songs.map(\.artwork) + data.catalogSongs.map(\.artwork)
            + data.libraryAlbums.map(\.artwork) + data.libraryArtists.map(\.artwork)
            + data.libraryPlaylists.map(\.artwork) + data.catalogPlaylists.map(\.artwork)
        #expect(artworks.allSatisfy { if case .placeholder = $0 { true } else { false } })
    }

    // MARK: 分页与排序

    @Test func librarySongsPaginateToTheEnd() async throws {
        var query = LibraryQuery(limit: 70)
        var sizes: [Int] = []
        var ids: [String] = []
        for _ in 0 ..< 10 {
            let page = try await repository.librarySongs(query)
            sizes.append(page.items.count)
            ids += page.items.map(\.id)
            guard let next = page.nextOffset else { break }
            query = query.page(at: next)
        }
        #expect(sizes == [70, 70, 70, 70, 20])
        #expect(Set(ids).count == 300)

        let exact = try await repository.librarySongs(LibraryQuery(offset: 280, limit: 20))
        #expect(exact.items.count == 20)
        #expect(exact.nextOffset == nil)
        let beyond = try await repository.librarySongs(LibraryQuery(offset: 300, limit: 70))
        #expect(beyond.items.isEmpty)
        #expect(beyond.nextOffset == nil)
    }

    @Test(arguments: [true, false])
    func songSortsKeepNilLast(ascending: Bool) async throws {
        let byPlayCount = try await allSongs(sort: .playCount, ascending: ascending)
        #expect(byPlayCount.count == 300)
        expectNilLast(byPlayCount.map(\.playCount), ascending: ascending)

        let byLastPlayed = try await allSongs(sort: .lastPlayed, ascending: ascending)
        expectNilLast(byLastPlayed.map(\.lastPlayedDate), ascending: ascending)

        let byDateAdded = try await allSongs(sort: .dateAdded, ascending: ascending)
        expectNilLast(byDateAdded.map(\.libraryAddedDate), ascending: ascending, expectsNil: false)

        let byTitle = try await allSongs(sort: .title, ascending: ascending).map(\.title)
        let titleOrder = zip(byTitle, byTitle.dropFirst()).map { $0.compare($1, options: [.caseInsensitive, .diacriticInsensitive, .numeric]) }
        #expect(titleOrder.allSatisfy { $0 == .orderedSame || $0 == (ascending ? .orderedAscending : .orderedDescending) })
    }

    @Test(arguments: [true, false])
    func albumAndPlaylistLastPlayedKeepNilLast(ascending: Bool) async throws {
        let albums = try await repository.libraryAlbums(LibraryQuery(sort: .lastPlayed, ascending: ascending, limit: 1000)).items
        #expect(albums.count == 40)
        expectNilLast(albums.map(\.lastPlayedDate), ascending: ascending)

        let playlists = try await repository.libraryPlaylists(LibraryQuery(sort: .lastPlayed, ascending: ascending, limit: 1000)).items
        #expect(playlists.count == 8)
        expectNilLast(playlists.map(\.lastPlayedDate), ascending: ascending)
    }

    @Test func unsupportedSortFallsBackToTitle() async throws {
        let albumsByPlayCount = try await repository.libraryAlbums(LibraryQuery(sort: .playCount, limit: 1000)).items
        let albumsByTitle = try await repository.libraryAlbums(LibraryQuery(sort: .title, limit: 1000)).items
        #expect(albumsByPlayCount == albumsByTitle)

        let artistsByLastPlayed = try await repository.libraryArtists(LibraryQuery(sort: .lastPlayed, limit: 1000)).items
        let artistsByTitle = try await repository.libraryArtists(LibraryQuery(sort: .title, limit: 1000)).items
        #expect(artistsByLastPlayed == artistsByTitle)
        #expect(artistsByTitle.count == 25)
    }

    // MARK: 筛选与搜索

    @Test func textAndGenreFilters() async throws {
        let data = repository.data

        // 不区分大小写与变音符号，首尾空白忽略。
        let artists = try await repository.libraryArtists(LibraryQuery(filterText: "  AMELIE ")).items
        #expect(artists.map(\.name) == ["Amélie Novak"])
        let songs = try await repository.librarySongs(LibraryQuery(filterText: "amelie", limit: 1000)).items
        #expect(!songs.isEmpty)
        #expect(songs.count == data.librarySongs.count { $0.artistName == "Amélie Novak" })

        let blank = try await repository.librarySongs(LibraryQuery(filterText: "   ", limit: 1000)).items
        #expect(blank.count == 300)

        let genre = try #require(data.libraryArtists.first?.genreNames.first)
        let byGenre = try await repository.librarySongs(LibraryQuery(genre: genre, limit: 1000)).items
        #expect(!byGenre.isEmpty)
        #expect(Set(byGenre.map(\.id)) == Set(data.librarySongs.filter { $0.genreNames.contains(genre) }.map(\.id)))
        let albumsByGenre = try await repository.libraryAlbums(LibraryQuery(genre: genre, limit: 1000)).items
        #expect(!albumsByGenre.isEmpty && albumsByGenre.allSatisfy { $0.genreNames.contains(genre) })

        let unknownGenre = try await repository.librarySongs(LibraryQuery(genre: "不存在的流派")).items
        #expect(unknownGenre.isEmpty)
        // 歌单忽略流派筛选。
        let playlists = try await repository.libraryPlaylists(LibraryQuery(genre: "不存在的流派")).items
        #expect(playlists.count == 8)
    }

    @Test func catalogSearchPagesSongsOnly() async throws {
        let blank = try await repository.searchCatalog(term: "  ", offset: 0, limit: 25)
        #expect(blank.isEmpty)
        #expect(repository.requestCount == 0)

        let first = try await repository.searchCatalog(term: "a", offset: 0, limit: 500)
        #expect(first.songs.count == MusicKitRepository.catalogSearchMaxLimit)
        #expect(!first.albums.isEmpty && !first.artists.isEmpty && !first.playlists.isEmpty)
        let next = try #require(first.songsNextOffset)
        let second = try await repository.searchCatalog(term: "a", offset: next, limit: 25)
        #expect(!second.songs.isEmpty)
        #expect(second.albums.isEmpty && second.artists.isEmpty && second.playlists.isEmpty)
        #expect(Set(second.songs.map(\.id)).isDisjoint(with: first.songs.map(\.id)))

        let upper = try await repository.searchCatalog(term: "NEON HARBOR", offset: 0, limit: 25)
        #expect(upper.artists.map(\.name) == ["Neon Harbor"])
        #expect(!upper.songs.isEmpty && upper.songs.allSatisfy { $0.artistName == "Neon Harbor" && $0.source == .catalog })
    }

    @Test func librarySearchHasNoPaging() async throws {
        let results = try await repository.searchLibrary(term: "neon harbor", limit: 3)
        #expect(results.songsNextOffset == nil)
        #expect(results.songs.count == 3)
        #expect(results.songs.allSatisfy { $0.source == .library && $0.artistName == "Neon Harbor" })
        #expect(results.artists.map(\.name) == ["Neon Harbor"])
        #expect(try await repository.searchLibrary(term: "\n", limit: 3).isEmpty)
    }

    // MARK: 取消与错误

    @Test func cancellationThrowsCancelledPromptly() async throws {
        let slow = MockMusicRepository(latency: .seconds(10))
        let task = Task { try await slow.librarySongs(LibraryQuery()) }
        try await Task.sleep(for: .milliseconds(50))
        let clock = ContinuousClock()
        let start = clock.now
        task.cancel()
        let result = await task.result
        #expect(clock.now - start < .seconds(2))
        #expect(throws: MusicDataError.cancelled) { try result.get() }
    }

    @Test func injectedFailureAffectsOnlyNextRequest() async throws {
        repository.failNextRequest(with: .unavailable)
        await #expect(throws: MusicDataError.unavailable) {
            try await repository.libraryAlbums(LibraryQuery())
        }
        let albums = try await repository.libraryAlbums(LibraryQuery())
        #expect(albums.items.count == 40)

        repository.failNextRequest()
        await #expect(throws: MusicDataError.network) {
            try await repository.recentlyPlayed(limit: 5)
        }
        #expect(repository.requestCount == 3)
    }

    // MARK: 详情与解析

    @Test func resolveTracksKeepsOrderAndNils() async throws {
        let data = repository.data
        let librarySong = data.librarySongs[3]
        let catalogOnly = try #require(data.catalogSongs.last)
        let withISRC = try #require(data.librarySongs.first { $0.ref.isrc != nil })
        let byCatalogID = try #require(TrackRef(catalogId: catalogOnly.id))
        let byISRC = try #require(TrackRef(isrc: withISRC.ref.isrc))
        let missing = try #require(TrackRef(libraryId: "i.missing"))
        let fallback = try #require(TrackRef(libraryId: "i.missing", catalogId: catalogOnly.id))
        let wrongKind = try #require(TrackRef(libraryId: catalogOnly.id))

        let resolved = try await repository.resolveTracks([librarySong.ref, byCatalogID, byISRC, missing, fallback, wrongKind])
        #expect(resolved.count == 6)
        #expect(resolved[0]?.id == librarySong.id)
        #expect(resolved[1]?.id == catalogOnly.id)
        #expect(resolved[2]?.source == .catalog)
        #expect(resolved[2]?.ref.isrc == withISRC.ref.isrc)
        #expect(resolved[2]?.title == withISRC.title)
        #expect(resolved[3] == nil)
        #expect(resolved[4]?.id == catalogOnly.id)
        #expect(resolved[5] == nil)

        let count = repository.requestCount
        #expect(try await repository.resolveTracks([]).isEmpty)
        #expect(repository.requestCount == count)
    }

    @Test func albumPlaylistAndArtistDetails() async throws {
        let data = repository.data
        let album = data.libraryAlbums[5]
        let tracks = try await repository.albumTracks(album)
        #expect(tracks.count == album.trackCount)
        #expect(tracks.allSatisfy { $0.albumTitle == album.title && $0.source == .library })

        let playlist = data.libraryPlaylists[0]
        let playlistTracks = try await repository.playlistTracks(playlist)
        #expect(playlistTracks.map(\.id) == data.playlistTrackIDs[playlist.id])
        #expect((12 ... 40).contains(playlistTracks.count))
        let catalogPlaylist = try #require(data.catalogPlaylists.first)
        let catalogTracks = try await repository.playlistTracks(catalogPlaylist)
        #expect(!catalogTracks.isEmpty && catalogTracks.allSatisfy { $0.source == .catalog })

        // 第 1 位艺人有两张专辑（第 1、26 张）。
        let artist = data.libraryArtists[0]
        let detail = try await repository.artistDetail(artist)
        #expect(detail.albums.count == 2)
        #expect(detail.albums.allSatisfy { $0.artistName == artist.name })
        let releaseDates = detail.albums.compactMap(\.releaseDate)
        #expect(releaseDates == releaseDates.sorted(by: >))
        #expect(detail.topSongs.count == MockMusicRepository.artistTopSongCount)
        #expect(detail.topSongs.allSatisfy { $0.artistName == artist.name })
        expectNilLast(detail.topSongs.map(\.playCount), ascending: false, expectsNil: nil)

        let catalogArtist = try #require(data.catalogArtists.last)
        let catalogDetail = try await repository.artistDetail(catalogArtist)
        #expect(catalogDetail.albums.count == 1)
        #expect(catalogDetail.albums.first?.source == .catalog)

        let missingAlbum = AlbumItem(id: "l.missing", title: "x", artistName: "y", source: .library, trackCount: 0)
        await #expect(throws: MusicDataError.notFound) { try await repository.albumTracks(missingAlbum) }
        let missingPlaylist = PlaylistItem(id: "p.missing", name: "x", source: .library)
        await #expect(throws: MusicDataError.notFound) { try await repository.playlistTracks(missingPlaylist) }
        let missingArtist = ArtistItem(id: "r.missing", name: "x", source: .library)
        await #expect(throws: MusicDataError.notFound) { try await repository.artistDetail(missingArtist) }
    }

    @Test func recentlyPlayedIsNewestFirstAndCapped() async throws {
        let recent = try await repository.recentlyPlayed(limit: 100)
        #expect(recent.count == MusicKitRepository.recentlyPlayedMaxLimit)
        let dates = recent.compactMap(\.lastPlayedDate)
        #expect(dates.count == recent.count)
        #expect(dates == dates.sorted(by: >))
        #expect(dates.first == repository.data.librarySongs.compactMap(\.lastPlayedDate).max())
        #expect(try await repository.recentlyPlayed(limit: 5).count == 5)
    }

    // MARK: 辅助

    private func allSongs(sort: LibrarySort, ascending: Bool) async throws -> [TrackItem] {
        try await repository.librarySongs(LibraryQuery(sort: sort, ascending: ascending, limit: 1000)).items
    }

    /// 有值的部分按方向有序，nil 全部在最后。`expectsNil`：true 要求既有值也有 nil，false 要求没有 nil，nil 不检查。
    private func expectNilLast<Value: Comparable>(
        _ values: [Value?],
        ascending: Bool,
        expectsNil: Bool? = true,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        let firstNil = values.firstIndex { $0 == nil } ?? values.endIndex
        #expect(values[firstNil...].allSatisfy { $0 == nil }, "nil 之后出现了有值的条目", sourceLocation: sourceLocation)
        let present = values[..<firstNil].compactMap(\.self)
        #expect(present == (ascending ? present.sorted() : present.sorted(by: >)), sourceLocation: sourceLocation)
        switch expectsNil {
        case true?:
            #expect(firstNil > 0 && firstNil < values.count, "应同时有值与 nil", sourceLocation: sourceLocation)
        case false?:
            #expect(firstNil == values.count, "不应有 nil", sourceLocation: sourceLocation)
        case nil:
            break
        }
    }
}
#endif
