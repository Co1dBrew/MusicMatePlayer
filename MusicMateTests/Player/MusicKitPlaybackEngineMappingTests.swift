import AVFAudio
import Foundation
import MediaPlayer
import MusicKit
import MusicMateCore
import Testing
@testable import MusicMate

// AVFAudio 会带入 AudioToolbox 的同名类型 `MusicPlayer`，这里一律写全称 `MusicKit.MusicPlayer`。

@MainActor
struct MusicKitPlaybackEngineMappingTests {
    // MARK: 辅助

    private static func song(_ id: String, durationMillis: Int = 201_000) throws -> Song {
        let json = #"""
        {"id":"\#(id)","type":"songs","attributes":{"name":"Song \#(id)","artistName":"Artist \#(id)","durationInMillis":\#(durationMillis),"genreNames":["Pop"],"playParams":{"id":"\#(id)","kind":"song"}}}
        """#
        return try JSONDecoder().decode(Song.self, from: Data(json.utf8))
    }

    private static func track(_ number: Int, playable: Bool = true) -> TrackItem {
        TrackItem(
            id: "t\(number)",
            ref: TrackRef(catalogId: "\(number)")!,
            title: "Song \(number)",
            artistName: "Artist",
            isPlayable: playable,
            source: .catalog
        )
    }

    /// 按 `TrackItem.id` 查表的假解析器，行为与 `MusicKitItemResolving` 的约定一致。
    @MainActor
    private final class FakeResolver: MusicKitItemResolving {
        let songsByTrackID: [String: Song]
        let error: (any Error)?
        private(set) var requests: [[String]] = []

        init(songs: [String: Song], error: (any Error)? = nil) {
            self.songsByTrackID = songs
            self.error = error
        }

        func songs(for items: [TrackItem]) async throws -> [Song] {
            requests.append(items.map(\.id))
            if let error { throw error }
            let resolved = items.compactMap { songsByTrackID[$0.id] }
            if resolved.isEmpty, !items.isEmpty { throw MusicDataError.notFound }
            return resolved
        }

        func station(for item: StationItem) async throws -> Station {
            throw MusicDataError.notFound
        }
    }

    // MARK: 状态与模式

    @Test func statusMapping() {
        #expect(MusicKitPlaybackEngine.status(from: .stopped) == .stopped)
        #expect(MusicKitPlaybackEngine.status(from: .playing) == .playing)
        #expect(MusicKitPlaybackEngine.status(from: .paused) == .paused)
        #expect(MusicKitPlaybackEngine.status(from: .interrupted) == .interrupted)
        #expect(MusicKitPlaybackEngine.status(from: .seekingForward) == .seeking)
        #expect(MusicKitPlaybackEngine.status(from: .seekingBackward) == .seeking)
    }

    @Test func repeatModeMapping() {
        #expect(MusicKitPlaybackEngine.musicKitRepeatMode(.off) == MusicKit.MusicPlayer.RepeatMode.none)
        #expect(MusicKitPlaybackEngine.musicKitRepeatMode(.one) == MusicKit.MusicPlayer.RepeatMode.one)
        #expect(MusicKitPlaybackEngine.musicKitRepeatMode(.all) == MusicKit.MusicPlayer.RepeatMode.all)
        #expect(MusicKitPlaybackEngine.repeatMode(from: nil) == .off)
        #expect(MusicKitPlaybackEngine.repeatMode(from: MusicKit.MusicPlayer.RepeatMode.none) == .off)
        for mode in RepeatMode.allCases {
            #expect(MusicKitPlaybackEngine.repeatMode(from: MusicKitPlaybackEngine.musicKitRepeatMode(mode)) == mode)
        }
    }

    @Test func shuffleMapping() {
        #expect(!MusicKitPlaybackEngine.shuffle(from: nil))
        #expect(!MusicKitPlaybackEngine.shuffle(from: MusicKit.MusicPlayer.ShuffleMode.off))
        #expect(MusicKitPlaybackEngine.shuffle(from: MusicKit.MusicPlayer.ShuffleMode.songs))
        #expect(MusicKitPlaybackEngine.musicKitShuffleMode(true) == MusicKit.MusicPlayer.ShuffleMode.songs)
        #expect(MusicKitPlaybackEngine.musicKitShuffleMode(false) == MusicKit.MusicPlayer.ShuffleMode.off)
    }

    @Test func insertionPositionMapping() {
        #expect(MusicKitPlaybackEngine.insertionPosition(.next) == .afterCurrentEntry)
        #expect(MusicKitPlaybackEngine.insertionPosition(.last) == .tail)
    }

    @Test func engineEntryCopiesQueueEntry() throws {
        let entry = MusicKit.MusicPlayer.Queue.Entry(try Self.song("1440857781"))
        let mapped = MusicKitPlaybackEngine.engineEntry(from: entry, trackID: "t1")
        #expect(mapped.id == entry.id)
        #expect(mapped.trackID == "t1")
        #expect(mapped.title == entry.title)
        #expect(mapped.subtitle == entry.subtitle)
        #expect(mapped.duration == 201)
        #expect((mapped.artwork == nil) == (entry.artwork == nil))
    }

    // MARK: 错误

    @Test func mapsMediaPlayerErrors() {
        let cases: [(MPError.Code, PlayerError?)] = [
            (.permissionDenied, .notAuthorized),
            (.cloudServiceCapabilityMissing, .subscriptionRequired),
            (.networkConnectionFailed, .network),
            (.requestTimedOut, .network),
            (.notFound, .notPlayable),
            (.notSupported, .notPlayable),
            (.cancelled, nil),
            (.unknown, .unknown("\(MPErrorDomain)#0")),
        ]
        for (code, expected) in cases {
            let error = NSError(domain: MPErrorDomain, code: code.rawValue)
            #expect(MusicKitPlaybackEngine.mapError(error) == expected, "\(code)")
        }
    }

    @Test func mapsOtherErrors() {
        #expect(MusicKitPlaybackEngine.mapError(CancellationError()) == nil)
        #expect(MusicKitPlaybackEngine.mapError(URLError(.notConnectedToInternet)) == .network)
        #expect(MusicKitPlaybackEngine.mapError(URLError(.cancelled)) == nil)
        #expect(MusicKitPlaybackEngine.mapError(MusicDataError.notFound) == .notPlayable)
        #expect(MusicKitPlaybackEngine.mapError(MusicDataError.notAuthorized) == .notAuthorized)
        #expect(MusicKitPlaybackEngine.mapError(PlayerError.subscriptionRequired) == .subscriptionRequired)
        #expect(MusicKitPlaybackEngine.mapError(NSError(domain: "X", code: 3)) == .unknown("X#3"))
    }

    @Test func describesAudioSessionEvents() {
        func describe(_ name: Notification.Name, _ userInfo: [AnyHashable: Any]) -> String {
            MusicKitPlaybackEngine.describeAudioSessionEvent(Notification(name: name, object: nil, userInfo: userInfo))
        }
        let interruption = AVAudioSession.interruptionNotification
        #expect(describe(interruption, [AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.began.rawValue]) == "interruption began")
        #expect(describe(interruption, [AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.ended.rawValue]) == "interruption ended")
        #expect(describe(interruption, [:]) == "interruption")
        let reason = AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue
        #expect(describe(AVAudioSession.routeChangeNotification, [AVAudioSessionRouteChangeReasonKey: reason]) == "route change (reason \(reason))")
    }

    // MARK: 解析对齐

    @Test func resolveAlignedSkipsUnplayableWithoutRequesting() async throws {
        let resolver = FakeResolver(songs: ["t1": try Self.song("1"), "t2": try Self.song("2"), "t3": try Self.song("3")])
        let items = [Self.track(1), Self.track(2, playable: false), Self.track(3)]
        let result = try await MusicKitPlaybackEngine.resolveAligned(items, using: resolver)
        #expect(result.map { $0?.id.rawValue } == ["1", nil, "3"])
        #expect(resolver.requests == [["t1", "t3"]])
    }

    @Test func resolveAlignedFallsBackToPerItemOnPartialResult() async throws {
        let resolver = FakeResolver(songs: ["t1": try Self.song("1"), "t3": try Self.song("3")])
        let items = [Self.track(1), Self.track(2), Self.track(3)]
        let result = try await MusicKitPlaybackEngine.resolveAligned(items, using: resolver)
        #expect(result.map { $0?.id.rawValue } == ["1", nil, "3"])
        #expect(resolver.requests == [["t1", "t2", "t3"], ["t1"], ["t2"], ["t3"]])
    }

    @Test func resolveAlignedReturnsAllNilWhenNothingResolves() async throws {
        let resolver = FakeResolver(songs: [:])
        let result = try await MusicKitPlaybackEngine.resolveAligned([Self.track(1), Self.track(2)], using: resolver)
        #expect(result.map { $0?.id.rawValue } == [nil, nil])
        #expect(resolver.requests.count == 1)

        let unplayable = try await MusicKitPlaybackEngine.resolveAligned([Self.track(3, playable: false)], using: resolver)
        #expect(unplayable.count == 1)
        #expect(unplayable[0] == nil)
        #expect(resolver.requests.count == 1)
    }

    @Test func resolveAlignedRethrowsOtherErrors() async {
        let resolver = FakeResolver(songs: [:], error: MusicDataError.network)
        await #expect(throws: MusicDataError.network) {
            _ = try await MusicKitPlaybackEngine.resolveAligned([Self.track(1)], using: resolver)
        }
    }
}
