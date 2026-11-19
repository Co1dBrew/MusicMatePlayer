#if DEBUG_PANEL
import Foundation
import MusicKit
import MusicMateCore
import Testing
@testable import MusicMate

// MARK: - 测试辅助

/// 手动推进的计时器：`advance(by:)` 按到期先后执行窗口内到期的任务（含执行期间新安排的）。
@MainActor
final class ManualPlayerScheduler: PlayerScheduler {
    private struct Item {
        let id: Int
        let due: Duration
        let action: @MainActor () -> Void
    }

    private var items: [Item] = []
    private var serial = 0
    private(set) var now: Duration = .zero

    /// 还没执行、也没取消的任务数。
    var pendingCount: Int { items.count }

    func schedule(after delay: Duration, _ action: @escaping @MainActor () -> Void) -> PlayerScheduledTask {
        serial += 1
        let id = serial
        items.append(Item(id: id, due: now + delay, action: action))
        return PlayerScheduledTask { [weak self] in
            self?.items.removeAll { $0.id == id }
        }
    }

    func advance(by duration: Duration) {
        let end = now + duration
        while let next = items.filter({ $0.due <= end }).min(by: { ($0.due, $0.id) < ($1.due, $1.id) }) {
            items.removeAll { $0.id == next.id }
            now = next.due
            next.action()
        }
        now = end
    }
}

/// 一套协调器与它的假依赖：关掉计时器的假引擎、零延迟的假仓库、临时目录存储、模拟的授权状态、手动计时器。
@MainActor
private final class Harness {
    let engine: MockPlaybackEngine
    let scheduler: ManualPlayerScheduler
    let log: AppLog
    let repository: MockMusicRepository
    let auth: MusicAuthService
    let store: JSONFileStore
    let player: PlayerCoordinator

    convenience init(auth state: MusicAuthService.SimulatedState = .authorizedSubscribed) {
        let auth = MusicAuthService(log: AppLog(), initialStatus: .notDetermined)
        auth.simulate(state)
        self.init(auth: auth)
    }

    /// 用给定的授权服务。没有模拟时开播会读真实授权状态，只适合只看可播性的用例。
    convenience init(auth: MusicAuthService) {
        let directory = URL.temporaryDirectory
            .appending(path: "PlayerCoordinatorTests/\(UUID().uuidString)", directoryHint: .isDirectory)
        self.init(
            repository: MockMusicRepository(latency: .zero),
            auth: auth,
            store: JSONFileStore(directory: directory)
        )
    }

    init(repository: MockMusicRepository, auth: MusicAuthService, store: JSONFileStore) {
        engine = MockPlaybackEngine(autoAdvance: false)
        scheduler = ManualPlayerScheduler()
        log = AppLog()
        self.repository = repository
        self.auth = auth
        self.store = store
        player = PlayerCoordinator(
            engine: engine,
            repository: repository,
            auth: auth,
            store: store,
            log: log,
            scheduler: scheduler
        )
    }

    /// 模拟重新启动 App：同一存储、仓库与授权状态，新的引擎与协调器。
    func relaunch() -> Harness {
        Harness(repository: repository, auth: auth, store: store)
    }

    /// 假仓库里能按 TrackRef 解析回来的资料库歌曲（时长至少 1 分钟）。
    func restorableSongs(_ count: Int) -> [TrackItem] {
        Array(repository.data.librarySongs.filter { $0.isPlayable && ($0.duration ?? 0) >= 60 }.prefix(count))
    }

    var savedSnapshot: QueueSnapshot? {
        store.load(QueueSnapshot.self, forKey: .queueSnapshot)
    }

    /// 播放与界面状态一致：显示播放中当且仅当引擎在播放。
    var isConsistent: Bool {
        player.status.isPlaying == (engine.state.status == .playing)
            && player.queue.map(\.entryID) == engine.state.entries.map(\.id)
    }

    /// 推进进度：引擎前进 `seconds` 秒，计时器走同样的时间。
    func play(for seconds: Int) {
        for _ in 0 ..< seconds * 2 {
            engine.advance(by: 0.5)
            scheduler.advance(by: .milliseconds(500))
        }
    }

    /// 按 100 ms 一步推进 `milliseconds`（引擎只在播放中前进）；每步之后把显示的进度交给 `sample`。
    func run(milliseconds: Int, sample: (TimeInterval) -> Void = { _ in }) {
        for _ in 0 ..< milliseconds / 100 {
            engine.advance(by: 0.1)
            scheduler.advance(by: .milliseconds(100))
            sample(player.position)
        }
    }

    /// 假引擎模拟真机设置进度的语义（SEEK2），与协调器共用手动计时器。默认各次设置交替 350 ms / 50 ms 才落地
    /// （可乱序完成），上一次被采用的设置后 250 ms 内的新设置被忽略；打开与真机引擎相同的串行化与合并。
    func simulateDeviceSeeks(
        latencies: [Duration] = [.milliseconds(350), .milliseconds(50)],
        throttle: Duration? = .milliseconds(250)
    ) {
        engine.simulateDeviceSeeks(scheduler: scheduler, latencies: latencies, throttle: throttle)
    }
}

private func catalogTrack(_ number: Int, duration: TimeInterval = 100) -> TrackItem {
    TrackItem(
        id: "t\(number)",
        ref: TrackRef(catalogId: "c\(number)")!,
        title: "Song \(number)",
        artistName: "Artist",
        duration: duration,
        source: .catalog
    )
}

private func libraryTrack(_ number: Int) -> TrackItem {
    TrackItem(
        id: "l\(number)",
        ref: TrackRef(libraryId: "l\(number)")!,
        title: "Library \(number)",
        artistName: "Artist",
        duration: 100,
        source: .library
    )
}

/// 等待条件成立（最多约 2 秒）。
@MainActor
private func waitUntil(_ condition: () -> Bool) async throws {
    for _ in 0 ..< 400 {
        if condition() { return }
        try await Task.sleep(for: .milliseconds(5))
    }
    Issue.record("等待的条件没有成立")
}

// MARK: - 测试

@MainActor
struct PlayerCoordinatorTests {
    /// 播放资料库歌曲到 `position` 秒（播放中）并保存快照。
    private func savedSession(count: Int = 3, startAt: Int = 1, position: TimeInterval) async throws -> (Harness, [TrackItem]) {
        let session = Harness()
        let songs = session.restorableSongs(count)
        try #require(songs.count == count)
        await session.player.play(songs, startAt: startAt)
        session.player.seek(to: position)
        try #require(session.player.status == .playing)
        session.player.persistNow()
        return (session, songs)
    }

    // MARK: 播放与状态同步

    @Test func playMakesQueueNowPlayingAndStatusConsistent() async {
        let harness = Harness()
        let tracks = (1 ... 3).map { catalogTrack($0) }
        await harness.player.play(tracks, startAt: 1)

        #expect(harness.player.status == .playing)
        #expect(harness.engine.state.status == .playing)
        #expect(harness.player.queue.map(\.track) == tracks)
        #expect(harness.player.currentIndex == 1)
        #expect(harness.player.nowPlaying == tracks[1])
        #expect(harness.player.duration == 100)
        #expect(harness.player.position == 0)
        #expect(harness.player.lastError == nil)
        #expect(harness.player.isTrackingProgress)
        #expect(harness.isConsistent)
    }

    @Test func remoteCommandsAndAutoAdvanceStayInSync() async {
        let harness = Harness()
        let tracks = (1 ... 3).map { catalogTrack($0) }
        await harness.player.play(tracks)

        // 锁屏 / 控制中心暂停
        harness.engine.simulateRemoteCommand(.pause)
        #expect(harness.player.status == .paused)
        #expect(!harness.player.isTrackingProgress)
        #expect(harness.isConsistent)

        // 下一首（暂停中切歌仍是暂停）
        harness.engine.simulateRemoteCommand(.next)
        #expect(harness.player.nowPlaying == tracks[1])
        #expect(harness.player.currentIndex == 1)
        #expect(harness.player.status == .paused)

        harness.engine.simulateRemoteCommand(.play)
        #expect(harness.player.status == .playing)
        #expect(harness.player.isTrackingProgress)
        #expect(harness.isConsistent)

        // 播完自动下一首
        harness.play(for: 100)
        #expect(harness.player.nowPlaying == tracks[2])
        #expect(harness.player.status == .playing)

        harness.engine.simulateRemoteCommand(.togglePlayPause)
        #expect(harness.player.status == .paused)
        harness.engine.simulateRemoteCommand(.previous)
        #expect(harness.player.nowPlaying == tracks[1])
        #expect(harness.isConsistent)
    }

    @Test func interruptionsAndRouteChangesNeverShowPlayingWhilePaused() async {
        let harness = Harness()
        await harness.player.play([catalogTrack(1), catalogTrack(2)])

        harness.engine.simulateInterruption(began: true)
        #expect(harness.player.status == .interrupted)
        #expect(!harness.player.isTrackingProgress)
        // 打断结束、系统不建议恢复：保持暂停
        harness.engine.simulateInterruption(began: false)
        #expect(harness.engine.state.status == .paused)
        #expect(harness.player.status == .paused)
        #expect(harness.isConsistent)

        await harness.player.togglePlayPause()
        #expect(harness.player.status == .playing)
        harness.engine.simulateInterruption(began: true)
        harness.engine.simulateInterruption(began: false, shouldResume: true)
        #expect(harness.player.status == .playing)
        #expect(harness.player.isTrackingProgress)
        #expect(harness.isConsistent)

        // 拔耳机 / 蓝牙断开
        harness.engine.simulateRouteDisconnect()
        #expect(harness.engine.state.status == .paused)
        #expect(harness.player.status == .paused)
        #expect(!harness.player.isTrackingProgress)
        #expect(harness.isConsistent)
    }

    @Test func progressRefreshesEveryHalfSecondOnlyWhilePlaying() async {
        let harness = Harness()
        await harness.player.play([catalogTrack(1)])
        harness.engine.advance(by: 1.5)
        #expect(harness.player.position == 0)
        harness.scheduler.advance(by: .milliseconds(500))
        #expect(harness.player.position == 1.5)

        await harness.player.togglePlayPause()
        #expect(harness.player.status == .paused)
        #expect(!harness.player.isTrackingProgress)
        #expect(harness.player.position == 1.5)
    }

    @Test func repeatedPlaysKeepASingleStateAndTimer() async {
        let harness = Harness()
        for round in 1 ... 3 {
            let tracks = (1 ... round + 1).map { catalogTrack(round * 10 + $0) }
            await harness.player.play(tracks)
            #expect(harness.player.queue.map(\.track) == tracks)
            #expect(harness.player.nowPlaying == tracks[0])
            #expect(harness.player.status == .playing)
            #expect(harness.isConsistent)
        }
        // 只有一个进度计时和一个去抖保存
        #expect(harness.scheduler.pendingCount == 2)
        harness.play(for: 1)
        #expect(harness.player.position == 1)
    }

    @Test func newerPlaySupersedesOneStillLoading() async throws {
        let harness = Harness()
        harness.engine.resolveDelay = .milliseconds(50)
        let first = Task { await harness.player.play([catalogTrack(1)]) }
        try await waitUntil { harness.player.status == .loading }
        await harness.player.play([catalogTrack(2)])
        await first.value

        #expect(harness.player.queue.map(\.track) == [catalogTrack(2)])
        #expect(harness.player.status == .playing)
        #expect(harness.player.lastError == nil)
        #expect(harness.isConsistent)
    }

    @Test func pauseWhileLoadingCancelsTheStart() async throws {
        let harness = Harness()
        harness.engine.resolveDelay = .milliseconds(30)
        let start = Task { await harness.player.play([catalogTrack(1), catalogTrack(2)]) }
        try await waitUntil { harness.player.status == .loading }
        await harness.player.togglePlayPause()
        await start.value

        #expect(harness.engine.state.status != .playing)
        #expect(harness.player.status == .paused)
        #expect(harness.player.queue.count == 2)
        #expect(harness.isConsistent)
    }

    @Test func skipToPreviousRestartsAfterThreeSeconds() async {
        let harness = Harness()
        let tracks = (1 ... 3).map { catalogTrack($0) }
        await harness.player.play(tracks, startAt: 1)

        harness.engine.advance(by: 5)
        await harness.player.skipToPrevious()
        #expect(harness.player.nowPlaying == tracks[1])
        #expect(harness.engine.playbackTime == 0)
        #expect(harness.player.position == 0)

        harness.engine.advance(by: 2)
        await harness.player.skipToPrevious()
        #expect(harness.player.nowPlaying == tracks[0])
        #expect(harness.player.status == .playing)

        await harness.player.skipToNext()
        #expect(harness.player.nowPlaying == tracks[1])
        #expect(harness.isConsistent)
    }

    @Test func seekClampsToTrackLength() async {
        let harness = Harness()
        await harness.player.play([catalogTrack(1, duration: 100)])
        harness.player.seek(to: 30)
        #expect(harness.player.position == 30)
        #expect(harness.engine.playbackTime == 30)
        harness.player.seek(to: 500)
        #expect(harness.player.position == 100)
        harness.player.seek(to: -5)
        #expect(harness.player.position == 0)
    }

    @Test func shuffleAndRepeatFollowTheEngine() async {
        let harness = Harness()
        let tracks = (1 ... 5).map { catalogTrack($0) }
        await harness.player.play(tracks, startAt: 2)

        harness.player.cycleRepeat()
        #expect(harness.player.repeatMode == .all)
        #expect(harness.engine.state.repeatMode == .all)
        harness.player.cycleRepeat()
        #expect(harness.player.repeatMode == .one)
        harness.player.cycleRepeat()
        #expect(harness.player.repeatMode == .off)

        harness.player.toggleShuffle()
        #expect(harness.player.shuffle)
        #expect(harness.engine.state.shuffle)
        #expect(harness.player.nowPlaying == tracks[2])
        #expect(Set(harness.player.queue.map(\.track.id)) == Set(tracks.map(\.id)))
        #expect(harness.isConsistent)
        harness.player.toggleShuffle()
        #expect(!harness.player.shuffle)
        #expect(harness.player.queue.map(\.track) == tracks)
    }

    @Test func queueEditsGoThroughTheEngine() async {
        let harness = Harness()
        let tracks = (1 ... 3).map { catalogTrack($0) }

        // 队列为空时"稍后播放"只建立队列，不开播
        await harness.player.addToQueue([tracks[0]])
        #expect(harness.player.queue.map(\.track) == [tracks[0]])
        #expect(harness.player.status == .paused)
        #expect(harness.engine.state.status != .playing)

        await harness.player.addToQueue([tracks[2]])
        await harness.player.playNext([tracks[1]])
        #expect(harness.player.queue.map(\.track) == tracks)

        // 当前曲目不能移除
        harness.player.removeFromQueue(harness.player.queue[0])
        #expect(harness.player.queue.count == 3)
        harness.player.removeFromQueue(harness.player.queue[1])
        #expect(harness.player.queue.map(\.track) == [tracks[0], tracks[2]])

        await harness.player.addToQueue([catalogTrack(4), catalogTrack(5)])
        // [1, 3, 4, 5]：把 5 移到 3 前面
        harness.player.moveQueue(from: IndexSet(integer: 3), to: 1)
        #expect(harness.player.queue.map(\.track.id) == ["t1", "t5", "t3", "t4"])
        // 多项一起移动：1 和 3 移到最后
        harness.player.moveQueue(from: IndexSet([0, 2]), to: 4)
        #expect(harness.player.queue.map(\.track.id) == ["t5", "t4", "t1", "t3"])
        #expect(harness.player.nowPlaying?.id == "t1")
        #expect(harness.isConsistent)

        // 不可播放的曲目不进队列
        var unplayable = catalogTrack(9)
        unplayable.isPlayable = false
        await harness.player.addToQueue([unplayable])
        #expect(harness.player.lastError == .notPlayable)
        #expect(harness.player.queue.count == 4)
    }

    @Test func unregisteredEngineEntriesBecomeSongsByTheirOwnID() async throws {
        let harness = Harness()
        // 引擎里已有协调器没登记过的条目（例如系统改动产生的），引擎报了歌曲 id：按这个 id 当作能收藏、能记收听日志的歌，
        // 显示信息取自条目（F3：原来当成“电台推送”的占位，不能收藏）。trackID 为 nil 的电台条目仍是占位（见电台的测试）。
        let foreign = MockPlaybackEngine(autoAdvance: false)
        try await foreign.setQueue([catalogTrack(7)], startAt: 0, position: 0)
        let player = PlayerCoordinator(
            engine: foreign,
            repository: harness.repository,
            auth: harness.auth,
            store: harness.store,
            log: harness.log,
            scheduler: harness.scheduler
        )

        let item = try #require(player.queue.first)
        #expect(item.track.title == "Song 7")
        #expect(item.track.artistName == "Artist")
        #expect(item.track.id == "t7")
        #expect(item.track.ref == TrackRef(catalogId: "t7"))
        #expect(!item.track.isPlaybackPlaceholder)
        #expect(LocalPlaylistStore.canSave(item.track))
        #expect(player.nowPlaying?.title == "Song 7")
        #expect(player.status == .paused)

        // 是真正的歌：写入快照（冷启动按 id 解析恢复）
        player.persistNow()
        #expect(harness.store.load(QueueSnapshot.self, forKey: .queueSnapshot)?.entries.map(\.title) == ["Song 7"])
        // 仍可继续播放（没登记过的曲目只检查授权）
        await player.togglePlayPause()
        #expect(player.status == .playing)
    }

    // MARK: 可播性与错误

    @Test func nonSubscriberCanPlayLibraryButNotCatalog() async {
        let harness = Harness(auth: .authorizedNotSubscribed)
        let catalog = catalogTrack(1)
        let library = libraryTrack(1)
        #expect(harness.player.playability(of: catalog) == .requiresSubscription)
        #expect(harness.player.playability(of: library) == .playable)

        await harness.player.play([catalog])
        #expect(harness.player.status == .failed(.subscriptionRequired))
        #expect(harness.player.lastError == .subscriptionRequired)
        #expect(harness.player.lastError?.recoveryAction == .showSubscriptionOffer)
        #expect(harness.engine.state.entries.isEmpty)
        #expect(harness.engine.state.status != .playing)

        // 混合列表：只播资料库里的
        await harness.player.play([catalog, library, catalogTrack(2), libraryTrack(2)], startAt: 1)
        #expect(harness.player.status == .playing)
        #expect(harness.player.queue.map(\.track) == [library, libraryTrack(2)])
        #expect(harness.player.nowPlaying == library)
        #expect(harness.player.lastError == nil)

        await harness.player.addToQueue([catalogTrack(3)])
        #expect(harness.player.lastError == .subscriptionRequired)
        #expect(harness.player.queue.count == 2)
        #expect(harness.player.status == .playing)
    }

    @Test func undeterminedSubscriptionDoesNotLockCatalog() {
        let station = testStation()
        // 已授权、订阅还没读到（刚启动）：不走模拟，只看可播性。
        let starting = Harness(auth: MusicAuthService(log: AppLog(), initialStatus: .authorized))
        #expect(starting.auth.subscription == .unknown)
        // 订阅未知 / 读取失败（如离线）时曲库曲目与电台不判为需要订阅；已确定的有 / 无订阅照旧；资料库条目都可播。
        let cases: [(Harness, Playability)] = [
            (starting, .playable),
            (Harness(auth: .authorizedSubscriptionUnavailable), .playable),
            (Harness(auth: .authorizedSubscribed), .playable),
            (Harness(auth: .authorizedNotSubscribed), .requiresSubscription),
        ]
        for (harness, expected) in cases {
            let state = harness.auth.subscription.logName
            #expect(harness.player.playability(of: catalogTrack(1)) == expected, "\(state)")
            #expect(harness.player.playability(of: station) == expected, "\(state)")
            #expect(harness.player.playability(of: libraryTrack(1)) == .playable, "\(state)")
        }
    }

    @Test func undeterminedSubscriptionDefersToPlaybackErrors() async {
        // 订阅读取失败（如离线）时点曲库曲目照常交给引擎：引擎报没有订阅 → subscriptionRequired（订阅页），
        // 报网络错误 → network（重试），能播就播。
        let harness = Harness(auth: .authorizedSubscriptionUnavailable)
        harness.engine.failNextSetQueue(with: .subscriptionRequired)
        await harness.player.play([catalogTrack(1)])
        #expect(harness.player.status == .failed(.subscriptionRequired))
        #expect(harness.player.lastError?.recoveryAction == .showSubscriptionOffer)

        harness.engine.failNextSetQueue(with: .network)
        await harness.player.play([catalogTrack(2)])
        #expect(harness.player.status == .failed(.network))
        #expect(harness.player.lastError?.recoveryAction == .retry)

        await harness.player.play([catalogTrack(3), libraryTrack(1)])
        #expect(harness.player.status == .playing)
        #expect(harness.player.queue.map(\.track) == [catalogTrack(3), libraryTrack(1)])
        #expect(harness.player.lastError == nil)
    }

    @Test func unauthorizedAndUnplayableTracksFail() async {
        let denied = Harness(auth: .denied)
        #expect(denied.player.playability(of: libraryTrack(1)) == .unavailable)
        await denied.player.play([libraryTrack(1)])
        #expect(denied.player.status == .failed(.notAuthorized))
        #expect(denied.player.lastError?.recoveryAction == .openSettings)
        #expect(denied.engine.state.entries.isEmpty)

        let harness = Harness()
        var unplayable = catalogTrack(1)
        unplayable.isPlayable = false
        #expect(harness.player.playability(of: unplayable) == .unavailable)
        await harness.player.play([unplayable, catalogTrack(2)])
        #expect(harness.player.status == .failed(.notPlayable))
        #expect(harness.player.lastError?.recoveryAction == PlayerError.RecoveryAction.none)
    }

    @Test func emptyQueueFailsWithQueueEmpty() async {
        let harness = Harness()
        await harness.player.play([])
        #expect(harness.player.status == .failed(.queueEmpty))
        #expect(harness.player.lastError == .queueEmpty)
        #expect(harness.player.lastError?.recoveryAction == PlayerError.RecoveryAction.none)

        harness.player.clearError()
        #expect(harness.player.status == .idle)
        #expect(harness.player.lastError == nil)

        await harness.player.togglePlayPause()
        #expect(harness.player.lastError == .queueEmpty)
    }

    @Test func injectedPlaybackFailureShowsFailedAndRetryRecovers() async {
        let harness = Harness()
        let tracks = [catalogTrack(1), catalogTrack(2)]
        harness.engine.failNextPlay(with: .network)
        await harness.player.play(tracks)
        #expect(harness.player.status == .failed(.network))
        #expect(harness.player.lastError?.recoveryAction == .retry)
        #expect(harness.engine.state.status == .paused)
        #expect(harness.player.queue.map(\.track) == tracks)

        await harness.player.retry()
        #expect(harness.player.status == .playing)
        #expect(harness.player.lastError == nil)
        #expect(harness.isConsistent)

        // 新队列建立失败：旧队列继续播放，只提示错误
        harness.engine.failNextSetQueue(with: .network)
        await harness.player.play([catalogTrack(3)])
        #expect(harness.player.lastError == .network)
        #expect(harness.player.status == .playing)
        #expect(harness.player.queue.map(\.track) == tracks)
    }

    // MARK: 持久化

    @Test func persistsAfterDebounceAndEveryTenSecondsWhilePlaying() async throws {
        let harness = Harness()
        let tracks = (1 ... 3).map { catalogTrack($0) }
        await harness.player.play(tracks, startAt: 2)

        // 队列变化后去抖 1 s 保存
        harness.engine.advance(by: 0.9)
        harness.scheduler.advance(by: .milliseconds(900))
        #expect(!harness.store.exists(forKey: .queueSnapshot))
        harness.engine.advance(by: 0.1)
        harness.scheduler.advance(by: .milliseconds(100))
        let saved = try #require(harness.savedSnapshot)
        #expect(saved.entries.map(\.title) == tracks.map(\.title))
        #expect(saved.entries.map(\.ref) == tracks.map(\.ref))
        #expect(saved.currentIndex == 2)
        #expect(saved.positionSeconds == 1)

        // 播放中每 10 s 保存一次（从开播算起）
        try harness.store.remove(forKey: .queueSnapshot)
        harness.play(for: 8)
        #expect(!harness.store.exists(forKey: .queueSnapshot))
        harness.play(for: 1)
        let periodic = try #require(harness.savedSnapshot)
        #expect(periodic.positionSeconds == 10)

        // 暂停后保存暂停时的进度
        try harness.store.remove(forKey: .queueSnapshot)
        await harness.player.togglePlayPause()
        harness.scheduler.advance(by: .seconds(1))
        let paused = try #require(harness.savedSnapshot)
        #expect(paused.positionSeconds == 10)
        #expect(paused.currentIndex == 2)
    }

    @Test func coldStartRestoresQueuePausedAtSavedPosition() async throws {
        let first = Harness()
        let songs = first.restorableSongs(3)
        try #require(songs.count == 3)
        await first.player.play(songs, startAt: 1)
        first.play(for: 42)
        #expect(first.player.position == 42)
        first.player.persistNow()

        let second = first.relaunch()
        #expect(second.player.queue.isEmpty)
        second.player.restoreFromSnapshot()

        // 立即用快照里的显示信息填好
        #expect(second.player.queue.map(\.track.title) == songs.map(\.title))
        #expect(second.player.nowPlaying?.title == songs[1].title)
        #expect(second.player.currentIndex == 1)
        #expect(second.player.position == 42)
        #expect(second.player.status == .paused)
        #expect(second.player.isRestoredSnapshot)
        #expect(second.engine.state.entries.isEmpty)

        // 后台解析后交给引擎：只准备，不播放
        let preparation = try #require(second.player.restorePreparation)
        try await preparation.value
        #expect(second.engine.state.entries.map(\.trackID) == songs.map(\.id))
        #expect(second.engine.state.status == .paused)
        #expect(second.engine.playbackTime == 42)
        #expect(second.player.nowPlaying == songs[1])
        #expect(second.player.position == 42)
        #expect(second.player.status == .paused)
        #expect(second.player.isRestoredSnapshot)
        #expect(second.isConsistent)

        // 不会自己开播
        second.scheduler.advance(by: .seconds(30))
        #expect(second.engine.state.status == .paused)
        #expect(!second.player.isTrackingProgress)
    }

    @Test func playAfterRestoreContinuesFromSavedPosition() async throws {
        let (first, songs) = try await savedSession(position: 42)
        let second = first.relaunch()
        second.player.restoreFromSnapshot()
        _ = await second.player.restorePreparation?.result

        await second.player.togglePlayPause()
        #expect(second.player.status == .playing)
        #expect(second.engine.state.status == .playing)
        #expect(second.engine.playbackTime == 42)
        #expect(second.player.nowPlaying == songs[1])
        #expect(!second.player.isRestoredSnapshot)

        second.play(for: 1)
        #expect(second.player.position == 43)
    }

    @Test func restoreKeepsDisplayWhenResolveFailsAndRetriesOnPlay() async throws {
        let (first, songs) = try await savedSession(position: 30)
        let second = first.relaunch()
        second.repository.failNextRequest(with: .network)
        second.player.restoreFromSnapshot()
        let preparation = try #require(second.player.restorePreparation)
        await #expect(throws: PlayerError.network) { try await preparation.value }

        #expect(second.player.queue.map(\.track.title) == songs.map(\.title))
        #expect(second.player.nowPlaying?.title == songs[1].title)
        #expect(second.player.status == .paused)
        #expect(second.player.lastError == nil)
        #expect(second.engine.state.entries.isEmpty)

        // 用户点播放：重新解析后从原进度播放
        await second.player.togglePlayPause()
        #expect(second.player.status == .playing)
        #expect(second.player.nowPlaying == songs[1])
        #expect(second.engine.playbackTime == 30)
    }

    @Test func restoreWithoutAuthorizationKeepsDisplayAndPointsToSettings() async throws {
        let (first, songs) = try await savedSession(position: 10)
        let second = first.relaunch()
        second.auth.simulate(.denied)
        second.player.restoreFromSnapshot()
        let preparation = try #require(second.player.restorePreparation)
        await #expect(throws: PlayerError.notAuthorized) { try await preparation.value }
        #expect(second.player.queue.count == songs.count)
        #expect(second.player.status == .paused)

        await second.player.togglePlayPause()
        #expect(second.player.status == .failed(.notAuthorized))
        #expect(second.player.lastError?.recoveryAction == .openSettings)
        #expect(second.engine.state.entries.isEmpty)
        #expect(second.engine.state.status != .playing)
    }

    @Test func editsBeforeRestoreIsPreparedApplyToTheRestoredQueue() async throws {
        let (first, songs) = try await savedSession(count: 4, startAt: 1, position: 20)
        let second = first.relaunch()
        // 先让准备失败，停在待恢复状态
        second.auth.simulate(.denied)
        second.player.restoreFromSnapshot()
        _ = await second.player.restorePreparation?.result
        second.auth.simulate(.authorizedSubscribed)

        second.player.seek(to: 7)
        #expect(second.player.position == 7)
        #expect(!second.player.isRestoredSnapshot)
        await second.player.skipToNext()
        #expect(second.player.nowPlaying?.title == songs[2].title)
        #expect(second.player.position == 0)

        second.player.removeFromQueue(second.player.queue[3])
        #expect(second.player.queue.count == 3)
        // songs[0] 移到最后
        second.player.moveQueue(from: IndexSet(integer: 0), to: 3)
        #expect(second.player.queue.map(\.track.title) == [songs[1], songs[2], songs[0]].map(\.title))
        #expect(second.player.currentIndex == 1)
        await second.player.addToQueue([songs[3]])
        #expect(second.player.queue.count == 4)
        #expect(second.engine.state.entries.isEmpty)

        await second.player.togglePlayPause()
        #expect(second.player.status == .playing)
        #expect(second.engine.state.entries.map(\.trackID) == [songs[1], songs[2], songs[0], songs[3]].map(\.id))
        #expect(second.player.nowPlaying == songs[2])
        #expect(second.isConsistent)
    }

    // MARK: 队列里点歌（FR-PL-02）

    @Test func playEntryJumpsToTheTappedEntryAndPlays() async {
        let harness = Harness()
        let tracks = (1 ... 4).map { catalogTrack($0) }
        await harness.player.play(tracks)
        let ids = harness.player.queue.map(\.entryID)
        // 暂停时点歌也直接播放
        await harness.player.togglePlayPause()
        #expect(harness.player.status == .paused)

        await harness.player.playEntry(id: ids[2])
        #expect(harness.player.nowPlaying == tracks[2])
        #expect(harness.player.currentIndex == 2)
        #expect(harness.player.status == .playing)
        #expect(harness.player.position == 0)
        #expect(harness.player.queue.map(\.entryID) == ids)
        #expect(harness.isConsistent)

        // 跳到最后一首
        await harness.player.playEntry(id: ids[3])
        #expect(harness.player.nowPlaying == tracks[3])
        #expect(harness.player.currentIndex == 3)
        #expect(harness.player.status == .playing)

        // 点“正在播放”那一行：不做事（不回到开头）
        harness.play(for: 5)
        await harness.player.playEntry(id: ids[3])
        #expect(harness.player.position == 5)
        #expect(harness.player.nowPlaying == tracks[3])

        // 条目已不在队列里：不做事、不报错
        await harness.player.playEntry(id: "missing")
        #expect(harness.player.nowPlaying == tracks[3])
        #expect(harness.player.lastError == nil)
        #expect(harness.isConsistent)
    }

    @Test func playEntryKeepsQueueEditingIntact() async {
        let harness = Harness()
        let tracks = (1 ... 5).map { catalogTrack($0) }
        await harness.player.play(tracks)
        // 先把第 5 首拖到“接下来”的最前面再点它：播放拖过去的那首，顺序不变
        harness.player.moveQueue(from: IndexSet(integer: 4), to: 1)
        let ids = harness.player.queue.map(\.entryID)
        #expect(harness.player.queue.map(\.track) == [tracks[0], tracks[4], tracks[1], tracks[2], tracks[3]])
        await harness.player.playEntry(id: ids[1])
        #expect(harness.player.nowPlaying == tracks[4])
        #expect(harness.player.queue.map(\.entryID) == ids)

        // 跳转后照常删除、排序
        harness.player.removeFromQueue(harness.player.queue[0])
        #expect(harness.player.queue.map(\.track) == [tracks[4], tracks[1], tracks[2], tracks[3]])
        #expect(harness.player.currentIndex == 0)
        harness.player.moveQueue(from: IndexSet(integer: 3), to: 1)
        #expect(harness.player.queue.map(\.track) == [tracks[4], tracks[3], tracks[1], tracks[2]])
        #expect(harness.player.nowPlaying == tracks[4])
        #expect(harness.player.status == .playing)
        #expect(harness.isConsistent)
    }

    @Test func playEntryOnRestoredQueueHandsItToTheEngineFromThatEntry() async throws {
        let (first, songs) = try await savedSession(count: 4, startAt: 1, position: 20)
        let second = first.relaunch()
        // 先让准备失败，停在待恢复状态（还没交给引擎）
        second.auth.simulate(.denied)
        second.player.restoreFromSnapshot()
        _ = await second.player.restorePreparation?.result
        second.auth.simulate(.authorizedSubscribed)
        let log = ActivityLog()
        second.player.onPlaybackActivity = { log.items.append($0) }

        // 点当前行：不做事，仍是“上次播放”
        await second.player.playEntry(id: second.player.queue[1].entryID)
        #expect(second.player.isRestoredSnapshot)
        #expect(second.player.position == 20)
        #expect(second.engine.state.entries.isEmpty)

        // 点“接下来”的最后一首：从它的开头交给引擎播放
        await second.player.playEntry(id: second.player.queue[3].entryID)
        #expect(second.player.status == .playing)
        #expect(second.player.nowPlaying == songs[3])
        #expect(second.player.position == 0)
        #expect(second.engine.state.entries.map(\.trackID) == songs.map(\.id))
        #expect(!second.player.isRestoredSnapshot)
        #expect(second.isConsistent)
        // 冷启动恢复的队列之前没在播：只发出新条目的 started
        #expect(log.items.count == 1)
        if case let .started(track, _)? = log.items.first {
            #expect(track == songs[3])
        } else {
            Issue.record("应发出 started")
        }
    }

    @Test func doesNotDeleteSavedSnapshotBeforeTakingOver() async throws {
        let (first, _) = try await savedSession(position: 5)
        let second = first.relaunch()
        // 恢复之前（例如启动早期就进入后台）不删除上次的快照
        second.player.persistNow()
        #expect(second.store.exists(forKey: .queueSnapshot))

        // 调试面板换引擎：清空队列并删除快照
        second.player.restoreFromSnapshot()
        second.player.replaceEngine(MockPlaybackEngine(autoAdvance: false))
        #expect(second.player.queue.isEmpty)
        #expect(second.player.status == .idle)
        #expect(!second.player.isRestoredSnapshot)
        #expect(!second.store.exists(forKey: .queueSnapshot))
    }

    @Test func replaceEngineStopsTheOldEngine() async {
        let harness = Harness()
        await harness.player.play([catalogTrack(1)])
        let newEngine = MockPlaybackEngine(autoAdvance: false)
        harness.player.replaceEngine(newEngine)
        #expect(harness.engine.state.status == .paused)
        #expect(harness.player.queue.isEmpty)
        #expect(harness.player.status == .idle)
        #expect(!harness.player.isTrackingProgress)

        // 旧引擎的变化不再影响协调器
        harness.engine.simulateRemoteCommand(.play)
        #expect(harness.player.status == .idle)
        await harness.player.play([catalogTrack(2)])
        #expect(newEngine.state.status == .playing)
        #expect(harness.player.status == .playing)
    }

    @Test func environmentOwnsOneIdlePlayer() {
        let environment = AppEnvironment.preview()
        #expect(environment.player.status == .idle)
        #expect(environment.player.queue.isEmpty)
        #expect(environment.player.nowPlaying == nil)
    }
}

// MARK: - 电台（1.2，FR-REC-02）

private func testStation(_ id: String = "ra.test", playable: Bool = true) -> StationItem {
    StationItem(id: id, name: "测试电台", artwork: .placeholder(seed: id), isPlayable: playable)
}

@MainActor
private final class ActivityLog {
    var items: [PlaybackActivity] = []
}

@MainActor
struct PlayerCoordinatorStationTests {
    @Test func playStationShowsStationQueueAndKeepsGoing() async throws {
        let harness = Harness()
        let station = testStation()
        await harness.player.play(station: station)

        #expect(harness.player.status == .playing)
        #expect(harness.player.currentStation == station)
        #expect(harness.engine.state.station == station)
        #expect(harness.player.lastError == nil)
        #expect(harness.isConsistent)
        let first = try #require(harness.player.nowPlaying)
        #expect(first.id.hasPrefix(PlayerCoordinator.unknownTrackPrefix))
        #expect(harness.player.currentIndex == 0)
        #expect(harness.player.queue.count == 1 + MockPlaybackEngine.stationLookahead)

        // 下一首：换到电台推送的下一条，后面仍有条目
        await harness.player.skipToNext()
        let second = try #require(harness.player.nowPlaying)
        #expect(second != first)
        #expect(harness.player.status == .playing)
        #expect(harness.player.currentIndex == 1)
        #expect(harness.player.queue.count == 2 + MockPlaybackEngine.stationLookahead)
        #expect(harness.player.currentStation == station)

        // 播完一首自动接下一首，电台不会停
        harness.play(for: 181)
        #expect(harness.player.status == .playing)
        #expect(harness.player.nowPlaying != second)
        #expect(harness.player.currentStation == station)
        #expect(harness.isConsistent)
    }

    @Test func playEntryIsIgnoredDuringStation() async throws {
        let harness = Harness()
        await harness.player.play(station: testStation())
        let first = try #require(harness.player.nowPlaying)
        let ids = harness.player.queue.map(\.entryID)
        await harness.player.playEntry(id: ids[2])
        #expect(harness.player.nowPlaying == first)
        #expect(harness.player.currentIndex == 0)
        #expect(harness.player.queue.map(\.entryID) == ids)
        #expect(harness.player.lastError == nil)
        #expect(!QueueEditingPolicy(station: harness.player.currentStation).allows(.jump))
    }

    @Test func stationDiscardsSnapshotAndListsPersistAgain() async throws {
        let harness = Harness()
        let songs = harness.restorableSongs(3)
        try #require(songs.count == 3)
        await harness.player.play(songs)
        harness.player.persistNow()
        try #require(harness.savedSnapshot != nil)

        // 换成电台队列时立即删除快照
        await harness.player.play(station: testStation())
        #expect(harness.player.currentStation != nil)
        #expect(!harness.store.exists(forKey: .queueSnapshot))

        // 电台期间不写快照：去抖、每 10 s、切歌、暂停、进入后台都不写
        harness.play(for: 12)
        await harness.player.skipToNext()
        await harness.player.togglePlayPause()
        #expect(harness.player.status == .paused)
        harness.scheduler.advance(by: .seconds(2))
        harness.player.persistNow()
        #expect(!harness.store.exists(forKey: .queueSnapshot))

        // 冷启动：没有可恢复的队列
        let relaunched = harness.relaunch()
        relaunched.player.restoreFromSnapshot()
        #expect(relaunched.player.queue.isEmpty)
        #expect(relaunched.player.status == .idle)
        #expect(relaunched.player.currentStation == nil)

        // 之后播普通列表：currentStation 归 nil，照常保存
        await harness.player.play(songs, startAt: 1)
        #expect(harness.player.currentStation == nil)
        #expect(harness.engine.state.station == nil)
        #expect(harness.player.queue.map(\.track) == songs)
        harness.scheduler.advance(by: .seconds(1))
        let saved = try #require(harness.savedSnapshot)
        #expect(saved.entries.map(\.ref) == songs.map(\.ref))
        #expect(saved.currentIndex == 1)
    }

    @Test func stationNeedsAuthorizationSubscriptionAndPlayableStation() async {
        let station = testStation()
        let notSubscribed = Harness(auth: .authorizedNotSubscribed)
        #expect(notSubscribed.player.playability(of: station) == .requiresSubscription)
        await notSubscribed.player.play(station: station)
        #expect(notSubscribed.player.status == .failed(.subscriptionRequired))
        #expect(notSubscribed.player.lastError?.recoveryAction == .showSubscriptionOffer)
        #expect(notSubscribed.player.currentStation == nil)
        #expect(notSubscribed.engine.state.entries.isEmpty)

        let denied = Harness(auth: .denied)
        #expect(denied.player.playability(of: station) == .unavailable)
        await denied.player.play(station: station)
        #expect(denied.player.lastError == .notAuthorized)
        #expect(denied.player.lastError?.recoveryAction == .openSettings)

        let subscribed = Harness()
        let unplayable = testStation("ra.unplayable", playable: false)
        #expect(subscribed.player.playability(of: station) == .playable)
        #expect(subscribed.player.playability(of: unplayable) == .unavailable)
        await subscribed.player.play(station: unplayable)
        #expect(subscribed.player.lastError == .notPlayable)
        #expect(subscribed.player.currentStation == nil)
        #expect(subscribed.engine.state.entries.isEmpty)
    }

    @Test func stationFailureCarriesStationForCopyAndClearsWithError() async {
        let station = testStation()
        let harness = Harness(auth: .authorizedNotSubscribed)
        await harness.player.play(station: station)
        #expect(harness.player.lastError == .subscriptionRequired)
        #expect(harness.player.lastErrorStation == station)
        let message = PlayerErrorMessage(error: .subscriptionRequired, station: harness.player.lastErrorStation)
        #expect(message.title == "播放电台需要 Apple Music 订阅")
        #expect(message.recoveryAction == .showSubscriptionOffer)

        // 重试仍是电台：照样带上电台
        await harness.player.retry()
        #expect(harness.player.lastErrorStation == station)

        // 关掉提示：一起清空
        harness.player.clearError()
        #expect(harness.player.lastErrorStation == nil)

        // 歌曲需要订阅：不带电台，文案是歌曲的
        await harness.player.play([catalogTrack(1)])
        #expect(harness.player.lastError == .subscriptionRequired)
        #expect(harness.player.lastErrorStation == nil)
        #expect(PlayerErrorMessage(error: .subscriptionRequired, station: harness.player.lastErrorStation).title
            == PlayerError.subscriptionRequired.errorDescription)

        // 电台失败后再插入曲目失败：插入的错误不沿用电台
        await harness.player.play(station: station)
        #expect(harness.player.lastErrorStation == station)
        await harness.player.addToQueue([catalogTrack(2)])
        #expect(harness.player.lastError == .subscriptionRequired)
        #expect(harness.player.lastErrorStation == nil)
    }

    @Test func playNextAndAddToQueueAreRejectedDuringStation() async {
        let harness = Harness()
        await harness.player.play(station: testStation())
        let entries = harness.player.queue.map(\.entryID)

        await harness.player.playNext([catalogTrack(1)])
        #expect(harness.player.lastError == .stationQueueNotEditable)
        #expect(harness.player.lastError?.errorDescription?.contains("电台") == true)
        #expect(harness.player.lastError?.recoveryAction == PlayerError.RecoveryAction.none)
        #expect(harness.player.queue.map(\.entryID) == entries)
        #expect(harness.player.status == .playing)

        harness.player.clearError()
        await harness.player.addToQueue([catalogTrack(2)])
        #expect(harness.player.lastError == .stationQueueNotEditable)
        #expect(harness.player.queue.map(\.entryID) == entries)
        #expect(harness.engine.state.entries.map(\.id) == entries)

        // 换回歌曲队列后照常插队
        await harness.player.play([catalogTrack(3)])
        await harness.player.addToQueue([catalogTrack(4)])
        #expect(harness.player.lastError == nil)
        #expect(harness.player.queue.map(\.track) == [catalogTrack(3), catalogTrack(4)])
    }

    @Test func stationReportsActivityAndRetryReplaysStation() async throws {
        let harness = Harness()
        let activities = ActivityLog()
        harness.player.onPlaybackActivity = { activities.items.append($0) }
        let station = testStation()

        harness.engine.failNextSetQueue(with: .network)
        await harness.player.play(station: station)
        #expect(harness.player.status == .failed(.network))
        #expect(harness.player.currentStation == nil)
        #expect(activities.items.isEmpty)

        await harness.player.retry()
        #expect(harness.player.status == .playing)
        #expect(harness.player.currentStation == station)
        try #require(activities.items.count == 1)
        guard case let .started(first, duration) = activities.items[0] else {
            Issue.record("电台开播应发出 started")
            return
        }
        // 电台条目认不出来源：占位曲目（收听日志会丢弃）
        #expect(first.id.hasPrefix(PlayerCoordinator.unknownTrackPrefix))
        #expect(duration == MockPlaybackEngine.defaultTrackDuration)

        await harness.player.skipToNext()
        try #require(activities.items.count == 3)
        #expect(activities.items[1] == .skippedToNext)
        guard case let .started(second, _) = activities.items[2] else {
            Issue.record("切歌后应发出 started")
            return
        }
        #expect(second.id != first.id)
        #expect(second.id.hasPrefix(PlayerCoordinator.unknownTrackPrefix))
    }
}
#endif

// MARK: - 拖动进度（UI1）

@MainActor
extension PlayerCoordinatorTests {
    @Test func consecutiveSeeksWhilePlayingAllTakeEffect() async {
        let harness = Harness()
        await harness.player.play([catalogTrack(1, duration: 200)])
        // 真机：seek 后引擎要过一会儿才报告新进度
        harness.engine.seekReportsStaleTime = true
        for target in [70.0, 20, 150, 5, 100] {
            harness.player.seek(to: target)
            #expect(harness.player.position == target)
            // 轮询时引擎仍报告旧进度：不跳回旧值
            harness.scheduler.advance(by: .milliseconds(500))
            #expect(harness.player.position == target + 0.5)
            harness.play(for: 1)
            #expect(harness.engine.playbackTime == target + 1)
            #expect(harness.player.position == target + 1)
        }
    }

    @Test func seeksWhilePausedTakeEffectWithoutJumpingBack() async {
        let harness = Harness()
        await harness.player.play([catalogTrack(1, duration: 200)])
        harness.play(for: 5)
        await harness.player.togglePlayPause()
        #expect(harness.player.status == .paused)
        // 真机：暂停中 seek 后读回的仍是旧进度
        harness.engine.seekReportsStaleTime = true
        for target in [30.0, 120, 10, 160, 60] {
            harness.player.seek(to: target)
            #expect(harness.player.position == target)
        }
        harness.player.syncWithEngine()
        #expect(harness.player.position == 60)
        harness.player.persistNow()
        #expect(harness.savedSnapshot?.positionSeconds == 60)

        await harness.player.togglePlayPause()
        #expect(harness.engine.playbackTime == 60)
        harness.play(for: 1)
        #expect(harness.player.position == 61)
    }

    @Test func seeksBeforeRestoreIsPreparedAllApplyOnPlay() async throws {
        let (first, songs) = try await savedSession(position: 42)
        let second = first.relaunch()
        second.repository.failNextRequest(with: .network)
        second.player.restoreFromSnapshot()
        let preparation = try #require(second.player.restorePreparation)
        await #expect(throws: PlayerError.network) { try await preparation.value }

        second.player.seek(to: 10)
        #expect(second.player.position == 10)
        second.player.seek(to: 25)
        #expect(second.player.position == 25)
        await second.player.togglePlayPause()
        #expect(second.player.status == .playing)
        #expect(second.player.nowPlaying == songs[1])
        #expect(second.engine.playbackTime == 25)
    }

    @Test func firstAndSecondSeekAfterColdStartRestoreReachEngine() async throws {
        let (first, songs) = try await savedSession(position: 42)
        let second = first.relaunch()
        second.player.restoreFromSnapshot()
        let preparation = try #require(second.player.restorePreparation)
        try await preparation.value
        #expect(second.player.isRestoredSnapshot)
        // 真机：暂停中 seek 后读回的仍是旧进度
        second.engine.seekReportsStaleTime = true

        second.player.seek(to: 10)
        #expect(second.player.position == 10)
        second.player.seek(to: 50)
        #expect(second.player.position == 50)
        second.player.persistNow()
        #expect(second.savedSnapshot?.positionSeconds == 50)

        await second.player.togglePlayPause()
        #expect(second.engine.playbackTime == 50)
        #expect(second.player.nowPlaying == songs[1])
        second.play(for: 1)
        #expect(second.player.position == 51)
    }

    @Test func seekWhileRestoreSetQueueIsInFlightIsHandedToEngine() async throws {
        let (first, _) = try await savedSession(position: 42)
        let second = first.relaunch()
        second.engine.resolveDelay = .milliseconds(300)
        second.player.restoreFromSnapshot()
        let preparation = try #require(second.player.restorePreparation)
        // 准备已进行到 setQueue（用的是保存的 42 s）时拖动
        try await waitUntil { second.engine.setQueueCallCount == 1 }
        second.player.seek(to: 10)
        second.player.seek(to: 15)
        #expect(second.player.position == 15)

        try await preparation.value
        #expect(second.engine.playbackTime == 15)
        #expect(second.player.position == 15)
        await second.player.togglePlayPause()
        #expect(second.engine.playbackTime == 15)
        second.play(for: 1)
        #expect(second.player.position == 16)
    }

    @Test func droppedSeekWhilePlayingIsRetriedAndLaterSeeksStillWork() async {
        let harness = Harness()
        await harness.player.play([catalogTrack(1, duration: 200)])
        harness.play(for: 10)
        // 引擎没采用这次 seek：界面仍显示目标，约 2 s 后从显示的位置重发一次
        harness.engine.failNextSeek()
        harness.player.seek(to: 50)
        #expect(harness.player.position == 50)
        #expect(harness.engine.playbackTime == 10)
        harness.play(for: 3)
        #expect(harness.engine.playbackTime == 53)
        #expect(harness.player.position == 53)

        harness.player.seek(to: 120)
        #expect(harness.engine.playbackTime == 120)
        #expect(harness.player.position == 120)

        // 暂停中：没生效的一次不挡住下一次
        await harness.player.togglePlayPause()
        harness.engine.failNextSeek()
        harness.player.seek(to: 30)
        #expect(harness.player.position == 30)
        harness.player.seek(to: 40)
        #expect(harness.engine.playbackTime == 40)
        #expect(harness.player.position == 40)
    }

    @Test func droppedSeekWhilePausedIsRetriedAfterPlay() async {
        let harness = Harness()
        await harness.player.play([catalogTrack(1, duration: 200)])
        harness.play(for: 4)
        await harness.player.togglePlayPause()
        harness.engine.failNextSeek()
        harness.player.seek(to: 30)
        #expect(harness.player.position == 30)
        #expect(harness.engine.playbackTime == 4)

        await harness.player.togglePlayPause()
        #expect(harness.player.position == 30)
        harness.play(for: 3)
        #expect(harness.engine.playbackTime == 33)
        #expect(harness.player.position == 33)
    }
}

// MARK: - 快速连续拖动（SEEK2）

@MainActor
extension PlayerCoordinatorTests {
    /// 播放中 100 ms 间隔连续 5 次 seek（真机语义：设置过一会儿才落地、可乱序完成，短时间内多次设置只采用第一次）：
    /// 最终停在第 5 次的目标，界面不回跳，第 5 次之后没有发出旧目标，协调器也没有重发。
    @Test func rapidSeeksWhilePlayingLandOnLastTarget() async {
        let harness = Harness()
        await harness.player.play([catalogTrack(1, duration: 200)])
        harness.play(for: 10)
        harness.simulateDeviceSeeks()
        let targets: [TimeInterval] = [70, 20, 150, 5, 100]
        var issuedBeforeLast = 0
        for target in targets {
            if target == targets.last { issuedBeforeLast = harness.engine.playerSeekTargets.count }
            harness.player.seek(to: target)
            #expect(harness.player.position == target)
            harness.run(milliseconds: 100)
        }
        var shown: [TimeInterval] = []
        harness.run(milliseconds: 3000) { shown.append($0) }
        // 第 5 次之后显示的进度从不早于它的目标（不回跳到旧目标或旧进度）
        #expect(shown.allSatisfy { $0 >= 100 })
        harness.player.syncWithEngine()
        #expect(harness.engine.playbackTime > 100 && harness.engine.playbackTime < 104)
        #expect(harness.player.position == harness.engine.playbackTime)
        #expect(Array(harness.engine.playerSeekTargets[issuedBeforeLast...]) == [100])
        #expect(harness.engine.seekRequests == targets)
    }

    @Test func rapidSeeksWhilePausedStartFromLastTargetOnPlay() async {
        let harness = Harness()
        await harness.player.play([catalogTrack(1, duration: 200)])
        harness.play(for: 5)
        await harness.player.togglePlayPause()
        #expect(harness.player.status == .paused)
        harness.simulateDeviceSeeks()
        for target in [30.0, 120, 10, 160, 60] {
            harness.player.seek(to: target)
            #expect(harness.player.position == target)
            harness.run(milliseconds: 100)
        }
        #expect(harness.player.position == 60)
        harness.player.persistNow()
        #expect(harness.savedSnapshot?.positionSeconds == 60)

        // 最后的目标可能还在合并等待中就开播
        await harness.player.togglePlayPause()
        #expect(harness.player.status == .playing)
        var shown: [TimeInterval] = []
        harness.run(milliseconds: 3000) { shown.append($0) }
        #expect(shown.allSatisfy { $0 >= 60 })
        harness.player.syncWithEngine()
        #expect(harness.engine.playbackTime > 60 && harness.engine.playbackTime < 64)
        #expect(harness.engine.playerSeekTargets.last == 60)
    }

    @Test func rapidSeeksAfterColdStartRestoreStartFromLastTarget() async throws {
        let (first, songs) = try await savedSession(position: 42)
        let second = first.relaunch()
        second.player.restoreFromSnapshot()
        let preparation = try #require(second.player.restorePreparation)
        try await preparation.value
        #expect(second.player.isRestoredSnapshot)
        second.simulateDeviceSeeks()
        for target in [10.0, 40, 25, 55, 30] {
            second.player.seek(to: target)
            #expect(second.player.position == target)
            second.run(milliseconds: 100)
        }
        await second.player.togglePlayPause()
        #expect(second.player.nowPlaying == songs[1])
        var shown: [TimeInterval] = []
        second.run(milliseconds: 3000) { shown.append($0) }
        #expect(shown.allSatisfy { $0 >= 30 })
        second.player.syncWithEngine()
        #expect(second.engine.playbackTime > 30 && second.engine.playbackTime < 34)
        #expect(second.engine.playerSeekTargets.last == 30)
    }

    /// 连拖过程中较早的设置较晚落地（迟到值，落地后读回也滞后）：显示不被它覆盖，最终停在最后一次的目标，不重发。
    @Test func lateLandingOfEarlierSeekDoesNotOverrideLatest() async {
        let harness = Harness()
        await harness.player.play([catalogTrack(1, duration: 200)])
        harness.play(for: 10)
        harness.simulateDeviceSeeks(latencies: [.milliseconds(900), .milliseconds(50)], throttle: nil)
        harness.engine.seekReportsStaleTime = true
        harness.player.seek(to: 40)
        harness.run(milliseconds: 100)
        harness.player.seek(to: 160)
        var shown: [TimeInterval] = []
        harness.run(milliseconds: 4000) { shown.append($0) }
        #expect(shown.allSatisfy { $0 >= 160 })
        harness.player.syncWithEngine()
        #expect(harness.engine.playbackTime > 160 && harness.engine.playbackTime < 166)
        #expect(harness.engine.playerSeekTargets == [40, 160])
        #expect(harness.engine.seekRequests == [40, 160])
    }
}
