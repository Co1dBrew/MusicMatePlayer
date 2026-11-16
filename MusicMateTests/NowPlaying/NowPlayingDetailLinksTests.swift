#if DEBUG_PANEL
import Foundation
import MusicMateCore
import Testing
@testable import MusicMate

@MainActor
private func makeRouter() -> AppRouter {
    let directory = URL.temporaryDirectory.appending(path: "NowPlayingDetailLinksTests/\(UUID().uuidString)", directoryHint: .isDirectory)
    return AppRouter(store: JSONFileStore(directory: directory), log: AppLog())
}

/// 不在假数据里的曲目（走“按名字兜底”）。
private func looseTrack(credit: String, albumTitle: String? = nil, id: String = "c.not-in-mock-data") -> TrackItem {
    TrackItem(id: id, ref: TrackRef(catalogId: id)!, title: "不在数据里的歌", artistName: credit, albumTitle: albumTitle, source: .catalog)
}

/// 引擎认不出来源的占位条目（同 `PlayerCoordinator` 的构造）。
private func placeholderTrack(credit: String) -> TrackItem {
    let id = PlayerCoordinator.unknownTrackPrefix + "42"
    return TrackItem(id: id, ref: TrackRef(libraryId: id)!, title: "电台里的歌", artistName: credit, source: .catalog)
}

// MARK: - 仓库：曲目 → 专辑 / 艺人

@MainActor
struct TrackDetailLookupTests {
    private let repository = MockMusicRepository(latency: .zero)
    private var data: MockMusicData { repository.data }

    /// 与实现相同的优先级：曲库同名艺人优先，再资料库同名艺人。
    private func expectedArtist(named name: String) -> ArtistItem? {
        data.catalogArtists.first { $0.name == name } ?? data.libraryArtists.first { $0.name == name }
    }

    @Test func librarySongOpensItsLibraryAlbum() async throws {
        let song = try #require(data.librarySongs.first)
        let expected = try #require(data.libraryAlbums.first { data.albumTrackIDs[$0.id]?.contains(song.id) == true })
        let album = try await repository.album(containing: song)
        #expect(album == expected)
        #expect(album?.source == .library)
    }

    @Test func catalogSongOpensItsCatalogAlbum() async throws {
        let song = try #require(data.catalogSongs.first { song in
            data.catalogAlbums.contains { data.albumTrackIDs[$0.id]?.contains(song.id) == true }
        })
        let album = try await repository.album(containing: song)
        #expect(album?.source == .catalog)
        #expect(album.map { data.albumTrackIDs[$0.id]?.contains(song.id) == true } == true)
    }

    @Test func unknownSongFallsBackToAlbumTitleAndArtist() async throws {
        let target = try #require(data.catalogAlbums.last)
        let expected = try #require(data.catalogAlbums.first { $0.title == target.title && $0.artistName == target.artistName })
        let album = try await repository.album(containing: looseTrack(credit: target.artistName, albumTitle: target.title))
        #expect(album == expected)
    }

    @Test func albumNotFoundIsNil() async throws {
        let missingTitle = try await repository.album(containing: looseTrack(credit: "林间信号", albumTitle: "不存在的专辑"))
        #expect(missingTitle == nil)
        let noTitle = try await repository.album(containing: looseTrack(credit: "林间信号"))
        #expect(noTitle == nil)
        // 专辑名对上、艺人对不上：不打开别人的同名专辑。
        let target = try #require(data.catalogAlbums.first)
        let otherArtist = try await repository.album(containing: looseTrack(credit: "完全无关的艺人", albumTitle: target.title))
        #expect(otherArtist == nil)
    }

    @Test func placeholderReturnsNothingWithoutRequest() async throws {
        let before = repository.requestCount
        let track = placeholderTrack(credit: try #require(data.libraryArtists.first).name)
        #expect(try await repository.album(containing: track) == nil)
        #expect(try await repository.artists(of: track).isEmpty)
        #expect(repository.requestCount == before)
    }

    @Test func librarySongArtistPrefersCatalogArtist() async throws {
        let song = try #require(data.librarySongs.first)
        let expected = try #require(expectedArtist(named: song.artistName))
        #expect(try await repository.artists(of: song) == [expected])
    }

    @Test func multipleCreditedArtistsReturnEach() async throws {
        let first = data.libraryArtists[0].name, second = data.libraryArtists[2].name
        let expected = try [#require(expectedArtist(named: first)), #require(expectedArtist(named: second))]
        #expect(try await repository.artists(of: looseTrack(credit: "\(first) & \(second)")) == expected)
        #expect(try await repository.artists(of: looseTrack(credit: "\(first) feat. \(second)")) == expected)
        // 拆开后只认得一位：只返回这一位。
        #expect(try await repository.artists(of: looseTrack(credit: "\(first)、不存在的艺人")) == [expected[0]])
    }

    @Test func wholeCreditMatchesBeforeSplitting() async throws {
        let band = try #require(data.libraryArtists.first { $0.name.contains("&") })
        let expected = try #require(expectedArtist(named: band.name))
        #expect(try await repository.artists(of: looseTrack(credit: band.name)) == [expected])
    }

    @Test func unknownArtistIsEmpty() async throws {
        #expect(try await repository.artists(of: looseTrack(credit: "不存在的艺人")).isEmpty)
    }

    @Test func artistCreditsSplitCommonSeparators() {
        #expect(CatalogSongFetch.artistCredits("A & B") == ["A", "B"])
        #expect(CatalogSongFetch.artistCredits("A FT. B, C") == ["A", "B", "C"])
        #expect(CatalogSongFetch.artistCredits("周杰伦、费玉清 / 周杰伦") == ["周杰伦", "费玉清"])
        #expect(CatalogSongFetch.artistCredits("Solo Artist") == ["Solo Artist"])
        #expect(CatalogSongFetch.artistCredits("   ").isEmpty)
    }

    @Test func bestAlbumNeedsSameTitle() {
        let candidates = [("精选集", "别人"), ("2004 无与伦比演唱会 Live", "周杰伦"), ("２００４ 无与伦比演唱会 live", "周杰伦")]
        let pick = { (title: String, artist: String) in
            CatalogSongFetch.bestAlbum(in: candidates, titled: title, artistNamed: artist, titleOf: { $0.0 }, artistOf: { $0.1 })?.0
        }
        #expect(pick("2004 无与伦比演唱会 Live", "周杰伦") == "2004 无与伦比演唱会 Live")
        #expect(pick("2004 无与伦比演唱会 Live", "周杰伦 feat. 某人") == "2004 无与伦比演唱会 Live")
        #expect(pick("精选集", "周杰伦") == nil)
        #expect(pick("叶惠美", "周杰伦") == nil)
    }
}

// MARK: - 路由与点按

@MainActor
struct NowPlayingDetailLinksTests {
    private let repository = MockMusicRepository(latency: .zero)

    @Test func fullScreenTapClosesPlayerAndPushesInCurrentTab() throws {
        let router = makeRouter()
        let album = try #require(repository.data.libraryAlbums.first)
        router.selectedTab = .search
        router.presentNowPlaying()
        router.openDetail(.album(album))
        #expect(!router.isNowPlayingPresented)
        #expect(router.selectedTab == .search)
        #expect(router.takePendingDetail(for: .home) == nil)
        #expect(router.takePendingDetail(for: .search) == .album(album))
        #expect(router.takePendingDetail(for: .search) == nil)
    }

    @Test(arguments: [AppTab.settings])
    func tabsWithoutMusicDetailsSwitchToLibrary(tab: AppTab) throws {
        let router = makeRouter()
        let artist = try #require(repository.data.catalogArtists.first)
        router.selectedTab = tab
        router.presentNowPlaying()
        router.openDetail(.artist(artist))
        #expect(!router.isNowPlayingPresented)
        #expect(router.selectedTab == .library)
        #expect(router.takePendingDetail(for: tab) == nil)
        #expect(router.takePendingDetail(for: .library) == .artist(artist))
    }

    @Test func dockedPanelTapPushesDirectly() throws {
        let router = makeRouter()
        let album = try #require(repository.data.catalogAlbums.first)
        router.selectedTab = .home
        router.openDetail(.album(album))
        let first = try #require(router.pendingDetail)
        #expect(first.tab == .home)
        #expect(!router.isNowPlayingPresented)
        // 同一页再点一次也是新请求（标签根视图会再次收到变化）。
        router.openDetail(.album(album))
        #expect(router.pendingDetail?.id != first.id)
        #expect(router.takePendingDetail(for: .home) == .album(album))
    }

    @Test func tappingTitleOpensAlbum() async throws {
        let router = makeRouter()
        let links = NowPlayingDetailLinks()
        let song = try #require(repository.data.librarySongs.first)
        let expected = try #require(try await repository.album(containing: song))
        router.selectedTab = .library
        router.presentNowPlaying()
        await links.resolveAlbum(of: song, repository: repository, router: router)
        #expect(links.resolving == nil)
        #expect(!router.isNowPlayingPresented)
        #expect(router.notice == nil)
        #expect(router.takePendingDetail(for: .library) == .album(expected))
    }

    @Test func tappingArtistWithOneArtistOpensIt() async throws {
        let router = makeRouter()
        let links = NowPlayingDetailLinks()
        let song = try #require(repository.data.librarySongs.first)
        let expected = try #require(try await repository.artists(of: song).first)
        router.presentNowPlaying()
        await links.resolveArtist(of: song, repository: repository, router: router)
        #expect(links.artistChoices == nil)
        #expect(!router.isNowPlayingPresented)
        #expect(router.takePendingDetail(for: .home) == .artist(expected))
    }

    @Test func multipleArtistsAskToChooseFirst() async throws {
        let router = makeRouter()
        let links = NowPlayingDetailLinks()
        let names = (repository.data.libraryArtists[0].name, repository.data.libraryArtists[2].name)
        router.presentNowPlaying()
        await links.resolveArtist(of: looseTrack(credit: "\(names.0) & \(names.1)"), repository: repository, router: router)
        let choices = try #require(links.artistChoices)
        #expect(choices.map(\.name) == [names.0, names.1])
        #expect(router.pendingDetail == nil)
        #expect(router.isNowPlayingPresented)

        links.choose(choices[1], router: router)
        #expect(links.artistChoices == nil)
        #expect(!router.isNowPlayingPresented)
        #expect(router.takePendingDetail(for: .home) == .artist(choices[1]))
    }

    @Test func notFoundShowsNoticeWithoutNavigating() async throws {
        let router = makeRouter()
        let links = NowPlayingDetailLinks()
        router.presentNowPlaying()
        await links.resolveAlbum(of: looseTrack(credit: "林间信号", albumTitle: "不存在的专辑"), repository: repository, router: router)
        #expect(router.notice?.message == NowPlayingDetailLinks.albumNotFoundMessage)
        #expect(router.pendingDetail == nil)
        #expect(router.isNowPlayingPresented)

        await links.resolveArtist(of: looseTrack(credit: "不存在的艺人"), repository: repository, router: router)
        #expect(router.notice?.message == NowPlayingDetailLinks.artistNotFoundMessage)
        #expect(router.pendingDetail == nil)
    }

    @Test func failureShowsNoticeAndCancellationStaysQuiet() async throws {
        let router = makeRouter()
        let links = NowPlayingDetailLinks()
        let song = try #require(repository.data.librarySongs.first)
        repository.failNextRequest(with: .network)
        await links.resolveArtist(of: song, repository: repository, router: router)
        #expect(router.notice?.message == NowPlayingDetailLinks.artistNotFoundMessage)
        #expect(router.pendingDetail == nil)

        router.dismissNotice()
        repository.failNextRequest(with: .cancelled)
        await links.resolveAlbum(of: song, repository: repository, router: router)
        #expect(router.notice == nil)
        #expect(router.pendingDetail == nil)
        #expect(links.resolving == nil)
    }

    @Test func placeholderIsNotLinkable() async throws {
        let router = makeRouter()
        let links = NowPlayingDetailLinks()
        let track = placeholderTrack(credit: "林间信号")
        let before = repository.requestCount
        #expect(!NowPlayingDetailLinks.isLinkable(track))
        await links.resolveAlbum(of: track, repository: repository, router: router)
        await links.resolveArtist(of: track, repository: repository, router: router)
        #expect(repository.requestCount == before)
        #expect(router.notice == nil)
        #expect(router.pendingDetail == nil)
        #expect(NowPlayingDetailLinks.isLinkable(try #require(repository.data.catalogSongs.first)))
    }
}
#endif
