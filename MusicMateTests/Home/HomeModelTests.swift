#if DEBUG_PANEL
import Foundation
import MusicMateCore
import Testing
@testable import MusicMate

// MARK: - 测试辅助

/// 协调器与它的假依赖：零延迟假仓库、不自动下一首的假引擎、临时目录存储、已授权且已订阅、手动计时器。
@MainActor
private final class HomeFixture {
    let repository: MockMusicRepository
    let auth: MusicAuthService
    let store: JSONFileStore
    private(set) var engine: MockPlaybackEngine
    private(set) var player: PlayerCoordinator

    init() {
        let auth = MusicAuthService(log: AppLog(), initialStatus: .notDetermined)
        auth.simulate(.authorizedSubscribed)
        let store = JSONFileStore(
            directory: URL.temporaryDirectory.appending(path: "HomeModelTests/\(UUID().uuidString)", directoryHint: .isDirectory)
        )
        let repository = MockMusicRepository(latency: .zero)
        let engine = MockPlaybackEngine(autoAdvance: false)
        self.auth = auth
        self.store = store
        self.repository = repository
        self.engine = engine
        player = Self.makePlayer(engine: engine, repository: repository, auth: auth, store: store)
    }

    private static func makePlayer(
        engine: MockPlaybackEngine,
        repository: MockMusicRepository,
        auth: MusicAuthService,
        store: JSONFileStore
    ) -> PlayerCoordinator {
        PlayerCoordinator(
            engine: engine,
            repository: repository,
            auth: auth,
            store: store,
            log: AppLog(),
            scheduler: ManualPlayerScheduler()
        )
    }

    /// 上次运行留下一个暂停的队列，再模拟冷启动：新的引擎与协调器从快照恢复（只准备、不播放）。
    func coldStartWithRestoredQueue() async throws {
        let songs = Array(repository.data.librarySongs.filter { $0.isPlayable && ($0.duration ?? 0) >= 60 }.prefix(5))
        await player.addToQueue(songs)
        player.persistNow()
        try #require(store.load(QueueSnapshot.self, forKey: .queueSnapshot) != nil)
        engine = MockPlaybackEngine(autoAdvance: false)
        player = Self.makePlayer(engine: engine, repository: repository, auth: auth, store: store)
        player.restoreFromSnapshot()
        try await player.restorePreparation?.value
    }
}

/// 假的“最近播放”来源：按顺序返回预设结果，并记下每次请求时模型的状态（看“加载中”与“刷新时保留列表”）。
@MainActor
private final class HomeLoadProbe {
    weak var model: HomeModel?
    var results: [Result<[TrackItem], MusicDataError>]
    private(set) var phasesAtRequest: [HomeRecentPhase] = []

    init(_ results: [Result<[TrackItem], MusicDataError>]) {
        self.results = results
    }

    func load() throws -> [TrackItem] {
        phasesAtRequest.append(model?.recentPhase ?? .idle)
        return try results.removeFirst().get()
    }

    func makeModel() -> HomeModel {
        let model = HomeModel(loader: { [self] _ in try self.load() })
        self.model = model
        return model
    }
}

private func homeTrack(_ number: Int) -> TrackItem {
    TrackItem(
        id: "h\(number)",
        ref: TrackRef(catalogId: "hc\(number)")!,
        title: "Song \(number)",
        artistName: "Artist",
        duration: 200,
        source: .catalog
    )
}

// MARK: - 测试

@MainActor
struct HomeModelTests {
    // MARK: 继续播放卡片的显示条件

    private func card(
        _ status: PlayerStatus,
        hasTrack: Bool = true,
        queueCount: Int = 3,
        restored: Bool = false,
        position: TimeInterval = 50,
        duration: TimeInterval? = 200
    ) -> ContinuePlayingCardState? {
        ContinuePlayingCardState(
            nowPlaying: hasTrack ? homeTrack(1) : nil,
            queueCount: queueCount,
            status: status,
            isRestoredSnapshot: restored,
            position: position,
            duration: duration
        )
    }

    @Test func continueCardShowsForPausedInterruptedFailedAndRestoredQueue() {
        #expect(card(.paused) != nil)
        #expect(card(.interrupted) != nil)
        #expect(card(.failed(.network)) != nil)
        #expect(card(.paused)?.isRestored == false)
        #expect(card(.paused, restored: true)?.isRestored == true)
        #expect(card(.paused)?.isStarting == false)
        // 用户点了“继续播放”、恢复的队列正在开播：卡片保留，按钮显示进行中。
        #expect(card(.loading, restored: true)?.isStarting == true)
    }

    @Test func continueCardHiddenWithoutQueueOrWhilePlaying() {
        #expect(card(.paused, hasTrack: false) == nil)
        #expect(card(.paused, queueCount: 0) == nil)
        #expect(card(.idle, hasTrack: false, queueCount: 0) == nil)
        #expect(card(.playing) == nil)
        #expect(card(.playing, restored: true) == nil)
        // 点某首歌开始的新播放：不让卡片闪出来。
        #expect(card(.loading) == nil)
    }

    @Test func continueCardProgress() {
        #expect(card(.paused, position: 50, duration: 200)?.progress == 0.25)
        #expect(card(.paused, position: 500, duration: 200)?.progress == 1)
        #expect(card(.paused, position: 50, duration: nil)?.progress == nil)
        #expect(card(.paused, position: 50, duration: 0)?.progress == nil)
    }

    // MARK: 不自动开播

    @Test func enteringHomeAndRefreshingNeverStartsPlayback() async throws {
        let fixture = HomeFixture()
        try await fixture.coldStartWithRestoredQueue()
        let player = fixture.player
        #expect(player.isRestoredSnapshot)
        #expect(player.status == .paused)

        // 进入首页（加载最近播放）、下拉刷新、重试：只读数据。
        let model = HomeModel()
        model.setRepository(fixture.repository)
        await model.loadIfNeeded()
        await model.refresh()
        await model.retry()
        #expect(model.recentPhase.hasResult)

        #expect(fixture.engine.state.status != .playing)
        #expect(player.status == .paused)
        #expect(player.isRestoredSnapshot)
        let card = try #require(ContinuePlayingCardState(player: player))
        #expect(card.isRestored)
        #expect(card.track == player.nowPlaying)
    }

    @Test func continuePlayingStartsOnlyWhenTapped() async throws {
        let fixture = HomeFixture()
        try await fixture.coldStartWithRestoredQueue()
        let model = HomeModel()
        model.setRepository(fixture.repository)
        await model.loadIfNeeded()
        #expect(fixture.engine.state.status != .playing)

        // 用户点“继续播放”。
        await model.continuePlaying(with: fixture.player)
        #expect(fixture.engine.state.status == .playing)
        #expect(fixture.player.status == .playing)
        #expect(ContinuePlayingCardState(player: fixture.player) == nil)

        // 已在播放时再点（重复点按）不会变成暂停。
        await model.continuePlaying(with: fixture.player)
        #expect(fixture.engine.state.status == .playing)
    }

    @Test func continuePlayingWithoutQueueDoesNothing() async {
        let fixture = HomeFixture()
        await HomeModel().continuePlaying(with: fixture.player)
        #expect(fixture.player.status == .idle)
        #expect(fixture.engine.state.status != .playing)
    }

    // MARK: 最近播放

    @Test func loadsRecentlyPlayedFromRepositoryOnce() async throws {
        let repository = MockMusicRepository(latency: .zero)
        let expected = try await repository.recentlyPlayed(limit: HomeModel.recentLimit)
        #expect(!expected.isEmpty && expected.count <= HomeModel.recentLimit)

        let model = HomeModel()
        model.setRepository(repository)
        #expect(model.recentPhase == .idle)
        await model.loadIfNeeded()
        #expect(model.recentPhase == .loaded(expected))

        // 再次出现、同一个仓库：不重复请求。
        let requests = repository.requestCount
        model.setRepository(repository)
        await model.loadIfNeeded()
        #expect(repository.requestCount == requests)
        #expect(model.recentPhase == .loaded(expected))
    }

    @Test func showsLoadingThenEmptyState() async {
        let probe = HomeLoadProbe([.success([])])
        let model = probe.makeModel()
        await model.loadIfNeeded()
        #expect(probe.phasesAtRequest == [.loading])
        #expect(model.recentPhase == .empty)
    }

    @Test func failureThenRetryLoads() async {
        let tracks = [homeTrack(1), homeTrack(2)]
        let probe = HomeLoadProbe([.failure(.network), .success(tracks)])
        let model = probe.makeModel()
        await model.loadIfNeeded()
        #expect(model.recentPhase == .failed(HomeModel.failureMessage(for: MusicDataError.network)))

        // 失败后不自动重新请求，只有点“重试”才会。
        await model.loadIfNeeded()
        #expect(probe.phasesAtRequest.count == 1)
        await model.retry()
        #expect(probe.phasesAtRequest.last == .loading)
        #expect(model.recentPhase == .loaded(tracks))
    }

    @Test func refreshKeepsListUntilNewResult() async {
        let first = [homeTrack(1)]
        let second = [homeTrack(2), homeTrack(1)]
        let probe = HomeLoadProbe([.success(first), .success(second), .success([])])
        let model = probe.makeModel()
        await model.loadIfNeeded()
        await model.refresh()
        #expect(probe.phasesAtRequest.last == .loaded(first))
        #expect(model.recentPhase == .loaded(second))
        await model.refresh()
        #expect(model.recentPhase == .empty)
    }

    @Test func cancelledLoadReturnsToIdleAndLoadsAgain() async {
        let tracks = [homeTrack(1)]
        let probe = HomeLoadProbe([.failure(.cancelled), .success(tracks)])
        let model = probe.makeModel()
        await model.loadIfNeeded()
        #expect(model.recentPhase == .idle)
        await model.loadIfNeeded()
        #expect(model.recentPhase == .loaded(tracks))
    }

    @Test func changingRepositoryReloads() async throws {
        let model = HomeModel()
        model.setRepository(MockMusicRepository(latency: .zero))
        await model.loadIfNeeded()
        #expect(model.recentPhase.hasResult)

        let second = MockMusicRepository(seed: 7, latency: .zero)
        model.setRepository(second)
        #expect(model.recentPhase == .idle)
        await model.loadIfNeeded()
        #expect(second.requestCount == 1)
        let expected = try await second.recentlyPlayed(limit: HomeModel.recentLimit)
        #expect(model.recentPhase == .loaded(expected))
    }

    // MARK: 主题推荐

    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return calendar
    }()

    private func day(_ day: Int, hour: Int = 9) -> Date {
        Self.calendar.date(from: DateComponents(year: 2026, month: 11, day: day, hour: hour))!
    }

    private func recommendation(active: String, on date: Date) -> String? {
        HomeThemeRecommendation.pick(from: BuiltInThemes.all, activeThemeID: active, on: date, calendar: Self.calendar)?.id
    }

    @Test(arguments: BuiltInThemes.all.map(\.id))
    func themeRecommendationNeverPicksActiveTheme(activeID: String) {
        for date in (1 ... 30).map({ day($0) }) {
            let pick = recommendation(active: activeID, on: date)
            #expect(pick != nil)
            #expect(pick != activeID)
        }
    }

    @Test func themeRecommendationRotatesByDate() {
        let active = BuiltInThemes.all[0].id
        // 同一天不同时刻推荐同一套。
        #expect(recommendation(active: active, on: day(13, hour: 0)) == recommendation(active: active, on: day(13, hour: 23)))

        // 连续几天依次轮到其余每一套（相邻两天不同），之后循环。
        let others = BuiltInThemes.all.count - 1
        let picks = (0 ... others).map { recommendation(active: active, on: day(13 + $0)) }
        #expect(Set(picks.prefix(others).compactMap { $0 }).count == others)
        #expect(picks[others] == picks[0])
        for index in 1 ..< picks.count {
            #expect(picks[index] != picks[index - 1])
        }
    }

    @Test func noThemeRecommendationWithoutOtherThemes() {
        let only = BuiltInThemes.all[0]
        #expect(HomeThemeRecommendation.pick(from: [only], activeThemeID: only.id, on: .now) == nil)
        #expect(HomeThemeRecommendation.pick(from: [], activeThemeID: only.id, on: .now) == nil)
    }

    // MARK: 截图钩子

    @Test func demoScreenHomeParses() {
        #expect(AppDemoScreen.parse("home") == .home)
    }
}
#endif
