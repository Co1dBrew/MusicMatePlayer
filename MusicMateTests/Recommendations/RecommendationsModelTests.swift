#if DEBUG_PANEL
import Foundation
import MusicMateCore
import Testing
@testable import MusicMate

// MARK: - 测试辅助

/// 固定的测试数据（取自确定的假数据，不手写模型）。
@MainActor
private enum Fixtures {
    static let data = MockMusicRepository(latency: .zero).data
    static var artist: ArtistItem { data.catalogArtists[0] }
    static var track: TrackItem { data.librarySongs[0] }
    static var similarArtists: [ArtistItem] { Array(data.catalogArtists[1 ... 3]) }

    static func shelf(_ id: String) -> RecommendationShelf {
        RecommendationShelf(id: id, title: "货架 \(id)", items: [.album(data.catalogAlbums[0])])
    }

    static func station(_ id: String) -> StationItem {
        StationItem(id: id, name: "电台 \(id)")
    }
}

/// 可控的推荐数据源：各请求的结果可改（在请求发出时取定），某类请求可以扣住直到放行。
@MainActor
private final class FakeRecommendationSource {
    enum Kind: Hashable {
        case shelves, seeds, similar, artistStation, trackStation
    }

    var shelves: Result<[RecommendationShelf], MusicDataError> = .success([Fixtures.shelf("s1")])
    var seeds: Result<RecommendationSeeds, MusicDataError> = .success(RecommendationSeeds(artist: Fixtures.artist, track: Fixtures.track))
    var similar: Result<[ArtistItem], MusicDataError> = .success(Fixtures.similarArtists)
    var artistStation: Result<StationItem?, MusicDataError> = .success(Fixtures.station("artist"))
    var trackStation: Result<StationItem?, MusicDataError> = .success(Fixtures.station("track"))

    /// 扣住的请求种类：之后发出的这类请求挂起，直到 `release(_:)`。
    var held: Set<Kind> = []
    private(set) var calls: [Kind] = []
    private var waiting: [Kind: [CheckedContinuation<Void, Never>]] = [:]

    func count(_ kind: Kind) -> Int { calls.filter { $0 == kind }.count }
    func waitingCount(_ kind: Kind) -> Int { waiting[kind]?.count ?? 0 }

    func release(_ kind: Kind) {
        held.remove(kind)
        (waiting.removeValue(forKey: kind) ?? []).forEach { $0.resume() }
    }

    var loaders: RecommendationsLoaders {
        RecommendationsLoaders(
            personalRecommendations: { [self] in try await respond(.shelves, with: shelves) },
            seeds: { [self] in try await respond(.seeds, with: seeds) },
            similarArtists: { [self] _ in try await respond(.similar, with: similar) },
            artistStation: { [self] _ in try await respond(.artistStation, with: artistStation) },
            trackStation: { [self] _ in try await respond(.trackStation, with: trackStation) }
        )
    }

    private func respond<Value>(_ kind: Kind, with result: Result<Value, MusicDataError>) async throws -> Value {
        calls.append(kind)
        if held.contains(kind) {
            await withCheckedContinuation { waiting[kind, default: []].append($0) }
        }
        return try result.get()
    }
}

@MainActor
private func waitUntil(_ condition: () -> Bool) async {
    // 条件满足就返回；上限放宽到 10 秒：整套测试并行跑、机器忙时，失败分支偶尔要 3 秒以上才走完（曾多次偶发失败）。
    let deadline = ContinuousClock.now + .seconds(10)
    while !condition(), ContinuousClock.now < deadline {
        try? await Task.sleep(for: .milliseconds(2))
    }
}

private extension RecommendationPhase {
    var isFailed: Bool {
        if case .failed = self { true } else { false }
    }
}

// MARK: - 模型

@MainActor
@Suite("为你推荐")
struct RecommendationsModelTests {
    @Test func loadsAllThreeBlocks() async {
        let source = FakeRecommendationSource()
        let model = RecommendationsModel(loaders: source.loaders)
        await model.loadIfNeeded()

        #expect(model.applePhase == .loaded([Fixtures.shelf("s1")]))
        #expect(model.similarArtistsPhase == .loaded(SimilarArtistsResult(seed: Fixtures.artist, artists: Fixtures.similarArtists)))
        #expect(model.stationsPhase == .loaded([
            SeededStation(station: Fixtures.station("artist"), seed: .artist(Fixtures.artist)),
            SeededStation(station: Fixtures.station("track"), seed: .track(Fixtures.track)),
        ]))

        // 已有结果：再次出现不重复请求。
        let callCount = source.calls.count
        await model.loadIfNeeded()
        #expect(source.calls.count == callCount)
    }

    @Test func emptyRecommendationsAreAnEmptyStateNotAFailure() async {
        let source = FakeRecommendationSource()
        source.shelves = .success([])
        let model = RecommendationsModel(loaders: source.loaders)
        await model.loadIfNeeded()

        #expect(model.applePhase == .empty)
        #expect(model.applePhase.hasResult)
        #expect(model.similarArtistsPhase.hasResult)
        #expect(model.stationsPhase.hasResult)
    }

    @Test func failureIsRetriedOnlyOnRequest() async {
        let source = FakeRecommendationSource()
        source.shelves = .failure(.network)
        let model = RecommendationsModel(loaders: source.loaders)
        await model.loadIfNeeded()
        #expect(model.applePhase == .failed(RecommendationsModel.failureMessage(for: MusicDataError.network)))

        // 失败待重试：再次出现不自动重试。
        await model.loadIfNeeded()
        #expect(source.count(.shelves) == 1)

        source.shelves = .success([Fixtures.shelf("s2")])
        await model.retryApple()
        #expect(model.applePhase == .loaded([Fixtures.shelf("s2")]))
        #expect(source.count(.seeds) == 1)
    }

    @Test func cancelledLoadGoesBackToIdle() async {
        let source = FakeRecommendationSource()
        source.shelves = .failure(.cancelled)
        let model = RecommendationsModel(loaders: source.loaders)
        await model.loadIfNeeded()
        #expect(model.applePhase == .idle)

        source.shelves = .success([Fixtures.shelf("s1")])
        await model.loadIfNeeded()
        #expect(model.applePhase == .loaded([Fixtures.shelf("s1")]))
    }

    @Test func staleResultsAreDiscarded() async {
        let source = FakeRecommendationSource()
        source.held = [.shelves]
        let model = RecommendationsModel(loaders: source.loaders)
        let first = Task { await model.loadIfNeeded() }
        await waitUntil { source.waitingCount(.shelves) == 1 }

        source.held = []
        source.shelves = .success([Fixtures.shelf("new")])
        await model.refresh()
        #expect(model.applePhase == .loaded([Fixtures.shelf("new")]))

        // 第一次请求现在才带着旧结果回来：丢弃。
        source.release(.shelves)
        await first.value
        #expect(model.applePhase == .loaded([Fixtures.shelf("new")]))
    }

    @Test func refreshKeepsShownContentUntilNewResultsArrive() async {
        let source = FakeRecommendationSource()
        let model = RecommendationsModel(loaders: source.loaders)
        await model.loadIfNeeded()

        source.held = [.shelves, .similar]
        source.shelves = .success([Fixtures.shelf("s2")])
        let refreshing = Task { await model.refresh() }
        await waitUntil { source.waitingCount(.shelves) == 1 && source.waitingCount(.similar) == 1 }
        #expect(model.applePhase == .loaded([Fixtures.shelf("s1")]))
        #expect(model.similarArtistsPhase.hasResult)

        source.release(.shelves)
        source.release(.similar)
        await refreshing.value
        #expect(model.applePhase == .loaded([Fixtures.shelf("s2")]))
        // 下拉刷新重新读取种子。
        #expect(source.count(.seeds) == 2)
    }

    @Test func changingRepositoryResetsAndReloadsFromIt() async {
        let model = RecommendationsModel()
        let first = MockMusicRepository(latency: .zero)
        model.setRepository(first)
        await model.loadIfNeeded()

        guard case let .loaded(shelves) = model.applePhase else {
            Issue.record("没有加载出 Apple Music 推荐：\(model.applePhase)")
            return
        }
        #expect(!shelves.isEmpty)
        // 种子来自假数据的最近播放；艺人按名称在曲库里找到，相似艺人照假数据的条数。
        if case let .loaded(result) = model.similarArtistsPhase {
            #expect(result.artists.count == MockMusicRepository.similarArtistCount)
        } else {
            Issue.record("没有加载出相似艺人：\(model.similarArtistsPhase)")
        }
        if case let .loaded(stations) = model.stationsPhase {
            #expect(stations.contains { if case .artist = $0.seed { true } else { false } })
        } else {
            Issue.record("没有加载出电台：\(model.stationsPhase)")
        }

        // 同一个仓库：不重置。
        model.setRepository(first)
        #expect(model.applePhase.hasResult)

        let second = MockMusicRepository(latency: .zero)
        second.recommendationsMode = .empty
        model.setRepository(second)
        #expect(model.applePhase == .idle)
        #expect(model.similarArtistsPhase == .idle)
        #expect(model.stationsPhase == .idle)

        await model.loadIfNeeded()
        #expect(model.applePhase == .empty)
        #expect(model.similarArtistsPhase == .empty)
        #expect(model.stationsPhase == .empty)
    }

    @Test func missingSeedsHideSeededBlocksWithoutError() async {
        let source = FakeRecommendationSource()
        source.seeds = .success(RecommendationSeeds())
        let model = RecommendationsModel(loaders: source.loaders)
        await model.loadIfNeeded()
        #expect(model.similarArtistsPhase == .empty)
        #expect(model.stationsPhase == .empty)
        #expect(source.count(.similar) == 0 && source.count(.artistStation) == 0 && source.count(.trackStation) == 0)
        #expect(model.applePhase == .loaded([Fixtures.shelf("s1")]))

        // 读不到最近播放：同样不显示，不报错。
        let failing = FakeRecommendationSource()
        failing.seeds = .failure(.network)
        let other = RecommendationsModel(loaders: failing.loaders)
        await other.loadIfNeeded()
        #expect(other.similarArtistsPhase == .empty)
        #expect(other.stationsPhase == .empty)
    }

    @Test func artistMissingInCatalogHidesArtistBlocksOnly() async {
        let source = FakeRecommendationSource()
        source.seeds = .success(RecommendationSeeds(track: Fixtures.track))
        let model = RecommendationsModel(loaders: source.loaders)
        await model.loadIfNeeded()
        #expect(model.similarArtistsPhase == .empty)
        #expect(model.stationsPhase == .loaded([SeededStation(station: Fixtures.station("track"), seed: .track(Fixtures.track))]))

        // 相似艺人返回空或找不到种子艺人：不显示，不报错。
        source.seeds = .success(RecommendationSeeds(artist: Fixtures.artist))
        source.similar = .failure(.notFound)
        await model.refresh()
        #expect(model.similarArtistsPhase == .empty)
        source.similar = .success([])
        await model.refresh()
        #expect(model.similarArtistsPhase == .empty)
    }

    @Test func nilStationHidesOnlyThatCard() async {
        let source = FakeRecommendationSource()
        source.artistStation = .success(nil)
        let model = RecommendationsModel(loaders: source.loaders)
        await model.loadIfNeeded()
        #expect(model.stationsPhase == .loaded([SeededStation(station: Fixtures.station("track"), seed: .track(Fixtures.track))]))

        source.trackStation = .success(nil)
        await model.refresh()
        #expect(model.stationsPhase == .empty)
    }

    @Test func oneFailedStationKeepsTheOtherAndRetryReusesSeeds() async {
        let source = FakeRecommendationSource()
        source.artistStation = .failure(.network)
        let model = RecommendationsModel(loaders: source.loaders)
        await model.loadIfNeeded()
        #expect(model.stationsPhase == .loaded([SeededStation(station: Fixtures.station("track"), seed: .track(Fixtures.track))]))

        source.trackStation = .failure(.network)
        await model.refresh()
        #expect(model.stationsPhase.isFailed)

        source.artistStation = .success(Fixtures.station("artist"))
        source.trackStation = .success(nil)
        await model.retryStations()
        #expect(model.stationsPhase == .loaded([SeededStation(station: Fixtures.station("artist"), seed: .artist(Fixtures.artist))]))
        // 首次加载与下拉刷新各读一次种子，重试沿用。
        #expect(source.count(.seeds) == 2)
    }

    @Test func blocksLoadAndFailIndependently() async {
        // Apple Music 推荐扣住时，相似艺人（失败）与电台照常结束。
        let source = FakeRecommendationSource()
        source.held = [.shelves]
        source.similar = .failure(.network)
        let model = RecommendationsModel(loaders: source.loaders)
        let loading = Task { await model.loadIfNeeded() }
        await waitUntil { model.stationsPhase.hasResult && model.similarArtistsPhase.isFailed }
        #expect(model.applePhase == .loading)
        #expect(model.similarArtistsPhase.isFailed)
        #expect(model.stationsPhase.hasResult)
        source.release(.shelves)
        await loading.value
        #expect(model.applePhase == .loaded([Fixtures.shelf("s1")]))

        // 种子扣住时，Apple Music 推荐照常显示。
        let other = FakeRecommendationSource()
        other.held = [.seeds]
        let second = RecommendationsModel(loaders: other.loaders)
        let task = Task { await second.loadIfNeeded() }
        await waitUntil { second.applePhase.hasResult }
        #expect(second.similarArtistsPhase == .loading)
        #expect(second.stationsPhase == .loading)
        other.release(.seeds)
        await task.value
        #expect(second.similarArtistsPhase.hasResult)
        #expect(second.stationsPhase.hasResult)
    }

    // MARK: 种子与截图钩子

    @Test func seedArtistIsMatchedByName() {
        var accented = Fixtures.data.catalogArtists[0]
        accented.name = "Beyoncé"
        var lookalike = Fixtures.data.catalogArtists[1]
        lookalike.name = "Beyoncé Tribute"
        let artists = [lookalike, accented]

        #expect(RecommendationSeeds.matchingArtist(named: "beyonce", in: artists) == accented)
        #expect(RecommendationSeeds.matchingArtist(named: "Beyoncé & Jay-Z", in: artists) == accented)
        #expect(RecommendationSeeds.matchingArtist(named: "Beyon", in: artists) == nil)
        #expect(RecommendationSeeds.searchTerms(forArtistNamed: "A feat. B") == ["A feat. B", "A"])
        #expect(RecommendationSeeds.searchTerms(forArtistNamed: "A") == ["A"])
        #expect(RecommendationSeeds.searchTerms(forArtistNamed: "  ").isEmpty)
    }

    @Test func demoScreenParsesRecommendations() {
        #expect(AppDemoScreen.parse("recommendations") == .recommendations(.normal))
        #expect(AppDemoScreen.parse("recommendations:empty") == .recommendations(.empty))
        #expect(AppDemoScreen.parse("recommendations:failed") == .recommendations(.failed))
        #expect(AppDemoScreen.parse("recommendations:other") == nil)
        #expect(RecommendationsDemoMode.normal.mockMode == .normal)
        #expect(RecommendationsDemoMode.empty.mockMode == .empty)
        #expect(RecommendationsDemoMode.failed.mockMode == .failing(.network))
    }
}
#endif
