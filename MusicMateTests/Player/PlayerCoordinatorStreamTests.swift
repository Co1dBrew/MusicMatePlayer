#if DEBUG_PANEL
import Foundation
import MusicMateCore
import Testing
@testable import MusicMate

// MARK: - 测试辅助

/// 假的个性化流提供者：按顺序交出 `tracks`（用完返回 nil），记下收到的开始 / 结束。
@MainActor
private final class FakeStreamProvider: PlaybackStreamProvider {
    enum Event: Equatable {
        case start(String)
        case end(String, played: TimeInterval, reason: PlaybackStreamEndReason)
    }

    let title = "猜你喜欢"
    var tracks: [TrackItem]
    private(set) var events: [Event] = []
    private(set) var requestCount = 0

    init(_ tracks: [TrackItem]) {
        self.tracks = tracks
    }

    func nextTrack() async -> TrackItem? {
        requestCount += 1
        return tracks.isEmpty ? nil : tracks.removeFirst()
    }

    func trackDidStart(_ track: TrackItem) {
        events.append(.start(track.id))
    }

    func trackDidEnd(_ track: TrackItem, playedSeconds: TimeInterval, reason: PlaybackStreamEndReason) {
        events.append(.end(track.id, played: playedSeconds, reason: reason))
    }
}

/// 协调器 + 关掉计时器的假引擎 + 手动计时器 + 临时目录存储（已授权、有订阅）。
@MainActor
private final class StreamHarness {
    let engine = MockPlaybackEngine(autoAdvance: false)
    let scheduler = ManualPlayerScheduler()
    let store: JSONFileStore
    let player: PlayerCoordinator

    init(store: JSONFileStore? = nil) {
        let auth = MusicAuthService(log: AppLog(), initialStatus: .notDetermined)
        auth.simulate(.authorizedSubscribed)
        self.store = store ?? JSONFileStore(
            directory: URL.temporaryDirectory
                .appending(path: "PlayerCoordinatorStreamTests/\(UUID().uuidString)", directoryHint: .isDirectory)
        )
        player = PlayerCoordinator(
            engine: engine,
            repository: MockMusicRepository(latency: .zero),
            auth: auth,
            store: self.store,
            log: AppLog(),
            scheduler: scheduler
        )
    }

    /// 等进行中的预取（含播完后接着播）完成。
    func settle() async {
        for _ in 0 ..< 10 {
            guard let fetch = player.streamPrefetch else { return }
            await fetch.value
        }
    }

    /// 播放 `seconds` 秒：引擎与计时器按 0.5 s 一步前进（计时器读进度）。
    func play(for seconds: Int) {
        for _ in 0 ..< seconds * 2 {
            engine.advance(by: 0.5)
            scheduler.advance(by: .milliseconds(500))
        }
    }

    var engineTrackIDs: [String?] { engine.state.entries.map(\.trackID) }
}

private func song(_ number: Int, duration: TimeInterval = 100) -> TrackItem {
    TrackItem(
        id: "s\(number)",
        ref: TrackRef(catalogId: "sc\(number)")!,
        title: "Stream \(number)",
        artistName: "Artist",
        duration: duration,
        source: .catalog
    )
}

// MARK: - 测试

@MainActor
struct PlayerCoordinatorStreamTests {
    @Test func playStreamQueuesCurrentPlusOnePrefetched() async {
        let harness = StreamHarness()
        let provider = FakeStreamProvider([song(1), song(2), song(3)])
        await harness.player.play(stream: provider)
        await harness.settle()

        #expect(harness.player.status == .playing)
        #expect(harness.engineTrackIDs == ["s1", "s2"])
        #expect(harness.engine.state.currentIndex == 0)
        #expect(harness.player.nowPlaying?.id == "s1")
        #expect(harness.player.currentStream == PlaybackStreamInfo(title: "猜你喜欢", isFetchingNext: false))
        #expect(harness.player.currentStation == nil)
        #expect(provider.events == [.start("s1")])
        #expect(provider.requestCount == 2)
    }

    @Test func skipToNextReportsSkippedStartsNextAndPrefetchesAgain() async {
        let harness = StreamHarness()
        let provider = FakeStreamProvider([song(1), song(2), song(3)])
        await harness.player.play(stream: provider)
        await harness.settle()
        harness.play(for: 10)
        await harness.player.skipToNext()
        await harness.settle()

        #expect(harness.player.nowPlaying?.id == "s2")
        #expect(harness.player.status == .playing)
        #expect(harness.engineTrackIDs == ["s1", "s2", "s3"])
        #expect(provider.events == [.start("s1"), .end("s1", played: 10, reason: .skipped), .start("s2")])
    }

    @Test func rapidSkipsWaitForTheNextPick() async {
        let harness = StreamHarness()
        let provider = FakeStreamProvider([song(1), song(2), song(3), song(4)])
        await harness.player.play(stream: provider)
        await harness.settle()
        // 第二次“下一首”时引擎里还没有待播（预取还没回来）：等它回来再切。
        await harness.player.skipToNext()
        await harness.player.skipToNext()
        await harness.settle()

        #expect(harness.player.nowPlaying?.id == "s3")
        #expect(harness.engineTrackIDs == ["s1", "s2", "s3", "s4"])
        #expect(provider.events == [
            .start("s1"), .end("s1", played: 0, reason: .skipped),
            .start("s2"), .end("s2", played: 0, reason: .skipped),
            .start("s3"),
        ])
    }

    @Test func naturalFinishReportsFinishedWithDuration() async {
        let harness = StreamHarness()
        let provider = FakeStreamProvider([song(1, duration: 20), song(2), song(3)])
        await harness.player.play(stream: provider)
        await harness.settle()
        harness.play(for: 21)
        await harness.settle()

        #expect(harness.player.nowPlaying?.id == "s2")
        #expect(harness.player.status == .playing)
        #expect(harness.engineTrackIDs == ["s1", "s2", "s3"])
        #expect(provider.events == [.start("s1"), .end("s1", played: 20, reason: .finished), .start("s2")])
    }

    @Test func skipToPreviousReturnsWithoutPrefetching() async {
        let harness = StreamHarness()
        let provider = FakeStreamProvider([song(1), song(2), song(3), song(4)])
        await harness.player.play(stream: provider)
        await harness.settle()
        await harness.player.skipToNext()
        await harness.settle()
        let requests = provider.requestCount
        harness.play(for: 1)
        await harness.player.skipToPrevious()
        await harness.settle()

        #expect(harness.player.nowPlaying?.id == "s1")
        #expect(provider.requestCount == requests)
        #expect(harness.engineTrackIDs == ["s1", "s2", "s3"])
        #expect(Array(provider.events.suffix(2)) == [.end("s2", played: 1, reason: .stopped), .start("s1")])
        #expect(harness.player.currentStream != nil)
    }

    @Test func exhaustedProviderStopsAfterCurrentAndExplains() async {
        let harness = StreamHarness()
        let provider = FakeStreamProvider([song(1, duration: 20)])
        await harness.player.play(stream: provider)
        await harness.settle()
        #expect(harness.engineTrackIDs == ["s1"])
        #expect(harness.player.currentStream != nil)
        #expect(harness.player.lastError == nil)

        harness.play(for: 21)
        await harness.settle()
        #expect(harness.engine.state.status == .stopped)
        #expect(!harness.player.status.isPlaying)
        #expect(harness.player.lastError == .streamExhausted)
        #expect(harness.player.currentStream == nil)
        #expect(provider.events == [.start("s1"), .end("s1", played: 20, reason: .finished)])

        let message = PlayerErrorMessage(error: .streamExhausted)
        #expect(message.title == "暂时没有更多可推荐的歌")
        #expect(message.suggestion == "多听几首或收藏一些歌后再试。")
        #expect(message.recoveryAction == .none)
    }

    @Test func skipWithNothingLeftPausesAndExplains() async {
        let harness = StreamHarness()
        let provider = FakeStreamProvider([song(1)])
        await harness.player.play(stream: provider)
        await harness.settle()
        harness.play(for: 3)
        await harness.player.skipToNext()

        #expect(harness.engine.state.status == .paused)
        #expect(harness.player.nowPlaying?.id == "s1")
        #expect(harness.player.lastError == .streamExhausted)
        #expect(harness.player.currentStream == nil)
        #expect(provider.events == [.start("s1"), .end("s1", played: 3, reason: .skipped)])
    }

    @Test func firstTrackMissingDoesNotStartAndExplains() async {
        let harness = StreamHarness()
        let provider = FakeStreamProvider([])
        await harness.player.play(stream: provider)

        #expect(harness.engine.state.entries.isEmpty)
        #expect(harness.player.status == .failed(.streamExhausted))
        #expect(harness.player.lastError == .streamExhausted)
        #expect(harness.player.currentStream == nil)
        #expect(provider.events.isEmpty)
    }

    @Test func playingSomethingElseLeavesStreamWithStopped() async {
        let harness = StreamHarness()
        let provider = FakeStreamProvider([song(1), song(2), song(3)])
        await harness.player.play(stream: provider)
        await harness.settle()
        harness.play(for: 5)
        await harness.player.play([song(10), song(11)])

        #expect(harness.player.currentStream == nil)
        #expect(harness.engineTrackIDs == ["s10", "s11"])
        #expect(provider.events == [.start("s1"), .end("s1", played: 5, reason: .stopped)])
        #expect(harness.player.queueEditingPolicy.allows(.insert))

        // 电台同样退出流模式；电台与流互斥。
        let other = FakeStreamProvider([song(20), song(21)])
        await harness.player.play(stream: other)
        await harness.settle()
        #expect(harness.player.currentStream != nil)
        let station = StationItem(id: "ra.test", name: "测试电台")
        await harness.player.play(station: station)
        #expect(harness.player.currentStream == nil)
        #expect(harness.player.currentStation == station)
        #expect(other.events == [.start("s20"), .end("s20", played: 0, reason: .stopped)])
    }

    @Test func streamBlocksQueueEditsShuffleAndRepeat() async {
        let harness = StreamHarness()
        // 之前的列表开着随机与列表循环：进入流时关掉。
        await harness.player.play([song(7), song(8), song(9)])
        harness.player.toggleShuffle()
        harness.player.cycleRepeat()
        #expect(harness.engine.state.shuffle && harness.engine.state.repeatMode == .all)

        await harness.player.play(stream: FakeStreamProvider([song(1), song(2), song(3)]))
        await harness.settle()
        #expect(!harness.engine.state.shuffle)
        #expect(harness.engine.state.repeatMode == .off)

        let policy = harness.player.queueEditingPolicy
        for operation in QueueEditingPolicy.Operation.allCases {
            #expect(!policy.allows(operation), "\(operation)")
        }
        #expect(!policy.allowsQueueEditing)
        #expect(policy.insertUnavailableNote == "猜你喜欢播放中不能插队")
        #expect(policy.playbackModesUnavailableHint == "猜你喜欢不支持随机和重复")
        #expect(policy.queueNote == "猜你喜欢会根据你的喜好实时挑选下一首")
        #expect(policy.nowPlayingLabel == "正在播放：猜你喜欢")
        #expect(policy.nowPlayingAccessibilityLabel == "正在播放：猜你喜欢")

        await harness.player.playNext([song(30)])
        #expect(harness.player.lastError == .streamQueueNotEditable("猜你喜欢"))
        #expect(harness.player.lastError?.errorDescription == "猜你喜欢播放中不能插队")
        await harness.player.addToQueue([song(31)])
        #expect(harness.player.lastError == .streamQueueNotEditable("猜你喜欢"))

        harness.player.toggleShuffle()
        harness.player.cycleRepeat()
        let upcoming = harness.player.queue[1]
        harness.player.removeFromQueue(upcoming)
        harness.player.moveQueue(from: [1], to: 0)
        await harness.player.playEntry(id: upcoming.entryID)
        #expect(!harness.engine.state.shuffle)
        #expect(harness.engine.state.repeatMode == .off)
        #expect(harness.engineTrackIDs == ["s1", "s2"])
        #expect(harness.player.nowPlaying?.id == "s1")
    }

    @Test func queueDisplayHidesUpcomingDuringStream() async {
        let harness = StreamHarness()
        await harness.player.play(stream: FakeStreamProvider([song(1), song(2)]))
        await harness.settle()
        // 引擎里有预取的那一首，但队列页不显示“接下来”。
        #expect(harness.player.queue.count == 2)
        let source = NowPlayingSource(mode: .live, player: harness.player)
        #expect(source.stream?.title == "猜你喜欢")
        let display = QueueDisplay(queue: source.queue, currentIndex: source.currentIndex, policy: source.queuePolicy)
        #expect(display.current?.track.id == "s1")
        #expect(display.upcoming.isEmpty)
        #expect(!display.showsUpcoming)

        let list = QueueDisplay(queue: source.queue, currentIndex: 0, policy: QueueEditingPolicy(station: nil))
        #expect(list.showsUpcoming)
        #expect(list.upcoming.map(\.track.id) == ["s2"])
        #expect(list.upcomingStart == 1)
    }

    @Test func snapshotKeepsOnlyTheCurrentTrackAndRestoresAsPlainSong() async {
        let harness = StreamHarness()
        await harness.player.play(stream: FakeStreamProvider([song(1), song(2), song(3)]))
        await harness.settle()
        await harness.player.skipToNext()
        await harness.settle()
        harness.play(for: 4)
        harness.player.persistNow()

        let snapshot = harness.store.load(QueueSnapshot.self, forKey: .queueSnapshot)
        #expect(snapshot?.entries.map(\.title) == ["Stream 2"])
        #expect(snapshot?.currentIndex == 0)
        #expect(snapshot?.positionSeconds == 4)

        // 冷启动：恢复为普通单曲，不恢复流模式。
        let relaunched = StreamHarness(store: harness.store)
        relaunched.player.restoreFromSnapshot()
        #expect(relaunched.player.queue.map(\.track.title) == ["Stream 2"])
        #expect(relaunched.player.currentStream == nil)
        #expect(relaunched.player.queueEditingPolicy.allows(.insert))
    }

    /// F3：系统重建队列后真实引擎对不上交给它的曲目，报歌曲自己的 id：仍是能收藏、能记收听日志的歌，不是“电台推送”的占位。
    @Test func unregisteredSongIDFromEngineStaysSaveable() async throws {
        final class ActivityLog { var items: [PlaybackActivity] = [] }
        let harness = StreamHarness()
        let log = ActivityLog()
        harness.player.onPlaybackActivity = { log.items.append($0) }
        await harness.player.play(stream: FakeStreamProvider([song(1), song(2)]))
        await harness.settle()

        harness.engine.simulateReportedTrackID("1440818839", forEntryAt: 0)
        let catalog = try #require(harness.player.nowPlaying)
        #expect(catalog.id == "1440818839")
        #expect(catalog.ref == TrackRef(catalogId: "1440818839"))
        #expect(catalog.source == .catalog)
        #expect(catalog.title == "Stream 1")
        #expect(catalog.artistName == "Artist")
        #expect(!catalog.isPlaybackPlaceholder)
        #expect(LocalPlaylistStore.canSave(catalog))
        #expect(harness.player.currentStream != nil)

        // 资料库 id（`i.` 开头）；暂停后继续，收听日志收到的是这首歌。
        harness.engine.simulateReportedTrackID("i.AbC123", forEntryAt: 0)
        let library = try #require(harness.player.nowPlaying)
        #expect(library.ref == TrackRef(libraryId: "i.AbC123"))
        #expect(library.source == .library)
        #expect(LocalPlaylistStore.canSave(library))
        await harness.player.togglePlayPause()
        await harness.player.togglePlayPause()
        guard case .resumed(let resumed, _)? = log.items.last else {
            Issue.record("expected resumed, got \(String(describing: log.items.last))")
            return
        }
        #expect(resumed.id == "i.AbC123")
    }
}
#endif
