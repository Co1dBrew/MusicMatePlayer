import Foundation
import MusicMateCore
import Testing
@testable import MusicMate

/// 只实现资料库分页的假仓库：记录查询、可挂起请求（测取消）、一次性错误注入。
@MainActor
private final class FakeLibraryRepository: MusicRepository {
    struct Call: Equatable {
        var kind: LibraryContentKind
        var query: LibraryQuery
    }

    var songs: [TrackItem] = []
    var albums: [AlbumItem] = []
    var artists: [ArtistItem] = []
    var playlists: [PlaylistItem] = []
    var calls: [Call] = []
    var cancelledCount = 0
    var nextError: MusicDataError?
    var holdsRequests = false
    private var held: [CheckedContinuation<Void, Never>] = []

    var heldCount: Int { held.count }

    /// 放行挂起的请求；之后的请求不再挂起。
    func releaseHeldRequests() {
        holdsRequests = false
        let pending = held
        held.removeAll()
        pending.forEach { $0.resume() }
    }

    private func gate(_ kind: LibraryContentKind, _ query: LibraryQuery) async throws {
        calls.append(Call(kind: kind, query: query))
        if holdsRequests {
            await withCheckedContinuation { held.append($0) }
        }
        if Task.isCancelled {
            cancelledCount += 1
            throw MusicDataError.cancelled
        }
        if let error = nextError {
            nextError = nil
            throw error
        }
    }

    private func page<Item: Sendable>(_ items: [Item], _ query: LibraryQuery) -> Page<Item> {
        let start = min(query.clampedOffset, items.count)
        let end = min(start + query.clampedLimit, items.count)
        return Page(items: Array(items[start ..< end]), nextOffset: end < items.count ? end : nil)
    }

    func librarySongs(_ query: LibraryQuery) async throws -> Page<TrackItem> {
        try await gate(.songs, query)
        var items = songs
        if let text = query.normalizedFilterText { items = items.filter { $0.title.localizedCaseInsensitiveContains(text) } }
        if let genre = query.normalizedGenre { items = items.filter { $0.genreNames.contains(genre) } }
        return page(items, query)
    }

    func libraryAlbums(_ query: LibraryQuery) async throws -> Page<AlbumItem> {
        try await gate(.albums, query)
        var items = albums
        if let text = query.normalizedFilterText { items = items.filter { $0.title.localizedCaseInsensitiveContains(text) } }
        return page(items, query)
    }

    func libraryArtists(_ query: LibraryQuery) async throws -> Page<ArtistItem> {
        try await gate(.artists, query)
        return page(artists, query)
    }

    func libraryPlaylists(_ query: LibraryQuery) async throws -> Page<PlaylistItem> {
        try await gate(.playlists, query)
        return page(playlists, query)
    }

    func searchCatalog(term: String, offset: Int, limit: Int) async throws -> SearchResults { .empty }
    func searchLibrary(term: String, limit: Int) async throws -> SearchResults { .empty }
    func albumTracks(_ album: AlbumItem) async throws -> [TrackItem] { [] }
    func playlistTracks(_ playlist: PlaylistItem) async throws -> [TrackItem] { [] }
    func artistDetail(_ artist: ArtistItem) async throws -> ArtistDetail { ArtistDetail() }
    func recentlyPlayed(limit: Int) async throws -> [TrackItem] { [] }
    func resolveTracks(_ refs: [TrackRef]) async throws -> [TrackItem?] { refs.map { _ in nil } }
    func personalRecommendations() async throws -> [RecommendationShelf] { [] }
    func similarArtists(_ artist: ArtistItem) async throws -> [ArtistItem] { [] }
    func artistStation(_ artist: ArtistItem) async throws -> StationItem? { nil }
    func trackStation(_ track: TrackItem) async throws -> StationItem? { nil }
    func catalogTopSongs(forArtistNamed name: String, limit: Int) async throws -> [TrackItem] { [] }
    func catalogChartSongs(limit: Int) async throws -> [TrackItem] { [] }
    func catalogSongs(matching term: String, limit: Int) async throws -> [TrackItem] { [] }
    func songs(in item: RecommendedItem, limit: Int) async throws -> [TrackItem] { [] }
    func album(containing track: TrackItem) async throws -> AlbumItem? { nil }
    func artists(of track: TrackItem) async throws -> [ArtistItem] { [] }
}

private func makeSong(_ index: Int, genres: [String] = [], playCount: Int? = nil) -> TrackItem {
    let id = "s\(index)"
    return TrackItem(id: id, ref: TrackRef(catalogId: id)!, title: "歌曲 \(index)", artistName: "测试艺人", genreNames: genres, playCount: playCount, source: .library)
}

private func makeAlbum(_ index: Int) -> AlbumItem {
    AlbumItem(id: "a\(index)", title: "专辑 \(index)", artistName: "测试艺人", source: .library, trackCount: 10)
}

/// 让出主线程直到条件成立（最多 1000 次）。
@MainActor
private func waitUntil(_ condition: () -> Bool) async {
    var attempts = 0
    while !condition(), attempts < 1000 {
        await Task.yield()
        attempts += 1
    }
}

@MainActor
struct LibraryModelTests {
    private func makeModel(_ repository: FakeLibraryRepository) -> LibraryModel {
        LibraryModel(repository: repository, debounce: .zero)
    }

    @Test func pagesAppendInOrderAndStopAtTheLastPage() async throws {
        let repository = FakeLibraryRepository()
        repository.songs = (0 ..< 250).map { makeSong($0) }
        let list = makeModel(repository).songs

        list.loadIfNeeded()
        #expect(list.phase == .loading)
        await list.waitUntilIdle()
        #expect(list.phase == .loaded)
        #expect(list.items.count == 100)
        #expect(list.nextOffset == 100)

        list.loadMore()
        await list.waitUntilIdle()
        #expect(list.items.count == 200)

        list.loadMore()
        await list.waitUntilIdle()
        #expect(list.items.map(\.id) == repository.songs.map(\.id))
        #expect(list.nextOffset == nil)
        #expect(!list.canLoadMore)

        // 末页之后：滚动、手动加载都不再请求。
        list.loadMore()
        list.loadMoreIfNeeded(after: try #require(list.items.last).id)
        await list.waitUntilIdle()
        #expect(repository.calls.map(\.query.offset) == [0, 100, 200])
        #expect(repository.calls.allSatisfy { $0.query.limit == 100 && $0.kind == .songs })
    }

    @Test func scrollingNearTheEndRequestsTheNextPageOnlyOnce() async throws {
        let repository = FakeLibraryRepository()
        repository.songs = (0 ..< 150).map { makeSong($0) }
        let list = makeModel(repository).songs
        list.loadIfNeeded()
        await list.waitUntilIdle()

        // 离末尾还远：不加载。
        list.loadMoreIfNeeded(after: list.items[10].id)
        #expect(!list.isLoadingMore)

        repository.holdsRequests = true
        let last = try #require(list.items.last).id
        list.loadMoreIfNeeded(after: last)
        list.loadMoreIfNeeded(after: list.items[95].id)
        list.loadMoreIfNeeded(after: last)
        list.loadMore()
        #expect(list.isLoadingMore)
        await waitUntil { repository.heldCount == 1 }
        #expect(repository.calls.count == 2)

        repository.releaseHeldRequests()
        await list.waitUntilIdle()
        #expect(repository.calls.map(\.query.offset) == [0, 100])
        #expect(list.items.count == 150)
        #expect(!list.hasMore)
        #expect(!list.isLoadingMore)
    }

    @Test func changingSortResetsPagingAndCancelsTheRequestInFlight() async throws {
        let repository = FakeLibraryRepository()
        repository.songs = (0 ..< 250).map { makeSong($0, playCount: $0) }
        let list = makeModel(repository).songs
        list.loadIfNeeded()
        await list.waitUntilIdle()
        list.loadMore()
        await list.waitUntilIdle()
        #expect(list.items.count == 200)

        repository.holdsRequests = true
        list.loadMore()
        await waitUntil { repository.heldCount == 1 }

        list.setSort(.playCount)
        #expect(list.sort == .playCount)
        #expect(list.ascending == false)
        #expect(list.items.isEmpty)
        #expect(list.phase == .loading)
        #expect(!list.isLoadingMore)

        repository.releaseHeldRequests()
        await list.waitUntilIdle()
        await waitUntil { repository.cancelledCount == 1 }
        #expect(repository.cancelledCount == 1)
        #expect(list.phase == .loaded)
        #expect(list.items.count == 100)
        #expect(list.nextOffset == 100)
        let last = try #require(repository.calls.last)
        #expect(last.query.offset == 0)
        #expect(last.query.sort == .playCount)
        #expect(last.query.ascending == false)

        // 切换方向同样从第一页开始。
        list.setAscending(true)
        await list.waitUntilIdle()
        #expect(repository.calls.last?.query.offset == 0)
        #expect(repository.calls.last?.query.ascending == true)
        #expect(list.items.count == 100)
    }

    @Test func eachKindOffersOnlyItsSupportedSorts() async {
        let repository = FakeLibraryRepository()
        repository.albums = (0 ..< 3).map(makeAlbum)
        let model = makeModel(repository)
        #expect(model.songs.supportedSorts == [.title, .dateAdded, .lastPlayed, .playCount])
        #expect(model.albums.supportedSorts == [.title, .dateAdded, .lastPlayed])
        #expect(model.playlists.supportedSorts == [.title, .dateAdded, .lastPlayed])
        #expect(model.artists.supportedSorts == [.title, .dateAdded])

        model.albums.loadIfNeeded()
        await model.albums.waitUntilIdle()
        model.albums.setSort(.playCount)
        model.playlists.setSort(.playCount)
        model.artists.setSort(.lastPlayed)
        #expect(model.albums.sort == .title)
        #expect(model.playlists.sort == .title)
        #expect(model.artists.sort == .title)
        #expect(repository.calls.count == 1)

        model.albums.setSort(.lastPlayed)
        await model.albums.waitUntilIdle()
        #expect(repository.calls.last == .init(kind: .albums, query: LibraryQuery(sort: .lastPlayed, ascending: false)))

        // 流派筛选只给歌曲。
        #expect(model.songs.supportsGenreFilter)
        #expect(!model.albums.supportsGenreFilter && !model.artists.supportsGenreFilter && !model.playlists.supportsGenreFilter)
        model.albums.setGenre("摇滚")
        #expect(model.albums.genre == nil)
    }

    @Test func filterTextReloadsTheVisibleListAndFollowsKindSwitches() async {
        let repository = FakeLibraryRepository()
        repository.songs = (0 ..< 30).map { makeSong($0) }
        repository.albums = (0 ..< 5).map(makeAlbum)
        let model = makeModel(repository)
        model.selectedKind = .songs
        model.activate()
        await model.songs.waitUntilIdle()
        #expect(model.songs.items.count == 30)

        model.filterText = "  歌曲 1  "
        await model.songs.waitUntilIdle()
        #expect(model.songs.activeFilterText == "歌曲 1")
        #expect(repository.calls.last?.query.filterText == "歌曲 1")
        #expect(repository.calls.last?.query.offset == 0)
        #expect(model.songs.items.count == 11)

        // 只有空白等于不筛选；没变化不重新请求。
        model.filterText = "   "
        await model.songs.waitUntilIdle()
        #expect(model.songs.activeFilterText == nil)
        #expect(model.songs.items.count == 30)
        let count = repository.calls.count
        model.filterText = " "
        await model.songs.waitUntilIdle()
        #expect(repository.calls.count == count)

        // 没有匹配：空态；切换种类时筛选带过去，没显示过的种类此时才请求。
        model.filterText = "专辑 3"
        await model.songs.waitUntilIdle()
        #expect(model.songs.phase == .empty)
        #expect(model.albums.phase == .idle)
        model.selectedKind = .albums
        await model.albums.waitUntilIdle()
        #expect(repository.calls.last == .init(kind: .albums, query: LibraryQuery(filterText: "专辑 3")))
        #expect(model.albums.items.map(\.id) == ["a3"])
    }

    @Test func genreChipsAreCollectedFromLoadedSongs() async {
        let repository = FakeLibraryRepository()
        repository.songs = (0 ..< 150).map { index in
            switch index % 3 {
            case 0: makeSong(index, genres: ["摇滚", "流行", "摇滚"])
            case 1: makeSong(index, genres: [" 流行 "])
            default: makeSong(index)
            }
        }
        let list = makeModel(repository).songs
        list.loadIfNeeded()
        await list.waitUntilIdle()
        // 第一页：流行 67 首、摇滚 34 首。
        #expect(list.genreOptions == ["流行", "摇滚"])

        list.setGenre("摇滚")
        await list.waitUntilIdle()
        #expect(repository.calls.last?.query.genre == "摇滚")
        #expect(list.items.count == 50)
        #expect(list.items.allSatisfy { $0.genreNames.contains("摇滚") })
        // 选中后其他候选仍在。
        #expect(list.genreOptions == ["流行", "摇滚"])

        list.setGenre(nil)
        await list.waitUntilIdle()
        #expect(repository.calls.last?.query.genre == nil)
        #expect(list.items.count == 100)

        var tally = LibraryGenreTally()
        tally.add(["Rock", " Rock ", ""])
        tally.add(["Jazz"])
        tally.add(["Jazz", "Blues"])
        #expect(tally.ranked == ["Jazz", "Blues", "Rock"])
    }

    @Test func failuresCanBeRetried() async throws {
        let repository = FakeLibraryRepository()
        repository.songs = (0 ..< 150).map { makeSong($0) }
        let list = makeModel(repository).songs

        repository.nextError = .network
        list.loadIfNeeded()
        await list.waitUntilIdle()
        #expect(list.phase == .failed(.network))
        #expect(list.items.isEmpty)

        list.retry()
        await list.waitUntilIdle()
        #expect(list.phase == .loaded)
        #expect(list.items.count == 100)

        // 下一页失败：保留已加载内容，滚动不自动重试，点重试才再请求。
        repository.nextError = .unavailable
        list.loadMore()
        await list.waitUntilIdle()
        #expect(list.loadMoreError == .unavailable)
        #expect(list.items.count == 100)
        list.loadMoreIfNeeded(after: try #require(list.items.last).id)
        #expect(!list.isLoadingMore)
        list.retry()
        await list.waitUntilIdle()
        #expect(list.loadMoreError == nil)
        #expect(list.items.count == 150)

        // 取消不当作失败提示。
        repository.nextError = .cancelled
        list.reload()
        await list.waitUntilIdle()
        #expect(list.phase == .idle)
    }

    @Test func refreshReplacesTheFirstPageAndKeepsContentOnFailure() async {
        let repository = FakeLibraryRepository()
        repository.songs = (0 ..< 150).map { makeSong($0) }
        let list = makeModel(repository).songs
        list.loadIfNeeded()
        await list.waitUntilIdle()
        list.loadMore()
        await list.waitUntilIdle()
        #expect(list.items.count == 150)

        // 资料库在别处多了一首：刷新后从第一页重新开始，新歌出现。
        repository.songs.insert(makeSong(999), at: 0)
        await list.refresh()
        #expect(list.phase == .loaded)
        #expect(list.items.count == 100)
        #expect(list.items.first?.id == "s999")
        #expect(list.nextOffset == 100)

        // 刷新失败、被取消：保留现有内容，不显示失败页。
        repository.nextError = .network
        await list.refresh()
        #expect(list.phase == .loaded)
        #expect(list.items.count == 100)
        repository.nextError = .cancelled
        await list.refresh()
        #expect(list.phase == .loaded)
        #expect(list.items.count == 100)

        // 资料库清空后刷新：显示空状态；空状态下再刷新失败才显示失败。
        repository.songs = []
        await list.refresh()
        #expect(list.phase == .empty)
        repository.nextError = .network
        await list.refresh()
        #expect(list.phase == .failed(.network))
    }

    @Test func playlistChangesReloadTheVisiblePlaylistListOrMarkItStale() async {
        let repository = FakeLibraryRepository()
        repository.playlists = [PlaylistItem(id: "p0", name: "歌单 0", source: .library)]
        let model = makeModel(repository)
        model.selectedKind = .playlists
        model.activate()
        await model.playlists.waitUntilIdle()
        #expect(model.playlists.items.map(\.id) == ["p0"])

        // 正在显示歌单：写入后立即在后台重新加载，期间保留现有内容。
        repository.playlists.append(PlaylistItem(id: "p1", name: "歌单 1", source: .library))
        model.playlistsDidChange()
        #expect(model.playlists.phase == .loaded)
        await model.playlists.waitUntilIdle()
        #expect(model.playlists.items.map(\.id) == ["p0", "p1"])

        // 没在显示歌单：只标记，不发请求；切回歌单时才重新加载。
        model.selectedKind = .songs
        await model.songs.waitUntilIdle()
        repository.playlists.append(PlaylistItem(id: "p2", name: "歌单 2", source: .library))
        let callsBefore = repository.calls.count
        model.playlistsDidChange()
        await model.playlists.waitUntilIdle()
        #expect(repository.calls.count == callsBefore)
        model.selectedKind = .playlists
        await model.playlists.waitUntilIdle()
        #expect(model.playlists.items.map(\.id) == ["p0", "p1", "p2"])

        // 没有变化时切换种类不重复请求。
        let callsAfter = repository.calls.count
        model.selectedKind = .songs
        model.selectedKind = .playlists
        await model.playlists.waitUntilIdle()
        #expect(repository.calls.count == callsAfter)
    }

    /// 资料库默认先显示歌单，顶部顺序是 歌单 / 歌曲 / 专辑 / 艺人。
    @Test func playlistsAreTheDefaultAndFirstKind() async {
        let repository = FakeLibraryRepository()
        let model = makeModel(repository)
        #expect(model.selectedKind == .playlists)
        #expect(LibraryContentKind.displayOrder == [.playlists, .songs, .albums, .artists])
        model.activate()
        await model.playlists.waitUntilIdle()
        #expect(repository.calls.map(\.kind) == [.playlists])
    }

    @Test func switchingRepositoryReloadsOnlyTheVisibleKind() async {
        let first = FakeLibraryRepository()
        first.songs = [makeSong(1)]
        let second = FakeLibraryRepository()
        second.songs = [makeSong(2), makeSong(3)]
        let model = makeModel(first)
        model.selectedKind = .songs
        model.activate()
        await model.songs.waitUntilIdle()
        #expect(model.songs.items.map(\.id) == ["s1"])

        model.setRepository(second)
        await model.songs.waitUntilIdle()
        #expect(model.songs.items.map(\.id) == ["s2", "s3"])
        #expect(model.albums.phase == .idle)
        #expect(second.calls.map(\.kind) == [.songs])
    }

    #if DEBUG_PANEL
    @Test func demoScreenParsesLibraryKinds() {
        #expect(AppDemoScreen.parse("library:songs") == .library(.songs))
        #expect(AppDemoScreen.parse("library:playlists") == .library(.playlists))
        #expect(AppDemoScreen.parse("library:unknown") == nil)
    }
    #endif
}

@MainActor
struct LibraryAttributeFormatterTests {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return calendar
    }()

    /// 2025-11-13 10:13（上海）。
    private let now = Date(timeIntervalSince1970: 1_763_000_000)

    private var formatter: LibraryAttributeFormatter {
        LibraryAttributeFormatter(now: now, calendar: calendar, locale: Locale(identifier: "zh_Hans_CN"))
    }

    @Test func missingValuesShowUnknownInsteadOfZero() {
        #expect(formatter.genre([]) == nil)
        #expect(formatter.genre(["  "]) == nil)
        #expect(formatter.playCount(nil) == "播放次数未知")
        #expect(formatter.lastPlayed(nil) == "暂无播放记录")
        #expect(formatter.dateAdded(nil) == "加入时间未知")

        let track = makeSong(1)
        let lines = formatter.summaryLines(for: track)
        #expect(lines == ["播放次数未知", "暂无播放记录", "加入时间未知"])
        #expect(!lines.joined().contains("0"))
        #expect(formatter.accessibilityDescription(for: track) == "播放次数未知，暂无播放记录，加入时间未知")
    }

    /// 真机反馈 UI5：流派未知时行尾与 VoiceOver 都不提流派（不显示“流派未知”），只剩播放次数等。
    @Test func unknownGenreIsOmitted() {
        let track = makeSong(3, genres: [" "], playCount: 2)
        let lines = formatter.summaryLines(for: track)
        #expect(lines.first == "播放 2 次")
        #expect(!lines.joined().contains("流派"))
        #expect(formatter.accessibilityDescription(for: track) == "播放 2 次，暂无播放记录，加入时间未知")
    }

    @Test func knownValuesUseChineseFormats() throws {
        #expect(formatter.genre([" 摇滚 ", "流行"]) == "摇滚")
        #expect(formatter.playCount(12) == "播放 12 次")
        #expect(formatter.playCount(0) == "未播放过")
        #expect(formatter.lastPlayed(now) == "今天播放")
        #expect(formatter.lastPlayed(now.addingTimeInterval(3_600)) == "今天播放")
        #expect(formatter.lastPlayed(now.addingTimeInterval(-86_400)) == "昨天播放")
        #expect(formatter.dateAdded(now.addingTimeInterval(-3 * 86_400)) == "3 天前加入")
        #expect(formatter.dateAdded(now.addingTimeInterval(-6 * 86_400)) == "6 天前加入")

        let old = try #require(calendar.date(from: DateComponents(year: 2024, month: 5, day: 2, hour: 12)))
        let added = formatter.dateAdded(old)
        #expect(added.contains("2024") && added.hasSuffix(" 加入"))
        #expect(formatter.lastPlayed(old).hasSuffix(" 播放"))
        // 今年的日期省略年份。
        let thisYear = try #require(calendar.date(from: DateComponents(year: 2025, month: 3, day: 1, hour: 12)))
        let played = formatter.lastPlayed(thisYear)
        #expect(!played.contains("2025") && played.hasSuffix(" 播放"))

        var track = makeSong(2, genres: ["爵士"], playCount: 5)
        track.lastPlayedDate = now
        track.libraryAddedDate = now.addingTimeInterval(-86_400)
        #expect(formatter.summaryLines(for: track) == ["爵士 · 播放 5 次", "今天播放", "昨天加入"])
        #expect(formatter.accessibilityDescription(for: track) == "流派 爵士，播放 5 次，今天播放，昨天加入")
    }
}
