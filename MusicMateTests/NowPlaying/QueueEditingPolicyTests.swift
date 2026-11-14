import Foundation
import MusicMateCore
import Testing
@testable import MusicMate

/// 电台播放时的界面规则（N1c）：哪些操作可用、队列说明、随机 / 重复的无障碍提示、电台标签与迷你播放条副标题。
@MainActor
struct QueueEditingPolicyTests {
    private static let station = StationItem(id: "ra.test", name: "测试电台")
    private static let liveStation = StationItem(id: "ra.live", name: "直播台", isLive: true)

    @Test func songListAllowsEveryOperation() {
        let policy = QueueEditingPolicy(station: nil)
        #expect(!policy.isStation)
        for operation in QueueEditingPolicy.Operation.allCases {
            #expect(policy.allows(operation), "普通列表应允许 \(operation)")
        }
        #expect(policy.allowsQueueEditing)
        #expect(policy.queueNote == nil)
        #expect(policy.insertUnavailableNote == nil)
        #expect(policy.playbackModesUnavailableHint == nil)
        #expect(policy.nowPlayingLabel == nil)
        #expect(policy.nowPlayingAccessibilityLabel == nil)
    }

    @Test func stationBlocksEditingInsertShuffleAndRepeat() {
        let policy = QueueEditingPolicy(station: Self.station)
        #expect(policy.isStation)
        for operation in QueueEditingPolicy.Operation.allCases {
            #expect(!policy.allows(operation), "电台不应允许 \(operation)")
        }
        #expect(!policy.allowsQueueEditing)
        #expect(policy.queueNote == "电台的曲目由 Apple Music 安排")
        #expect(policy.insertUnavailableNote == "正在播放电台，不能加入队列")
        #expect(policy.playbackModesUnavailableHint == "电台不支持随机和重复")
        #expect(policy.nowPlayingLabel == "正在播放电台：测试电台")
        #expect(policy.nowPlayingAccessibilityLabel == "正在播放电台：测试电台")
    }

    @Test func liveStationLabelMentionsLive() {
        let policy = QueueEditingPolicy(station: Self.liveStation)
        #expect(policy.nowPlayingLabel == "正在播放电台：直播台")
        #expect(policy.nowPlayingAccessibilityLabel == "正在播放电台：直播台，直播")
    }

    @Test func sampleContentIsNeverAStation() {
        #expect(NowPlayingContent.sample.station == nil)
        var stationSample = NowPlayingContent.sample
        stationSample.station = Self.station
        #expect(QueueEditingPolicy(station: stationSample.station).isStation)
    }

    @Test func miniPlayerSubtitleShowsStationName() throws {
        let track = TrackItem(
            id: "t1",
            ref: TrackRef(catalogId: "t1")!,
            title: "歌",
            artistName: "艺人",
            albumTitle: nil,
            duration: 180,
            artwork: nil,
            source: .catalog
        )
        let list = try #require(MiniPlayerBarState(nowPlaying: track, status: .playing, queueCount: 3, currentIndex: 0, repeatMode: .off))
        #expect(list.subtitle == "艺人")

        let station = try #require(MiniPlayerBarState(
            nowPlaying: track, status: .playing, queueCount: 3, currentIndex: 0, repeatMode: .off, stationName: "测试电台"
        ))
        #expect(station.subtitle == "艺人 · 测试电台")

        var anonymous = track
        anonymous.artistName = ""
        let noArtist = try #require(MiniPlayerBarState(
            nowPlaying: anonymous, status: .paused, queueCount: 1, currentIndex: 0, repeatMode: .off, stationName: "测试电台"
        ))
        #expect(noArtist.subtitle == "测试电台")
    }
}
