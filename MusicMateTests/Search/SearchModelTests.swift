import Foundation
import MusicMateCore
import Testing
@testable import MusicMate

/// 只实现搜索的假仓库：记录调用、可挂起请求（测取消）、一次性错误注入。
@MainActor
private final class FakeSearchRepository: MusicRepository {
    struct Call: Equatable {
        var scope: SearchScope
        var term: String
        var offset: Int
    }

    var calls: [Call] = []
    var cancelledTerms: [String] = []
    var catalogHandler: (String, Int) -> SearchResults = { _, _ in .empty }
    var libraryHandler: (String) -> SearchResults = { _ in .empty }
    var nextError: MusicDataError?
    var holdsRequests = false
    private var held: [CheckedContinuation<Void, Never>] = []

    func releaseHeldRequests() {
        let pending = held
        held.removeAll()
        pending.forEach { $0.resume() }
    }

    func searchCatalog(term: String, offset: Int, limit: Int) async throws -> SearchResults {
        calls.append(Call(scope: .catalog, term: term, offset: offset))
        try await gate(term)
        return catalogHandler(term, offset)
    }

    func searchLibrary(term: String, limit: Int) async throws -> SearchResults {
        calls.append(Call(scope: .library, term: term, offset: 0))
        try await gate(term)
        return libraryHandler(term)
    }

    private func gate(_ term: String) async throws {
        if holdsRequests {
            await withCheckedContinuation { held.append($0) }
        }
        if Task.isCancelled {
            cancelledTerms.append(term)
            throw MusicDataError.cancelled
        }
        if let error = nextError {
            nextError = nil
            throw error
        }
    }

    func librarySongs(_ query: LibraryQuery) async throws -> Page<TrackItem> { throw MusicDataError.unavailable }
    func libraryAlbums(_ query: LibraryQuery) async throws -> Page<AlbumItem> { throw MusicDataError.unavailable }
    func libraryArtists(_ query: LibraryQuery) async throws -> Page<ArtistItem> { throw MusicDataError.unavailable }
    func libraryPlaylists(_ query: LibraryQuery) async throws -> Page<PlaylistItem> { throw MusicDataError.unavailable }
    func albumTracks(_ album: AlbumItem) async throws -> [TrackItem] { throw MusicDataError.unavailable }
    func playlistTracks(_ playlist: PlaylistItem) async throws -> [TrackItem] { throw MusicDataError.unavailable }
    func artistDetail(_ artist: ArtistItem) async throws -> ArtistDetail { throw MusicDataError.unavailable }
    func recentlyPlayed(limit: Int) async throws -> [TrackItem] { throw MusicDataError.unavailable }
    func resolveTracks(_ refs: [TrackRef]) async throws -> [TrackItem?] { refs.map { _ in nil } }
    func personalRecommendations() async throws -> [RecommendationShelf] { throw MusicDataError.unavailable }
    func similarArtists(_ artist: ArtistItem) async throws -> [ArtistItem] { throw MusicDataError.unavailable }
    func artistStation(_ artist: ArtistItem) async throws -> StationItem? { throw MusicDataError.unavailable }
    func trackStation(_ track: TrackItem) async throws -> StationItem? { throw MusicDataError.unavailable }
}

@MainActor
struct SearchModelTests {
    nonisolated static func song(_ id: String, source: ItemSource = .catalog) -> TrackItem {
        TrackItem(id: id, ref: TrackRef(catalogId: id)!, title: id, artistName: "测试艺人", source: source)
    }

    nonisolated static func songs(_ prefix: String, _ range: Range<Int>) -> [TrackItem] {
        range.map { song("\(prefix)-\($0)") }
    }

    private func waitUntil(_ condition: () -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(3)
        while !condition(), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(2))
        }
    }

    // MARK: 防抖与取消

    @Test func rapidTypingOnlySearchesLastQuery() async {
        let repository = FakeSearchRepository()
        repository.catalogHandler = { term, _ in SearchResults(songs: [Self.song("\(term)-1")]) }
        let model = SearchModel(repository: repository, debounce: .milliseconds(50))

        model.query = "城"
        model.query = "城市"
        model.query = "城市漫"
        await model.waitUntilIdle()

        #expect(repository.calls == [.init(scope: .catalog, term: "城市漫", offset: 0)])
        #expect(model.phase == .results)
        #expect(model.results.songs.map(\.id) == ["城市漫-1"])
    }

    @Test func requestWaitsForDebounce() async throws {
        let repository = FakeSearchRepository()
        let model = SearchModel(repository: repository)

        model.query = "雨后"
        try await Task.sleep(for: .milliseconds(50))
        #expect(repository.calls.isEmpty)
        #expect(model.phase == .idle)

        await model.waitUntilIdle()
        #expect(repository.calls.count == 1)
    }

    @Test func newInputCancelsInFlightRequest() async {
        let repository = FakeSearchRepository()
        repository.holdsRequests = true
        repository.catalogHandler = { term, _ in SearchResults(songs: [Self.song("\(term)-1")]) }
        let model = SearchModel(repository: repository, debounce: .zero)

        model.query = "旧"
        await waitUntil { repository.calls.count == 1 }
        #expect(model.phase == .loading)
        model.query = "新"
        await waitUntil { repository.calls.count == 2 }
        repository.releaseHeldRequests()
        await model.waitUntilIdle()
        await waitUntil { repository.cancelledTerms.count == 1 }

        #expect(repository.cancelledTerms == ["旧"])
        #expect(model.phase == .results)
        #expect(model.activeTerm == "新")
        #expect(model.results.songs.map(\.id) == ["新-1"])
    }

    @Test func clearingQueryReturnsToIdle() async {
        let repository = FakeSearchRepository()
        repository.catalogHandler = { term, _ in SearchResults(songs: [Self.song(term)]) }
        let model = SearchModel(repository: repository, debounce: .zero)

        model.query = "微风"
        await model.waitUntilIdle()
        #expect(model.phase == .results)

        model.query = "   "
        await model.waitUntilIdle()
        #expect(model.phase == .idle)
        #expect(model.results.isEmpty)
        #expect(model.activeTerm == nil)
        #expect(repository.calls.count == 1)
    }

    // MARK: 结果

    @Test func loadMoreAppendsNextCatalogPage() async {
        let repository = FakeSearchRepository()
        let album = AlbumItem(id: "a1", title: "专辑", artistName: "测试艺人", source: .catalog, trackCount: 10)
        repository.catalogHandler = { _, offset in
            offset == 0
                ? SearchResults(songs: Self.songs("s", 0 ..< 25), albums: [album], songsNextOffset: 25)
                // 第二页与第一页重叠一首，拼接时去重。
                : SearchResults(songs: Self.songs("s", 24 ..< 30), songsNextOffset: nil)
        }
        let model = SearchModel(repository: repository, debounce: .zero)

        model.query = "s"
        await model.waitUntilIdle()
        #expect(model.canLoadMore)

        model.loadMore()
        #expect(model.isLoadingMore)
        await model.waitUntilIdle()

        #expect(repository.calls.map(\.offset) == [0, 25])
        #expect(model.results.songs.map(\.id) == Self.songs("s", 0 ..< 30).map(\.id))
        #expect(model.results.albums == [album])
        #expect(model.results.songsNextOffset == nil)
        #expect(!model.isLoadingMore)
        #expect(!model.canLoadMore)
    }

    @Test func emptyResultsShowEmptyStateWithoutFakeData() async {
        let repository = FakeSearchRepository()
        let model = SearchModel(repository: repository, debounce: .zero)

        model.query = "  不存在的歌  "
        await model.waitUntilIdle()

        #expect(model.phase == .empty)
        #expect(model.results.isEmpty)
        #expect(model.activeTerm == "不存在的歌")
        #expect(repository.calls == [.init(scope: .catalog, term: "不存在的歌", offset: 0)])
    }

    @Test func retryAfterFailureSucceeds() async {
        let repository = FakeSearchRepository()
        repository.catalogHandler = { term, _ in SearchResults(songs: [Self.song("\(term)-1")]) }
        repository.nextError = .network
        let model = SearchModel(repository: repository, debounce: .zero)

        model.query = "夏夜"
        await model.waitUntilIdle()
        #expect(model.phase == .failed(.network))
        #expect(model.results.isEmpty)

        model.retry()
        await model.waitUntilIdle()
        #expect(model.phase == .results)
        #expect(model.results.songs.map(\.id) == ["夏夜-1"])
        #expect(repository.calls.count == 2)
    }

    // MARK: 范围与缓存

    @Test func switchingScopeSearchesImmediatelyAndUsesCache() async {
        let repository = FakeSearchRepository()
        repository.catalogHandler = { term, _ in SearchResults(songs: [Self.song("c-\(term)")], songsNextOffset: 25) }
        // 资料库即使给了 offset 也不分页。
        repository.libraryHandler = { term in SearchResults(songs: [Self.song("l-\(term)", source: .library)], songsNextOffset: 100) }
        let model = SearchModel(repository: repository, debounce: .seconds(5))

        var start = ContinuousClock.now
        model.query = "晚安"
        model.submit()
        await model.waitUntilIdle()
        #expect(ContinuousClock.now - start < .seconds(2))
        #expect(model.results.songs.map(\.id) == ["c-晚安"])
        #expect(model.canLoadMore)

        start = ContinuousClock.now
        model.scope = .library
        await model.waitUntilIdle()
        #expect(ContinuousClock.now - start < .seconds(2))
        #expect(model.results.songs.map(\.id) == ["l-晚安"])
        #expect(!model.canLoadMore)

        model.scope = .catalog
        await model.waitUntilIdle()
        #expect(model.results.songs.map(\.id) == ["c-晚安"])
        #expect(repository.calls == [
            .init(scope: .catalog, term: "晚安", offset: 0),
            .init(scope: .library, term: "晚安", offset: 0),
        ])
    }

    @Test func repeatedQueryHitsCache() async {
        let repository = FakeSearchRepository()
        repository.catalogHandler = { term, _ in SearchResults(songs: [Self.song("\(term)-1")]) }
        let model = SearchModel(repository: repository, debounce: .zero)

        model.query = "星光"
        await model.waitUntilIdle()
        model.query = "银河"
        await model.waitUntilIdle()
        model.query = "星光"
        await model.waitUntilIdle()

        #expect(repository.calls.map(\.term) == ["星光", "银河"])
        #expect(model.phase == .results)
        #expect(model.results.songs.map(\.id) == ["星光-1"])
    }

    @Test func cacheEvictsLeastRecentlyUsedQuery() async {
        let repository = FakeSearchRepository()
        repository.catalogHandler = { term, _ in SearchResults(songs: [Self.song(term)]) }
        let model = SearchModel(repository: repository, debounce: .zero, cacheCapacity: 1)

        for term in ["灯塔", "山谷", "灯塔"] {
            model.query = term
            await model.waitUntilIdle()
        }

        #expect(repository.calls.map(\.term) == ["灯塔", "山谷", "灯塔"])
    }

    #if DEBUG_PANEL
    @Test func demoScreenParsesSearchTerm() {
        #expect(AppDemoScreen.parse("search:城市") == .search("城市"))
        #expect(AppDemoScreen.parse("main") == .main)
    }
    #endif
}
