import Foundation
import MusicMateCore
import Testing
@testable import MusicMate

// MARK: - 测试辅助

/// 手动拨动的时钟（整秒起点，时长计算精确）。
@MainActor
private final class ManualClock {
    var now = Date(timeIntervalSinceReferenceDate: Date.now.timeIntervalSinceReferenceDate.rounded())

    func advance(_ seconds: TimeInterval) {
        now += seconds
    }
}

/// 记录器与它的依赖：临时目录里的偏好存储与真实 `ListeningLogStore`、手动时钟。
@MainActor
private struct RecorderHarness {
    let clock: ManualClock
    let store: JSONFileStore
    let logDirectory: URL
    let recorder: ListeningRecorder

    init(enabled: Bool = true, preferences: AppPreferences? = nil) {
        let root = URL.temporaryDirectory
            .appending(path: "ListeningRecorderTests/\(UUID().uuidString)", directoryHint: .isDirectory)
        let clock = ManualClock()
        let store = JSONFileStore(directory: root.appending(path: "Store", directoryHint: .isDirectory))
        if let preferences { try? store.save(preferences, forKey: .preferences) }
        let logDirectory = root.appending(path: "ListeningLog", directoryHint: .isDirectory)
        self.clock = clock
        self.store = store
        self.logDirectory = logDirectory
        recorder = ListeningRecorder(
            logStore: ListeningLogStore(directory: logDirectory),
            store: store,
            log: AppLog(),
            now: { clock.now }
        )
        if enabled { recorder.setEnabled(true) }
    }

    func events() async -> [ListeningEvent] {
        await recorder.events(since: .distantPast)
    }
}

private func song(_ number: Int) -> TrackItem {
    TrackItem(
        id: "t\(number)",
        ref: TrackRef(catalogId: "c\(number)")!,
        title: "Song \(number)",
        artistName: "Artist",
        duration: 300,
        source: .catalog
    )
}

// MARK: - 测试

@MainActor
struct ListeningRecorderTests {
    @Test func offByDefaultRecordsNothingAndNeverTouchesDisk() async {
        let harness = RecorderHarness(enabled: false)
        #expect(!harness.recorder.isEnabled)
        #expect(harness.recorder.isAvailable)
        harness.recorder.handle(.started(song(1), duration: 300))
        harness.clock.advance(60)
        harness.recorder.handle(.skippedToNext)
        harness.recorder.sceneDidEnterBackground(isPlaying: false)
        #expect(await harness.recorder.eventCount() == 0)
        #expect(!FileManager.default.fileExists(atPath: harness.logDirectory.path(percentEncoded: false)))
    }

    @Test func enablingKeepsOtherPreferencesAndIsReadAtLaunch() {
        var preferences = AppPreferences.default
        preferences.hasCompletedOnboarding = true
        let harness = RecorderHarness(enabled: false, preferences: preferences)
        harness.recorder.setEnabled(true)
        let saved = harness.store.load(AppPreferences.self, forKey: .preferences)
        #expect(saved?.listeningLogEnabled == true)
        #expect(saved?.hasCompletedOnboarding == true)
        // 下次启动：新建的记录器从偏好读到已开启。
        #expect(ListeningRecorder(logStore: nil, store: harness.store, log: AppLog()).isEnabled)
    }

    @Test func playThenNextWritesASkippedEvent() async {
        let harness = RecorderHarness()
        let start = harness.clock.now
        harness.recorder.handle(.started(song(1), duration: 300))
        harness.clock.advance(10)
        harness.recorder.handle(.skippedToNext)
        harness.recorder.handle(.started(song(2), duration: 300))
        #expect(await harness.events() == [
            ListeningEvent(track: song(1).ref, startAt: start, observedSeconds: 10, endReason: .skipped),
        ])
    }

    @Test func naturalAdvanceAndStopFollowTheCompletionRule() async {
        let harness = RecorderHarness()
        harness.recorder.handle(.started(song(1), duration: 100))
        harness.clock.advance(95)
        // ≥ 90% → completed
        harness.recorder.handle(.advanced(to: song(2), duration: 100))
        harness.clock.advance(50)
        // 已知时长、不足 90% 就换曲（多半拖过进度）→ switched
        harness.recorder.handle(.advanced(to: song(3), duration: nil))
        harness.clock.advance(40)
        // 时长未知、队列播完 → completed
        harness.recorder.handle(.stopped)
        let events = await harness.events()
        #expect(events.map(\.track) == [song(1).ref, song(2).ref, song(3).ref])
        #expect(events.map(\.observedSeconds) == [95, 50, 40])
        #expect(events.map(\.endReason) == [.completed, .switched, .completed])
    }

    @Test func interruptionWithoutResumeIsRecordedAsInterrupted() async {
        let harness = RecorderHarness()
        harness.recorder.handle(.started(song(1), duration: 300))
        harness.clock.advance(20)
        harness.recorder.handle(.interrupted)
        harness.clock.advance(30) // 打断期间不计时
        harness.recorder.handle(.resumed(song(1), duration: 300))
        harness.clock.advance(10)
        harness.recorder.handle(.interrupted)
        harness.clock.advance(5)
        harness.recorder.handle(.skippedToNext)
        let events = await harness.events()
        #expect(events.map(\.observedSeconds) == [30])
        #expect(events.map(\.endReason) == [.interrupted])
    }

    @Test func placeholderEntriesAreNotRecorded() async {
        let harness = RecorderHarness()
        let id = PlayerCoordinator.unknownTrackPrefix + "entry-1"
        let placeholder = TrackItem(id: id, ref: TrackRef(libraryId: id)!, title: "?", artistName: "", duration: 100, source: .catalog)
        harness.recorder.handle(.started(placeholder, duration: 100))
        harness.clock.advance(100)
        harness.recorder.handle(.advanced(to: song(1), duration: 300))
        harness.clock.advance(10)
        harness.recorder.handle(.stopped)
        #expect(await harness.events().map(\.track) == [song(1).ref])
    }

    @Test func disablingDiscardsTheSessionInProgress() async {
        let harness = RecorderHarness()
        harness.recorder.handle(.started(song(1), duration: 300))
        harness.clock.advance(30)
        harness.recorder.setEnabled(false)
        #expect(harness.store.load(AppPreferences.self, forKey: .preferences)?.listeningLogEnabled == false)
        harness.recorder.handle(.skippedToNext)
        harness.recorder.handle(.started(song(2), duration: 300))
        harness.clock.advance(30)
        #expect(await harness.recorder.eventCount() == 0)

        // 重新开启：从下一次开始 / 继续播放算起。
        harness.recorder.setEnabled(true)
        harness.recorder.handle(.paused)
        harness.recorder.handle(.resumed(song(2), duration: 300))
        harness.clock.advance(5)
        harness.recorder.handle(.skippedToNext)
        let events = await harness.events()
        #expect(events.map(\.track) == [song(2).ref])
        #expect(events.map(\.observedSeconds) == [5])
    }

    // MARK: 后台

    @Test func playingInBackgroundKeepsRecording() async {
        let harness = RecorderHarness()
        harness.recorder.handle(.started(song(1), duration: 300))
        harness.clock.advance(10)
        harness.recorder.sceneDidEnterBackground(isPlaying: true)
        harness.clock.advance(20)
        harness.recorder.handle(.advanced(to: song(2), duration: 300)) // 后台里自动下一首
        harness.clock.advance(15)
        harness.recorder.sceneDidBecomeActive()
        harness.recorder.handle(.skippedToNext)
        let events = await harness.events()
        #expect(events.map(\.observedSeconds) == [30, 15])
        #expect(events.map(\.endReason) == [.switched, .skipped])
    }

    @Test func enteringBackgroundWhileNotPlayingEndsTheSession() async {
        let harness = RecorderHarness()
        let start = harness.clock.now
        harness.recorder.handle(.started(song(1), duration: 300))
        harness.clock.advance(40)
        harness.recorder.handle(.paused)
        harness.clock.advance(60)
        harness.recorder.sceneDidEnterBackground(isPlaying: false)
        #expect(await harness.events() == [
            ListeningEvent(track: song(1).ref, startAt: start, observedSeconds: 40, endReason: .interrupted),
        ])
    }

    @Test func pauseInBackgroundEndsAtOnceAndResumeStartsANewSession() async {
        let harness = RecorderHarness()
        harness.recorder.handle(.started(song(1), duration: 300))
        harness.clock.advance(10)
        harness.recorder.sceneDidEnterBackground(isPlaying: true)
        harness.clock.advance(20)
        harness.recorder.handle(.paused)
        #expect(await harness.recorder.eventCount() == 1)

        harness.clock.advance(100)
        let resumedAt = harness.clock.now
        harness.recorder.sceneDidBecomeActive()
        harness.recorder.handle(.resumed(song(1), duration: 300)) // 会话已结束 → 新会话
        harness.clock.advance(15)
        harness.recorder.handle(.paused) // 前台暂停不结束
        #expect(await harness.recorder.eventCount() == 1)
        harness.recorder.handle(.skippedToNext)
        let events = await harness.events()
        #expect(events.map(\.observedSeconds) == [30, 15])
        #expect(events.map(\.endReason) == [.interrupted, .skipped])
        #expect(events.last?.startAt == resumedAt)
    }

    @Test func interruptionInBackgroundEndsAtOnceAndResumeStartsANewSession() async {
        let harness = RecorderHarness()
        let start = harness.clock.now
        harness.recorder.handle(.started(song(1), duration: 300))
        harness.clock.advance(10)
        harness.recorder.sceneDidEnterBackground(isPlaying: true)
        harness.clock.advance(20)
        harness.recorder.handle(.interrupted) // 后台播放中来电：立即写出，不等恢复
        #expect(await harness.events() == [
            ListeningEvent(track: song(1).ref, startAt: start, observedSeconds: 30, endReason: .interrupted),
        ])

        harness.clock.advance(60) // 通话中
        let resumedAt = harness.clock.now
        harness.recorder.handle(.resumed(song(1), duration: 300)) // 通话结束系统恢复播放（仍在后台）→ 新会话
        harness.clock.advance(15)
        harness.recorder.handle(.skippedToNext)
        let events = await harness.events()
        #expect(events.map(\.observedSeconds) == [30, 15])
        #expect(events.map(\.endReason) == [.interrupted, .skipped])
        #expect(events.last?.startAt == resumedAt)
    }

    // MARK: 清除与不可用

    @Test func clearAllDeletesEventsAndDropsTheSessionInProgress() async throws {
        let harness = RecorderHarness()
        harness.recorder.handle(.started(song(1), duration: 300))
        harness.clock.advance(10)
        harness.recorder.handle(.advanced(to: song(2), duration: 300))
        harness.clock.advance(50)
        #expect(await harness.recorder.eventCount() == 1)
        try harness.store.save(DailyRecommendationsCache(), forKey: .dailyRecommendations)
        try harness.store.save(PersonalStreamMemory().recording([song(1).ref]), forKey: .guessYouLikeMemory)

        try await harness.recorder.clearAll()
        #expect(await harness.recorder.eventCount() == 0)
        // 由收听日志算出的每日推荐缓存、“猜你喜欢”的跨会话记忆一并删除。
        #expect(!harness.store.exists(forKey: .dailyRecommendations))
        #expect(!harness.store.exists(forKey: .guessYouLikeMemory))
        harness.recorder.handle(.stopped) // 清除前开始的会话已丢弃
        #expect(await harness.recorder.eventCount() == 0)

        harness.recorder.handle(.started(song(3), duration: 300))
        harness.clock.advance(5)
        harness.recorder.handle(.stopped)
        #expect(await harness.events().map(\.track) == [song(3).ref])
        #expect(harness.recorder.lastErrorCode == nil)
    }

    @Test func changeTokenAdvancesAfterClearingAndToggling() async throws {
        let root = URL.temporaryDirectory
            .appending(path: "ListeningRecorderTests/\(UUID().uuidString)", directoryHint: .isDirectory)
        let recorder = ListeningRecorder(
            logStore: ListeningLogStore(directory: root.appending(path: "ListeningLog", directoryHint: .isDirectory)),
            store: JSONFileStore(directory: root.appending(path: "Store", directoryHint: .isDirectory)),
            log: AppLog()
        )
        let start = recorder.changeToken
        recorder.setEnabled(true)
        #expect(recorder.changeToken == start + 1)
        recorder.setEnabled(true)  // 开关没变：不计
        #expect(recorder.changeToken == start + 1)
        try await recorder.clearAll()
        #expect(recorder.changeToken == start + 2)
        recorder.setEnabled(false)
        #expect(recorder.changeToken == start + 3)
    }

    @Test func unavailableLogRecordsNothing() async throws {
        let directory = URL.temporaryDirectory
            .appending(path: "ListeningRecorderTests/\(UUID().uuidString)", directoryHint: .isDirectory)
        let recorder = ListeningRecorder(logStore: nil, store: JSONFileStore(directory: directory), log: AppLog())
        #expect(!recorder.isAvailable)
        recorder.setEnabled(true)
        recorder.handle(.started(song(1), duration: 300))
        recorder.handle(.stopped)
        #expect(await recorder.events(since: .distantPast).isEmpty)
        #expect(await recorder.eventCount() == 0)
        try await recorder.clearAll()
    }
}
