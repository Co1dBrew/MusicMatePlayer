import Foundation
import Testing
@testable import MusicMateCore

struct ListeningSessionTrackerTests {
    private static let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private static let songA = TrackRef(libraryId: "i.A", isrc: "USABC2600001")!
    private static let songB = TrackRef(catalogId: "1440857781")!

    private func at(_ seconds: TimeInterval) -> Date { Self.t0.addingTimeInterval(seconds) }

    @Test func naturalFinishAfterNinetyPercentIsCompleted() {
        var tracker = ListeningSessionTracker()
        #expect(tracker.handle(.started(Self.songA, duration: 200), at: at(0)) == nil)
        #expect(tracker.currentTrack == Self.songA)
        #expect(tracker.isPlaying)
        let event = tracker.handle(.finished, at: at(190))
        #expect(event == ListeningEvent(track: Self.songA, startAt: at(0), observedSeconds: 190, endReason: .completed))
        #expect(tracker.currentTrack == nil)
    }

    @Test func userNextAfterNinetyPercentCountsAsCompleted() {
        var tracker = ListeningSessionTracker()
        _ = tracker.handle(.started(Self.songA, duration: 200), at: at(0))
        #expect(tracker.handle(.skippedToNext, at: at(185))?.endReason == .completed)
    }

    @Test func userNextIsSkippedUnderThirtySecondsOrHalfTheDuration() {
        var tracker = ListeningSessionTracker()
        _ = tracker.handle(.started(Self.songA, duration: 200), at: at(0))
        #expect(tracker.handle(.skippedToNext, at: at(20))?.endReason == .skipped)

        _ = tracker.handle(.started(Self.songA, duration: 600), at: at(100))
        #expect(tracker.handle(.skippedToNext, at: at(300))?.endReason == .skipped) // 200 秒 < 50%

        _ = tracker.handle(.started(Self.songA, duration: 200), at: at(1_000))
        #expect(tracker.handle(.skippedToNext, at: at(1_120))?.endReason == .switched) // ≥ 30 秒且 ≥ 50%
    }

    @Test func otherUserSwitchesAreSwitched() {
        var tracker = ListeningSessionTracker()
        _ = tracker.handle(.started(Self.songA, duration: 200), at: at(0))
        #expect(tracker.handle(.skippedToPrevious, at: at(10))?.endReason == .switched) // 上一首不算跳过

        _ = tracker.handle(.started(Self.songA, duration: 200), at: at(20))
        let ended = tracker.handle(.started(Self.songB, duration: nil), at: at(80))
        #expect(ended == ListeningEvent(track: Self.songA, startAt: at(20), observedSeconds: 60, endReason: .switched))
        #expect(tracker.currentTrack == Self.songB)
    }

    @Test func pausedTimeIsNotCounted() {
        var tracker = ListeningSessionTracker()
        _ = tracker.handle(.started(Self.songA, duration: 300), at: at(0))
        _ = tracker.handle(.paused, at: at(60))
        _ = tracker.handle(.paused, at: at(90)) // 重复暂停不影响
        #expect(!tracker.isPlaying)
        _ = tracker.handle(.resumed, at: at(1_000))
        _ = tracker.handle(.resumed, at: at(1_100)) // 重复继续不重置计时
        let event = tracker.handle(.finished, at: at(1_240))
        #expect(event?.observedSeconds == 300)
        #expect(event?.endReason == .completed)
        #expect(event?.startAt == at(0))
    }

    @Test func interruptionWithoutResumeIsInterrupted() {
        var tracker = ListeningSessionTracker()
        _ = tracker.handle(.started(Self.songA, duration: 200), at: at(0))
        _ = tracker.handle(.interrupted, at: at(50))
        let event = tracker.handle(.skippedToNext, at: at(500))
        #expect(event?.endReason == .interrupted)
        #expect(event?.observedSeconds == 50)

        _ = tracker.handle(.started(Self.songA, duration: 200), at: at(600))
        _ = tracker.handle(.interrupted, at: at(640))
        #expect(tracker.handle(.enteredBackground, at: at(900))?.endReason == .interrupted)
    }

    @Test func resumedInterruptionCountsAsNormalPlayback() {
        var tracker = ListeningSessionTracker()
        _ = tracker.handle(.started(Self.songA, duration: 160), at: at(0))
        _ = tracker.handle(.interrupted, at: at(30))
        _ = tracker.handle(.resumed, at: at(90))
        let event = tracker.handle(.skippedToNext, at: at(150))
        #expect(event?.observedSeconds == 90) // 30 + 60
        #expect(event?.endReason == .switched) // ≥ 30 秒且 ≥ 50%
    }

    @Test func backgroundOrTerminationEndsTheSession() {
        var tracker = ListeningSessionTracker()
        _ = tracker.handle(.started(Self.songA, duration: 200), at: at(0))
        #expect(tracker.handle(.enteredBackground, at: at(40))?.endReason == .interrupted)
        #expect(tracker.currentTrack == nil)
        #expect(tracker.handle(.finished, at: at(200)) == nil) // 会话已结束，后续事件忽略

        _ = tracker.handle(.started(Self.songA, duration: 200), at: at(300))
        #expect(tracker.handle(.terminated, at: at(490))?.endReason == .completed)
    }

    @Test func sessionsShorterThanTwoSecondsAreNotRecorded() {
        var tracker = ListeningSessionTracker()
        _ = tracker.handle(.started(Self.songA, duration: 200), at: at(0))
        _ = tracker.handle(.paused, at: at(1))
        _ = tracker.handle(.resumed, at: at(60))
        #expect(tracker.handle(.skippedToNext, at: at(60.5)) == nil) // 共 1.5 秒

        _ = tracker.handle(.started(Self.songA, duration: 200), at: at(100))
        #expect(tracker.handle(.started(Self.songB, duration: 200), at: at(102))?.observedSeconds == 2)
    }

    @Test func unknownDurationUsesOnlyTheThirtySecondRule() {
        var tracker = ListeningSessionTracker()
        _ = tracker.handle(.started(Self.songB, duration: nil), at: at(0))
        #expect(tracker.handle(.skippedToNext, at: at(29))?.endReason == .skipped)

        _ = tracker.handle(.started(Self.songB, duration: nil), at: at(100))
        #expect(tracker.handle(.skippedToNext, at: at(140))?.endReason == .switched)

        _ = tracker.handle(.started(Self.songB, duration: nil), at: at(200))
        #expect(tracker.handle(.finished, at: at(205))?.endReason == .completed)
    }

    @Test func naturalFinishBelowNinetyPercentIsSwitched() {
        var tracker = ListeningSessionTracker()
        _ = tracker.handle(.started(Self.songA, duration: 200), at: at(0))
        #expect(tracker.handle(.finished, at: at(40))?.endReason == .switched)
    }

    @Test func inputsWithoutSessionAreIgnored() {
        var tracker = ListeningSessionTracker()
        let inputs: [ListeningSessionTracker.Input] = [
            .paused, .resumed, .interrupted, .skippedToNext, .skippedToPrevious, .finished, .enteredBackground, .terminated,
        ]
        for input in inputs {
            #expect(tracker.handle(input, at: at(10)) == nil)
        }
        #expect(tracker.currentTrack == nil)
        #expect(!tracker.isPlaying)
    }
}
