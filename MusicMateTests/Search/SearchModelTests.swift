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
    func catalogTopSongs(forArtistNamed name: String, limit: Int) async throws -> [TrackItem] { throw MusicDataError.unavailable }
    func catalogChartSongs(limit: Int) async throws -> [TrackItem] { throw MusicDataError.unavailable }
    func catalogSongs(matching term: String, limit: Int) async throws -> [TrackItem] { throw MusicDataError.unavailable }
    func songs(in item: RecommendedItem, limit: Int) async throws -> [TrackItem] { throw MusicDataError.unavailable }
    func album(containing track: TrackItem) async throws -> AlbumItem? { throw MusicDataError.unavailable }
    func artists(of track: TrackItem) async throws -> [ArtistItem] { throw MusicDataError.unavailable }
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
        // 不看墙钟（负载高时会超时）：注入的防抖等待只记下要等多久并立即返回，断言提交与切换范围根本没有等防抖。
        let waits = DebounceWaits()
        let model = SearchModel(repository: repository, debounce: .seconds(5), sleep: waits.sleep)

        model.query = "晚安"
        model.submit()
        await model.waitUntilIdle()
        #expect(waits.durations.isEmpty)
        #expect(model.results.songs.map(\.id) == ["c-晚安"])
        #expect(model.canLoadMore)

        model.scope = .library
        await model.waitUntilIdle()
        #expect(waits.durations.isEmpty)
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

// MARK: - 搜索记录

/// 注入 `SearchModel` 的防抖等待：记下每次要等多久并立即返回；任务已取消时照 `Task.sleep` 抛出 `CancellationError`。
@MainActor
private final class DebounceWaits {
    private(set) var durations: [Duration] = []

    func sleep(_ duration: Duration) async throws {
        try Task.checkCancellation()
        durations.append(duration)
    }
}

/// 可拨动的“记录搜索与识曲记录”开关。
@MainActor
private final class SignalsSwitch {
    var isOn = true
}

extension SearchModelTests {
    private func makeHistory(_ toggle: SignalsSwitch) -> SearchHistoryStore {
        let directory = URL.temporaryDirectory.appending(path: "SearchModelTests/\(UUID().uuidString)", directoryHint: .isDirectory)
        return SearchHistoryStore(store: JSONFileStore(directory: directory), log: AppLog(), isEnabled: { toggle.isOn })
    }

    @Test func submittingRecordsQueryOnlyWhenSignalsEnabled() async {
        let toggle = SignalsSwitch()
        let history = makeHistory(toggle)
        let model = SearchModel(repository: FakeSearchRepository(), debounce: .seconds(5), history: history)

        // 打字不记，按“搜索”才记；防抖结束后再按一次也算提交（同一个词只有一条）。
        model.query = "晚安"
        #expect(history.count == 0)
        model.submit()
        await model.waitUntilIdle()
        model.submit()
        #expect(history.recentQueries(limit: 10) == ["晚安"])

        // 开关关闭：照常搜索，但不记。
        toggle.isOn = false
        model.query = "夜曲"
        model.submit()
        await model.waitUntilIdle()
        #expect(model.activeTerm == "夜曲")
        #expect(history.recentQueries(limit: 10) == ["晚安"])

        // 空白搜索词不算提交。
        toggle.isOn = true
        model.query = "  "
        model.submit()
        #expect(history.count == 1)
    }

    @Test func naturalSelectionSearchCountsAsSubmission() async {
        let history = makeHistory(SignalsSwitch())
        let directory = URL.temporaryDirectory.appending(path: "SearchModelTests/\(UUID().uuidString)", directoryHint: .isDirectory)
        let router = AppRouter(store: JSONFileStore(directory: directory), log: AppLog())
        let model = SearchModel(repository: FakeSearchRepository(), debounce: .seconds(5), history: history)
        model.scope = .library

        router.requestSearch("雨天咖啡馆")
        #expect(model.consumePendingSearch(from: router))
        await model.waitUntilIdle()
        #expect(model.scope == .catalog)
        #expect(history.recentQueries(limit: 10) == ["雨天咖啡馆"])
    }

    @Test func recentSearchFillsQueryAndSearchesWithoutDebounce() async {
        let history = makeHistory(SignalsSwitch())
        history.record(query: "爵士钢琴")
        history.record(query: "城市夜跑")
        let repository = FakeSearchRepository()
        let waits = DebounceWaits()
        let model = SearchModel(repository: repository, debounce: .seconds(5), history: history, sleep: waits.sleep)

        model.searchRecent("爵士钢琴")
        await model.waitUntilIdle()
        #expect(model.query == "爵士钢琴")
        #expect(repository.calls == [.init(scope: .catalog, term: "爵士钢琴", offset: 0)])
        #expect(waits.durations.isEmpty)
        #expect(history.recentQueries(limit: 10) == ["爵士钢琴", "城市夜跑"])
    }

    @Test func playingOrOpeningResultRecordsSelectionOnCurrentTerm() async {
        let toggle = SignalsSwitch()
        let history = makeHistory(toggle)
        let song = Self.song("s1")
        let repository = FakeSearchRepository()
        repository.catalogHandler = { _, _ in SearchResults(songs: [song]) }
        // 防抖等待立即返回：不提交、等防抖后自动搜索的情形，也不用等真实时间。
        let waits = DebounceWaits()
        let model = SearchModel(repository: repository, debounce: .seconds(5), history: history, sleep: waits.sleep)

        model.didPlay(song)
        #expect(history.count == 0, "没有搜索词时不记")

        // 没按“搜索”：这个词还没有记录，选择时新建一条。
        model.query = "晚安"
        await model.waitUntilIdle()
        #expect(model.phase == .results)
        model.didPlay(song)
        #expect(history.entries.map(\.query) == ["晚安"])
        #expect(history.entries.first?.selection == SearchHistoryEntry.Selection(
            kind: .song, title: song.title, artistName: song.artistName, track: song.ref
        ))

        model.didOpen(.album(AlbumItem(id: "a1", title: "夜航", artistName: "林间信号", source: .catalog, trackCount: 10)))
        #expect(history.entries.first?.selection == SearchHistoryEntry.Selection(kind: .album, title: "夜航", artistName: "林间信号"))
        model.didOpen(.artist(ArtistItem(id: "r1", name: "林间信号", source: .catalog)))
        #expect(history.entries.first?.selection == SearchHistoryEntry.Selection(kind: .artist, title: "林间信号"))
        #expect(history.count == 1)

        // 开关关闭：不记。
        toggle.isOn = false
        model.didPlay(song)
        #expect(history.entries.first?.selection?.kind == .artist)
    }
}
