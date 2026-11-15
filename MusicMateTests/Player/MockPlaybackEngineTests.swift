#if DEBUG_PANEL
import Foundation
import MusicMateCore
import Testing
@testable import MusicMate

@MainActor
struct MockPlaybackEngineTests {
    // MARK: 辅助

    /// 记录 `onStateChange` 的每次回调。
    @MainActor
    private final class Recorder {
        var states: [EngineState] = []
    }

    private static func track(_ number: Int, duration: TimeInterval? = 100, playable: Bool = true) -> TrackItem {
        TrackItem(
            id: "t\(number)",
            ref: TrackRef(catalogId: "c\(number)")!,
            title: "Song \(number)",
            artistName: "Artist",
            duration: duration,
            isPlayable: playable,
            source: .catalog
        )
    }

    private static func tracks(_ count: Int) -> [TrackItem] {
        (1 ... count).map { track($0) }
    }

    /// 关掉计时器的引擎（用 `advance(by:)` 手动推进）与回调记录。
    private func makeEngine() -> (MockPlaybackEngine, Recorder) {
        let engine = MockPlaybackEngine(autoAdvance: false)
        let recorder = Recorder()
        engine.onStateChange = { recorder.states.append($0) }
        return (engine, recorder)
    }

    private func trackIDs(_ engine: MockPlaybackEngine) -> [String?] {
        engine.state.entries.map(\.trackID)
    }

    private func currentTrackID(_ engine: MockPlaybackEngine) -> String? {
        engine.state.currentEntry?.trackID
    }

    // MARK: 跳到条目

    @Test func skipToEntryKeepsOrderAndPlayState() async throws {
        let (engine, recorder) = makeEngine()
        try await engine.setQueue(Self.tracks(4), startAt: 0, position: 30)
        let ids = engine.state.entries.map(\.id)

        // 暂停时：跳到第 3 首的开头，仍暂停，顺序与 id 不变。
        try engine.skipToEntry(id: ids[2])
        #expect(currentTrackID(engine) == "t3")
        #expect(engine.state.status == .paused)
        #expect(engine.playbackTime == 0)
        #expect(engine.state.entries.map(\.id) == ids)

        // 播放中：跳到最后一首，继续播放；往回跳也可以。
        try await engine.play()
        try engine.skipToEntry(id: ids[3])
        #expect(currentTrackID(engine) == "t4")
        #expect(engine.state.status == .playing)
        try engine.skipToEntry(id: ids[1])
        #expect(currentTrackID(engine) == "t2")

        // 已是当前条目：不做事、不回调；条目不在队列里：entryNotFound。
        engine.advance(by: 5)
        let count = recorder.states.count
        try engine.skipToEntry(id: ids[1])
        #expect(engine.playbackTime == 5)
        #expect(recorder.states.count == count)
        #expect(throws: QueueEditError.entryNotFound) { try engine.skipToEntry(id: "missing") }
    }

    @Test func skipToEntryFromStoppedQueueBecomesPaused() async throws {
        let (engine, _) = makeEngine()
        try await engine.setQueue(Self.tracks(2), startAt: 1, position: 0)
        try await engine.play()
        try await engine.skipToNext()
        #expect(engine.state.status == .stopped)
        try engine.skipToEntry(id: engine.state.entries[0].id)
        #expect(currentTrackID(engine) == "t1")
        #expect(engine.state.status == .paused)
    }

    // MARK: setQueue

    @Test func setQueuePreparesWithoutPlaying() async throws {
        let (engine, recorder) = makeEngine()
        try await engine.setQueue(Self.tracks(3), startAt: 1, position: 30)
        #expect(engine.state.status == .paused)
        #expect(trackIDs(engine) == ["t1", "t2", "t3"])
        #expect(currentTrackID(engine) == "t2")
        #expect(engine.playbackTime == 30)
        #expect(recorder.states == [engine.state])
    }

    @Test func setQueueClampsStartIndexAndPosition() async throws {
        let (engine, _) = makeEngine()
        try await engine.setQueue(Self.tracks(3), startAt: 10, position: 1_000)
        #expect(currentTrackID(engine) == "t3")
        #expect(engine.playbackTime == 100)
        try await engine.setQueue(Self.tracks(3), startAt: -1, position: -5)
        #expect(currentTrackID(engine) == "t1")
        #expect(engine.playbackTime == 0)
    }

    @Test func setQueueRejectsEmptyQueueAndUnplayableStart() async throws {
        let (engine, recorder) = makeEngine()
        await #expect(throws: PlayerError.queueEmpty) {
            try await engine.setQueue([], startAt: 0, position: 0)
        }
        var items = Self.tracks(3)
        items[1] = Self.track(2, playable: false)
        await #expect(throws: PlayerError.notPlayable) {
            try await engine.setQueue(items, startAt: 1, position: 0)
        }
        #expect(engine.state == .empty)
        #expect(recorder.states.isEmpty)
    }

    @Test func setQueueSkipsUnplayableItems() async throws {
        let (engine, _) = makeEngine()
        var items = Self.tracks(3)
        items[1] = Self.track(2, playable: false)
        try await engine.setQueue(items, startAt: 2, position: 0)
        #expect(trackIDs(engine) == ["t1", "t3"])
        #expect(currentTrackID(engine) == "t3")
    }

    @Test func setQueueWhilePlayingPauses() async throws {
        let (engine, _) = makeEngine()
        try await engine.setQueue(Self.tracks(2), startAt: 0, position: 0)
        try await engine.play()
        try await engine.setQueue(Self.tracks(3), startAt: 2, position: 0)
        #expect(engine.state.status == .paused)
        #expect(currentTrackID(engine) == "t3")
    }

    @Test func entriesCarryMetadataAndUniqueIDs() async throws {
        let (engine, _) = makeEngine()
        try await engine.setQueue([Self.track(1), Self.track(1, duration: nil)], startAt: 0, position: 0)
        let entries = engine.state.entries
        #expect(entries.count == 2)
        #expect(entries[0].id != entries[1].id)
        #expect(entries.map(\.trackID) == ["t1", "t1"])
        #expect(entries[0].title == "Song 1")
        #expect(entries[0].subtitle == "Artist")
        #expect(entries[0].duration == 100)
        #expect(entries[1].duration == MockPlaybackEngine.defaultTrackDuration)
    }

    // MARK: 播放命令

    @Test func playAndPauseNotifyOnlyOnChange() async throws {
        let (engine, recorder) = makeEngine()
        try await engine.setQueue(Self.tracks(2), startAt: 0, position: 0)
        try await engine.play()
        #expect(engine.state.status == .playing)
        try await engine.play()
        engine.pause()
        engine.pause()
        #expect(engine.state.status == .paused)
        #expect(recorder.states.map(\.status) == [.paused, .playing, .paused])
    }

    @Test func commandsOnEmptyQueueThrowQueueEmpty() async {
        let (engine, recorder) = makeEngine()
        await #expect(throws: PlayerError.queueEmpty) { try await engine.play() }
        await #expect(throws: PlayerError.queueEmpty) { try await engine.skipToNext() }
        await #expect(throws: PlayerError.queueEmpty) { try await engine.skipToPrevious() }
        engine.pause()
        engine.seek(to: 10)
        engine.restartCurrentEntry()
        #expect(engine.playbackTime == 0)
        #expect(recorder.states.isEmpty)
    }

    @Test func skipToNextMovesAndStopsAtQueueEnd() async throws {
        let (engine, _) = makeEngine()
        try await engine.setQueue(Self.tracks(2), startAt: 0, position: 20)
        try await engine.play()
        try await engine.skipToNext()
        #expect(currentTrackID(engine) == "t2")
        #expect(engine.playbackTime == 0)
        #expect(engine.state.status == .playing)

        try await engine.skipToNext()
        #expect(currentTrackID(engine) == "t2")
        #expect(engine.state.status == .stopped)
        #expect(engine.playbackTime == 0)

        // 从停止状态切走：有当前条目可播，变为暂停，不会自己开播。
        try await engine.skipToPrevious()
        #expect(currentTrackID(engine) == "t1")
        #expect(engine.state.status == .paused)
    }

    @Test func skipToPreviousAtQueueStartRestartsCurrent() async throws {
        let (engine, _) = makeEngine()
        try await engine.setQueue(Self.tracks(2), startAt: 0, position: 50)
        try await engine.skipToPrevious()
        #expect(currentTrackID(engine) == "t1")
        #expect(engine.playbackTime == 0)
    }

    @Test func skipsWrapAroundWithRepeatAll() async throws {
        let (engine, _) = makeEngine()
        try await engine.setQueue(Self.tracks(3), startAt: 2, position: 0)
        engine.setRepeatMode(.all)
        try await engine.skipToNext()
        #expect(currentTrackID(engine) == "t1")
        try await engine.skipToPrevious()
        #expect(currentTrackID(engine) == "t3")
    }

    @Test func manualSkipIgnoresRepeatOne() async throws {
        let (engine, _) = makeEngine()
        try await engine.setQueue(Self.tracks(2), startAt: 0, position: 0)
        engine.setRepeatMode(.one)
        try await engine.skipToNext()
        #expect(currentTrackID(engine) == "t2")
    }

    @Test func seekClampsAndRestartResets() async throws {
        let (engine, _) = makeEngine()
        try await engine.setQueue(Self.tracks(1), startAt: 0, position: 0)
        engine.seek(to: 500)
        #expect(engine.playbackTime == 100)
        engine.seek(to: -3)
        #expect(engine.playbackTime == 0)
        engine.seek(to: 42)
        engine.restartCurrentEntry()
        #expect(engine.playbackTime == 0)
    }

    /// SEEK2：模拟真机设置进度的语义——不串行化时较早的设置会最后落地、短时间内的后续设置被忽略（快速连拖失败的根因）；
    /// 串行化与合并后以最后一次为准、中间的目标不发出，切歌丢弃没发出的目标。
    @Test func deviceSeekSemanticsAndSequencing() async throws {
        // 乱序完成：第一次设置 400 ms 后才落地，第二次 50 ms
        let (outOfOrder, _) = makeEngine()
        let scheduler1 = ManualPlayerScheduler()
        try await outOfOrder.setQueue(Self.tracks(2), startAt: 0, position: 0)
        outOfOrder.simulateDeviceSeeks(
            scheduler: scheduler1, latencies: [.milliseconds(400), .milliseconds(50)], throttle: nil, sequencing: false
        )
        outOfOrder.seek(to: 70)
        outOfOrder.seek(to: 90)
        scheduler1.advance(by: .milliseconds(500))
        #expect(outOfOrder.playbackTime == 70)

        // 节流：短时间内多次设置只采用第一次
        let (throttled, _) = makeEngine()
        let scheduler2 = ManualPlayerScheduler()
        try await throttled.setQueue(Self.tracks(2), startAt: 0, position: 0)
        throttled.simulateDeviceSeeks(scheduler: scheduler2, latencies: [], throttle: .milliseconds(250), sequencing: false)
        throttled.seek(to: 70)
        scheduler2.advance(by: .milliseconds(100))
        throttled.seek(to: 90)
        scheduler2.advance(by: .milliseconds(500))
        #expect(throttled.playbackTime == 70)

        // 串行化与合并：最后一次为准，中间的不发出
        let (engine, _) = makeEngine()
        let scheduler = ManualPlayerScheduler()
        try await engine.setQueue(Self.tracks(2), startAt: 0, position: 0)
        engine.simulateDeviceSeeks(scheduler: scheduler, latencies: [.milliseconds(400), .milliseconds(50)], throttle: .milliseconds(250))
        engine.seek(to: 70)
        #expect(!engine.hasPendingSeek)
        engine.seek(to: 80)
        #expect(engine.hasPendingSeek)
        scheduler.advance(by: .milliseconds(100))
        engine.seek(to: 85)
        scheduler.advance(by: .milliseconds(100))
        engine.seek(to: 90)
        scheduler.advance(by: .seconds(2))
        #expect(engine.playbackTime == 90)
        #expect(engine.playerSeekTargets == [70, 90])
        #expect(engine.seekRequests == [70, 80, 85, 90])
        #expect(!engine.hasPendingSeek)

        // 切歌丢弃没发出的目标，进行中的设置之后落地也不再生效
        engine.seek(to: 30)
        engine.seek(to: 60)
        try await engine.skipToNext()
        scheduler.advance(by: .seconds(2))
        #expect(engine.playbackTime == 0)
        #expect(!engine.hasPendingSeek)
        #expect(engine.playerSeekTargets == [70, 90, 30])
    }

    @Test func callbacksOnlyForStateChanges() async throws {
        let (engine, recorder) = makeEngine()
        try await engine.setQueue(Self.tracks(2), startAt: 0, position: 0)
        engine.seek(to: 50)
        engine.restartCurrentEntry()
        engine.setRepeatMode(.off)
        engine.setShuffle(false)
        engine.refreshState()
        #expect(recorder.states.count == 1)

        engine.setRepeatMode(.all)
        #expect(recorder.states.count == 2)
        #expect(recorder.states.last?.repeatMode == .all)
        #expect(recorder.states.last == engine.state)
    }

    // MARK: 自动推进与重复

    @Test func advanceMovesToNextTrackAtEnd() async throws {
        let (engine, recorder) = makeEngine()
        try await engine.setQueue(Self.tracks(3), startAt: 0, position: 0)
        try await engine.play()
        engine.advance(by: 90)
        #expect(currentTrackID(engine) == "t1")
        #expect(engine.playbackTime == 90)
        #expect(recorder.states.count == 2)

        engine.advance(by: 15)
        #expect(currentTrackID(engine) == "t2")
        #expect(engine.playbackTime == 5)
        #expect(engine.state.status == .playing)
        #expect(recorder.states.count == 3)
    }

    @Test func advanceCanCrossSeveralTracks() async throws {
        let (engine, _) = makeEngine()
        try await engine.setQueue(Self.tracks(3), startAt: 0, position: 0)
        try await engine.play()
        engine.advance(by: 250)
        #expect(currentTrackID(engine) == "t3")
        #expect(engine.playbackTime == 50)
    }

    @Test func advanceStopsAtQueueEnd() async throws {
        let (engine, _) = makeEngine()
        try await engine.setQueue(Self.tracks(2), startAt: 1, position: 0)
        try await engine.play()
        engine.advance(by: 150)
        #expect(engine.state.status == .stopped)
        #expect(currentTrackID(engine) == "t2")
        #expect(engine.playbackTime == 0)
    }

    @Test func repeatOneLoopsCurrentTrack() async throws {
        let (engine, _) = makeEngine()
        try await engine.setQueue(Self.tracks(2), startAt: 0, position: 0)
        engine.setRepeatMode(.one)
        try await engine.play()
        engine.advance(by: 130)
        #expect(currentTrackID(engine) == "t1")
        #expect(engine.playbackTime == 30)
        #expect(engine.state.status == .playing)
    }

    @Test func repeatAllWrapsToQueueStart() async throws {
        let (engine, _) = makeEngine()
        try await engine.setQueue(Self.tracks(2), startAt: 1, position: 0)
        engine.setRepeatMode(.all)
        try await engine.play()
        engine.advance(by: 120)
        #expect(currentTrackID(engine) == "t1")
        #expect(engine.playbackTime == 20)
        #expect(engine.state.status == .playing)
    }

    @Test func advanceIgnoredWhenNotPlaying() async throws {
        let (engine, recorder) = makeEngine()
        try await engine.setQueue(Self.tracks(2), startAt: 0, position: 10)
        engine.advance(by: 200)
        #expect(currentTrackID(engine) == "t1")
        #expect(engine.playbackTime == 10)
        #expect(recorder.states.count == 1)
    }

    @Test func timerAdvancesOnlyWhilePlaying() async throws {
        let engine = MockPlaybackEngine(tickInterval: 0.01, autoAdvance: true)
        try await engine.setQueue(Self.tracks(1), startAt: 0, position: 0)
        try await Task.sleep(for: .milliseconds(50))
        #expect(engine.playbackTime == 0)

        try await engine.play()
        let deadline = ContinuousClock.now + .seconds(2)
        while engine.playbackTime == 0, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(engine.playbackTime > 0)

        engine.pause()
        let pausedTime = engine.playbackTime
        try await Task.sleep(for: .milliseconds(50))
        #expect(engine.playbackTime == pausedTime)
    }

    // MARK: 随机播放

    @Test func shuffleKeepsCurrentFirstAndRestoresOrder() async throws {
        let (engine, recorder) = makeEngine()
        try await engine.setQueue(Self.tracks(10), startAt: 3, position: 0)
        let original = engine.state.entries.map(\.id)

        engine.setShuffle(true)
        #expect(engine.state.shuffle)
        #expect(engine.state.currentIndex == 0)
        #expect(currentTrackID(engine) == "t4")
        #expect(Set(engine.state.entries.map(\.id)) == Set(original))
        #expect(engine.state.entries.map(\.id) != original)
        #expect(recorder.states.count == 2)

        engine.setShuffle(false)
        #expect(!engine.state.shuffle)
        #expect(engine.state.entries.map(\.id) == original)
        #expect(currentTrackID(engine) == "t4")
        #expect(recorder.states.count == 3)
    }

    @Test func shuffleRestoreAccountsForInsertAndRemove() async throws {
        let (engine, _) = makeEngine()
        try await engine.setQueue(Self.tracks(4), startAt: 0, position: 0)
        engine.setShuffle(true)

        try await engine.insert([Self.track(5)], at: .next)
        #expect(engine.state.entries[1].trackID == "t5")
        try await engine.insert([Self.track(6)], at: .last)
        #expect(engine.state.entries.last?.trackID == "t6")
        let removed = try #require(engine.state.entries.first { $0.trackID == "t2" })
        try engine.removeEntry(id: removed.id)

        engine.setShuffle(false)
        #expect(trackIDs(engine) == ["t1", "t5", "t3", "t4", "t6"])
        #expect(currentTrackID(engine) == "t1")
    }

    @Test func setQueueWithShuffleOnShufflesNewQueue() async throws {
        let (engine, _) = makeEngine()
        engine.setShuffle(true)
        try await engine.setQueue(Self.tracks(8), startAt: 5, position: 0)
        #expect(engine.state.shuffle)
        #expect(engine.state.currentIndex == 0)
        #expect(currentTrackID(engine) == "t6")
        engine.setShuffle(false)
        #expect(trackIDs(engine) == Self.tracks(8).map { Optional($0.id) })
        #expect(currentTrackID(engine) == "t6")
    }

    // MARK: 队列编辑

    @Test func insertNextAndLast() async throws {
        let (engine, recorder) = makeEngine()
        try await engine.setQueue(Self.tracks(3), startAt: 1, position: 0)
        try await engine.insert([Self.track(7), Self.track(8)], at: .next)
        #expect(trackIDs(engine) == ["t1", "t2", "t7", "t8", "t3"])
        try await engine.insert([Self.track(9)], at: .last)
        #expect(trackIDs(engine) == ["t1", "t2", "t7", "t8", "t3", "t9"])
        #expect(currentTrackID(engine) == "t2")
        #expect(engine.state.status == .paused)
        #expect(recorder.states.count == 3)
    }

    @Test func insertIntoEmptyQueuePreparesWithoutPlaying() async throws {
        let (engine, recorder) = makeEngine()
        try await engine.insert([Self.track(1), Self.track(2)], at: .next)
        #expect(trackIDs(engine) == ["t1", "t2"])
        #expect(currentTrackID(engine) == "t1")
        #expect(engine.state.status == .paused)
        #expect(recorder.states.count == 1)
    }

    @Test func insertSkipsUnplayableAndIgnoresEmptyInput() async throws {
        let (engine, recorder) = makeEngine()
        try await engine.setQueue(Self.tracks(1), startAt: 0, position: 0)
        try await engine.insert([], at: .last)
        await #expect(throws: PlayerError.notPlayable) {
            try await engine.insert([Self.track(5, playable: false)], at: .last)
        }
        #expect(recorder.states.count == 1)
        try await engine.insert([Self.track(5, playable: false), Self.track(6)], at: .last)
        #expect(trackIDs(engine) == ["t1", "t6"])
    }

    @Test func removeEntry() async throws {
        let (engine, _) = makeEngine()
        try await engine.setQueue(Self.tracks(4), startAt: 2, position: 0)
        let ids = engine.state.entries.map(\.id)
        try engine.removeEntry(id: ids[0])
        #expect(trackIDs(engine) == ["t2", "t3", "t4"])
        #expect(currentTrackID(engine) == "t3")
        #expect(throws: QueueEditError.cannotRemoveCurrentEntry) { try engine.removeEntry(id: ids[2]) }
        #expect(throws: QueueEditError.entryNotFound) { try engine.removeEntry(id: ids[0]) }
        #expect(trackIDs(engine) == ["t2", "t3", "t4"])
    }

    @Test func moveEntryClampsAndKeepsCurrent() async throws {
        let (engine, recorder) = makeEngine()
        try await engine.setQueue(Self.tracks(4), startAt: 1, position: 0)
        let ids = engine.state.entries.map(\.id)

        try engine.moveEntry(id: ids[3], toIndex: 0)
        #expect(trackIDs(engine) == ["t4", "t1", "t2", "t3"])
        #expect(currentTrackID(engine) == "t2")
        #expect(engine.state.currentIndex == 2)

        try engine.moveEntry(id: ids[1], toIndex: 99)
        #expect(trackIDs(engine) == ["t4", "t1", "t3", "t2"])
        #expect(engine.state.currentIndex == 3)

        let count = recorder.states.count
        try engine.moveEntry(id: ids[1], toIndex: 3)
        #expect(recorder.states.count == count)
        #expect(throws: QueueEditError.entryNotFound) { try engine.moveEntry(id: "missing", toIndex: 0) }
    }

    // MARK: 故障注入

    @Test func interruptionNeverResumesOnItsOwn() async throws {
        let (engine, _) = makeEngine()
        try await engine.setQueue(Self.tracks(1), startAt: 0, position: 0)
        try await engine.play()
        engine.simulateInterruption(began: true)
        #expect(engine.state.status == .interrupted)
        engine.simulateInterruption(began: false)
        #expect(engine.state.status == .paused)

        try await engine.play()
        engine.simulateInterruption(began: true)
        engine.simulateInterruption(began: false, shouldResume: true)
        #expect(engine.state.status == .playing)
    }

    @Test func interruptionWhilePausedIsIgnored() async throws {
        let (engine, recorder) = makeEngine()
        try await engine.setQueue(Self.tracks(1), startAt: 0, position: 0)
        engine.simulateInterruption(began: true)
        engine.simulateInterruption(began: false, shouldResume: true)
        #expect(engine.state.status == .paused)
        #expect(recorder.states.count == 1)
    }

    @Test func routeDisconnectPauses() async throws {
        let (engine, recorder) = makeEngine()
        try await engine.setQueue(Self.tracks(1), startAt: 0, position: 0)
        try await engine.play()
        engine.simulateRouteDisconnect()
        #expect(engine.state.status == .paused)
        engine.simulateRouteDisconnect()
        #expect(recorder.states.map(\.status) == [.paused, .playing, .paused])
    }

    @Test func remoteCommandsDriveState() async throws {
        let (engine, _) = makeEngine()
        try await engine.setQueue(Self.tracks(3), startAt: 0, position: 0)
        engine.simulateRemoteCommand(.play)
        #expect(engine.state.status == .playing)
        engine.simulateRemoteCommand(.next)
        #expect(currentTrackID(engine) == "t2")
        engine.simulateRemoteCommand(.previous)
        #expect(currentTrackID(engine) == "t1")
        engine.simulateRemoteCommand(.togglePlayPause)
        #expect(engine.state.status == .paused)
        engine.simulateRemoteCommand(.togglePlayPause)
        #expect(engine.state.status == .playing)
        engine.simulateRemoteCommand(.pause)
        #expect(engine.state.status == .paused)
    }

    @Test func remoteCommandsOnEmptyQueueDoNothing() {
        let (engine, recorder) = makeEngine()
        engine.simulateRemoteCommand(.play)
        engine.simulateRemoteCommand(.next)
        engine.simulateRemoteCommand(.togglePlayPause)
        #expect(engine.state == .empty)
        #expect(recorder.states.isEmpty)
    }

    @Test func failNextPlayFailsOnce() async throws {
        let (engine, recorder) = makeEngine()
        try await engine.setQueue(Self.tracks(1), startAt: 0, position: 0)
        engine.failNextPlay(with: .subscriptionRequired)
        await #expect(throws: PlayerError.subscriptionRequired) { try await engine.play() }
        #expect(engine.state.status == .paused)
        #expect(recorder.states.count == 1)

        try await engine.play()
        #expect(engine.state.status == .playing)
    }

    @Test func failedRemotePlayLeavesStateUnchanged() async throws {
        let (engine, _) = makeEngine()
        try await engine.setQueue(Self.tracks(1), startAt: 0, position: 0)
        engine.failNextPlay(with: .network)
        engine.simulateRemoteCommand(.play)
        #expect(engine.state.status == .paused)
    }

    @Test func failNextSetQueueKeepsPreviousQueue() async throws {
        let (engine, _) = makeEngine()
        try await engine.setQueue(Self.tracks(2), startAt: 1, position: 0)
        engine.failNextSetQueue(with: .network)
        await #expect(throws: PlayerError.network) {
            try await engine.setQueue(Self.tracks(5), startAt: 0, position: 0)
        }
        #expect(trackIDs(engine) == ["t1", "t2"])
        #expect(currentTrackID(engine) == "t2")
    }

    // MARK: 取消与竞争

    @Test func newerSetQueueSupersedesPendingOne() async throws {
        let engine = MockPlaybackEngine(autoAdvance: false)
        engine.resolveDelay = .milliseconds(50)
        let first = Task { try await engine.setQueue(Self.tracks(2), startAt: 0, position: 0) }
        try await Task.sleep(for: .milliseconds(10))
        try await engine.setQueue([Self.track(9)], startAt: 0, position: 0)
        await #expect(throws: CancellationError.self) { try await first.value }
        #expect(trackIDs(engine) == ["t9"])
    }

    @Test func setQueueSupersedesPendingInsert() async throws {
        let engine = MockPlaybackEngine(autoAdvance: false)
        try await engine.setQueue(Self.tracks(2), startAt: 0, position: 0)
        engine.resolveDelay = .milliseconds(50)
        let insert = Task { try await engine.insert([Self.track(5)], at: .last) }
        try await Task.sleep(for: .milliseconds(10))
        try await engine.setQueue([Self.track(9)], startAt: 0, position: 0)
        await #expect(throws: CancellationError.self) { try await insert.value }
        #expect(trackIDs(engine) == ["t9"])
    }

    @Test func cancelledSetQueueThrowsCancellation() async throws {
        let engine = MockPlaybackEngine(autoAdvance: false)
        engine.resolveDelay = .milliseconds(500)
        let task = Task { try await engine.setQueue(Self.tracks(2), startAt: 0, position: 0) }
        try await Task.sleep(for: .milliseconds(10))
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(engine.state == .empty)
    }
}
#endif
