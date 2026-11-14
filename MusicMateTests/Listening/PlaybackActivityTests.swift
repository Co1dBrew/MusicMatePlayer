#if DEBUG_PANEL
import Foundation
import MusicMateCore
import Testing
@testable import MusicMate

// MARK: - 测试辅助

/// 协调器（关掉计时器的假引擎、零延迟假仓库、临时目录存储、手动计时器）与它发出的播放活动。
@MainActor
private final class ActivityHarness {
    let engine: MockPlaybackEngine
    let repository: MockMusicRepository
    let auth: MusicAuthService
    let store: JSONFileStore
    let player: PlayerCoordinator
    private(set) var activities: [PlaybackActivity] = []

    convenience init() {
        let auth = MusicAuthService(log: AppLog(), initialStatus: .notDetermined)
        auth.simulate(.authorizedSubscribed)
        let directory = URL.temporaryDirectory
            .appending(path: "PlaybackActivityTests/\(UUID().uuidString)", directoryHint: .isDirectory)
        self.init(repository: MockMusicRepository(latency: .zero), auth: auth, store: JSONFileStore(directory: directory))
    }

    init(repository: MockMusicRepository, auth: MusicAuthService, store: JSONFileStore) {
        engine = MockPlaybackEngine(autoAdvance: false)
        self.repository = repository
        self.auth = auth
        self.store = store
        player = PlayerCoordinator(
            engine: engine,
            repository: repository,
            auth: auth,
            store: store,
            log: AppLog(),
            scheduler: ManualPlayerScheduler()
        )
        player.onPlaybackActivity = { [weak self] activity in
            self?.activities.append(activity)
        }
    }

    /// 模拟重新启动 App：同一存储、仓库与授权状态，新的引擎与协调器。
    func relaunch() -> ActivityHarness {
        ActivityHarness(repository: repository, auth: auth, store: store)
    }

    /// 取出到目前为止的活动并清空。
    func take() -> [PlaybackActivity] {
        defer { activities = [] }
        return activities
    }
}

private func catalogTrack(_ number: Int) -> TrackItem {
    TrackItem(
        id: "t\(number)",
        ref: TrackRef(catalogId: "c\(number)")!,
        title: "Song \(number)",
        artistName: "Artist",
        duration: 100,
        source: .catalog
    )
}

private func started(_ number: Int) -> PlaybackActivity {
    .started(catalogTrack(number), duration: 100)
}

// MARK: - 测试

@MainActor
struct PlaybackActivityTests {
    @Test func playStartsAndANewListIsASwitch() async {
        let harness = ActivityHarness()
        await harness.player.play([catalogTrack(1), catalogTrack(2)])
        #expect(harness.take() == [started(1)])

        // 播放中换新列表：新条目按 started 发出（不是自然换曲）。假引擎建队列时先暂停。
        harness.engine.advance(by: 10)
        await harness.player.play([catalogTrack(3)])
        #expect(harness.take() == [.paused, started(3)])
    }

    @Test func pauseAndResumeFromAppAndRemote() async {
        let harness = ActivityHarness()
        await harness.player.play([catalogTrack(1)])
        _ = harness.take()

        await harness.player.togglePlayPause()
        await harness.player.togglePlayPause()
        #expect(harness.take() == [.paused, .resumed(catalogTrack(1), duration: 100)])

        harness.engine.simulateRemoteCommand(.pause)
        harness.engine.simulateRemoteCommand(.play)
        harness.engine.simulateRouteDisconnect()
        #expect(harness.take() == [.paused, .resumed(catalogTrack(1), duration: 100), .paused])
    }

    @Test func skipToNextEndsTheEntryBeforeTheNextOneStarts() async {
        let harness = ActivityHarness()
        await harness.player.play([catalogTrack(1), catalogTrack(2), catalogTrack(3)])
        _ = harness.take()

        await harness.player.skipToNext()
        #expect(harness.take() == [.skippedToNext, started(2)])

        // 暂停时下一首：只结束当前条目，继续播放时新条目才开始。
        await harness.player.togglePlayPause()
        _ = harness.take()
        await harness.player.skipToNext()
        #expect(harness.take() == [.skippedToNext])
        await harness.player.togglePlayPause()
        #expect(harness.take() == [started(3)])

        // 队尾的下一首：引擎停止，不再另发 stopped。
        await harness.player.skipToNext()
        #expect(harness.take() == [.skippedToNext])
        #expect(harness.engine.state.status == .stopped)
    }

    @Test func playEntryFromQueueIsASkipLikeNext() async {
        let harness = ActivityHarness()
        await harness.player.play((1 ... 4).map { catalogTrack($0) })
        _ = harness.take()
        let ids = harness.player.queue.map(\.entryID)

        // 播放中点“接下来”的第 3 首：先以 skippedToNext 结束当前条目（记为跳过而不是播完），再开始新条目。
        await harness.player.playEntry(id: ids[2])
        #expect(harness.take() == [.skippedToNext, started(3)])

        // 暂停时点歌：同样结束暂停中的条目，并直接开播。
        await harness.player.togglePlayPause()
        #expect(harness.take() == [.paused])
        await harness.player.playEntry(id: ids[3])
        #expect(harness.take() == [.skippedToNext, started(4)])

        // 点正在播放那一行：不发出任何活动。
        await harness.player.playEntry(id: ids[3])
        #expect(harness.take().isEmpty)
    }

    @Test func skipToPreviousRestartsOrGoesBack() async {
        let harness = ActivityHarness()
        await harness.player.play([catalogTrack(1), catalogTrack(2)], startAt: 1)
        _ = harness.take()

        // 已播超过 3 秒：从头重播当前曲（引擎状态不变、不回调），也算一次新开始。
        harness.engine.advance(by: 5)
        await harness.player.skipToPrevious()
        #expect(harness.take() == [.skippedToPrevious, started(2)])

        harness.engine.advance(by: 1)
        await harness.player.skipToPrevious()
        #expect(harness.take() == [.skippedToPrevious, started(1)])

        // 队首的上一首：引擎回到同一条目开头。
        await harness.player.skipToPrevious()
        #expect(harness.take() == [.skippedToPrevious, started(1)])
    }

    @Test func naturalAdvanceAndRemoteNextAreAdvancedThenQueueEndStops() async {
        let harness = ActivityHarness()
        await harness.player.play([catalogTrack(1), catalogTrack(2), catalogTrack(3)])
        _ = harness.take()

        harness.engine.advance(by: 100)
        #expect(harness.take() == [.advanced(to: catalogTrack(2), duration: 100)])
        harness.engine.simulateRemoteCommand(.next)
        #expect(harness.take() == [.advanced(to: catalogTrack(3), duration: 100)])
        harness.engine.advance(by: 100)
        #expect(harness.take() == [.stopped])

        // 停止后从锁屏继续：同一条目也算新开始。
        harness.engine.simulateRemoteCommand(.play)
        #expect(harness.take() == [started(3)])
    }

    @Test func interruptionAndFailedResumeAreInterrupted() async {
        let harness = ActivityHarness()
        await harness.player.play([catalogTrack(1)])
        _ = harness.take()

        harness.engine.simulateInterruption(began: true)
        harness.engine.simulateInterruption(began: false, shouldResume: true)
        #expect(harness.take() == [.interrupted, .resumed(catalogTrack(1), duration: 100)])

        await harness.player.togglePlayPause()
        _ = harness.take()
        harness.engine.failNextPlay(with: .network)
        await harness.player.togglePlayPause()
        #expect(harness.player.status == .failed(.network))
        #expect(harness.take() == [.interrupted])
    }

    @Test func restoredQueueReportsNothingUntilPlay() async throws {
        let first = ActivityHarness()
        let songs = Array(first.repository.data.librarySongs.filter { $0.isPlayable && ($0.duration ?? 0) >= 60 }.prefix(3))
        try #require(songs.count == 3)
        await first.player.play(songs, startAt: 1)
        first.engine.advance(by: 30)
        first.player.persistNow()

        let second = first.relaunch()
        second.player.restoreFromSnapshot()
        _ = await second.player.restorePreparation?.result
        await second.player.skipToNext()
        await second.player.skipToPrevious()
        second.player.seek(to: 10)
        #expect(second.activities.isEmpty)

        await second.player.togglePlayPause()
        let current = try #require(second.player.nowPlaying)
        #expect(second.take() == [.started(current, duration: current.duration)])
    }

    @Test func observerStaysAttachedWhenTheEngineIsReplaced() async {
        let harness = ActivityHarness()
        await harness.player.play([catalogTrack(1)])
        _ = harness.take()

        harness.player.replaceEngine(MockPlaybackEngine(autoAdvance: false))
        #expect(harness.take() == [.stopped])
        await harness.player.play([catalogTrack(2)])
        #expect(harness.take() == [started(2)])
    }
}
#endif
