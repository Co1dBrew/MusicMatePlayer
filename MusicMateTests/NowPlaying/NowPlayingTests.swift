import CoreGraphics
import Foundation
import MusicMateCore
import SwiftUI
import Testing
@testable import MusicMate

/// 记录正在播放页发给协调器的命令。
@MainActor
private final class CommandSpy: NowPlayingCommandSink {
    enum Call: Equatable {
        case togglePlayPause
        case skipToNext
        case skipToPrevious
        case retry
        case seek(TimeInterval)
        case toggleShuffle
        case cycleRepeat
        case remove(String)
        case move(IndexSet, Int)
        case playEntry(String)
    }

    private(set) var calls: [Call] = []

    func togglePlayPause() async { calls.append(.togglePlayPause) }
    func skipToNext() async { calls.append(.skipToNext) }
    func skipToPrevious() async { calls.append(.skipToPrevious) }
    func retry() async { calls.append(.retry) }
    func seek(to time: TimeInterval) { calls.append(.seek(time)) }
    func toggleShuffle() { calls.append(.toggleShuffle) }
    func cycleRepeat() { calls.append(.cycleRepeat) }
    func removeFromQueue(_ item: QueueItem) { calls.append(.remove(item.entryID)) }
    func moveQueue(from source: IndexSet, to destination: Int) { calls.append(.move(source, destination)) }
    func playEntry(id entryID: String) async { calls.append(.playEntry(entryID)) }
}

private func isPlaceholder(_ artwork: ArtworkSource?) -> Bool {
    if case .placeholder? = artwork { return true }
    return false
}

@MainActor
struct NowPlayingTests {
    // MARK: 形态

    @Test func formFollowsHorizontalSizeClassUnlessFoldIsProvided() {
        #expect(NowPlayingForm.resolve(horizontalSizeClass: .compact, availableWidth: 393, halfFold: nil) == .compact)
        #expect(NowPlayingForm.resolve(horizontalSizeClass: .regular, availableWidth: 1032, halfFold: nil) == .wide)
        #expect(NowPlayingForm.resolve(horizontalSizeClass: nil, availableWidth: 1032, halfFold: nil) == .wide)
        let fold = HalfFoldInfo(creaseFrame: CGRect(x: 0, y: 400, width: 800, height: 20), orientation: .horizontal)
        #expect(NowPlayingForm.resolve(horizontalSizeClass: .compact, availableWidth: 393, halfFold: fold) == .halfFold(fold))
        #expect(NowPlayingForm.resolve(horizontalSizeClass: .regular, availableWidth: 1032, halfFold: fold) == .halfFold(fold))
    }

    @Test func injectedFoldIsConvertedToLocalCoordinates() throws {
        let container = CGRect(x: 0, y: 50, width: 800, height: 1000)
        let global = HalfFoldInfo(creaseFrame: CGRect(x: 0, y: 540, width: 800, height: 20), orientation: .horizontal)
        let local = try #require(global.localized(to: container))
        #expect(local.creaseFrame == CGRect(x: 0, y: 490, width: 800, height: 20))
        #expect(local.orientation == .horizontal)
        // 折痕不在本页内、或只贴着边缘：不算半折。
        let outside = HalfFoldInfo(creaseFrame: CGRect(x: 0, y: 2000, width: 800, height: 20), orientation: .horizontal)
        #expect(outside.localized(to: container) == nil)
        let edge = HalfFoldInfo(creaseFrame: CGRect(x: 0, y: 40, width: 800, height: 20), orientation: .horizontal)
        #expect(edge.localized(to: container) == nil)
    }

    @Test(arguments: [HalfFoldInfo.Orientation.horizontal, .vertical])
    func halfFoldRegionsNeverTouchCrease(_ orientation: HalfFoldInfo.Orientation) {
        let size = CGSize(width: 1000, height: 800)
        let crease = orientation == .horizontal
            ? CGRect(x: 0, y: 390, width: 1000, height: 20)
            : CGRect(x: 480, y: 0, width: 40, height: 800)
        let layout = HalfFoldLayout(container: size, fold: HalfFoldInfo(creaseFrame: crease, orientation: orientation), gap: 12)
        let bounds = CGRect(origin: .zero, size: size)
        #expect(!layout.controlsRegion.intersects(crease))
        #expect(!layout.artworkRegion.intersects(crease))
        #expect(!layout.controlsRegion.isEmpty)
        #expect(bounds.contains(layout.controlsRegion))
        #expect(bounds.contains(layout.artworkRegion))
        if orientation == .horizontal {
            #expect(layout.artworkRegion.maxY == crease.minY - 12)
            #expect(layout.controlsRegion.minY == crease.maxY + 12)
            #expect(layout.controlsRegion.maxY == size.height)
        } else {
            #expect(layout.artworkRegion.maxX == crease.minX - 12)
            #expect(layout.controlsRegion.minX == crease.maxX + 12)
            #expect(layout.controlsRegion.maxX == size.width)
        }
    }

    @Test func creaseNearEdgeStillKeepsControlsOffCrease() {
        let crease = CGRect(x: 0, y: 770, width: 400, height: 24)
        let layout = HalfFoldLayout(
            container: CGSize(width: 400, height: 800),
            fold: HalfFoldInfo(creaseFrame: crease, orientation: .horizontal),
            gap: 12
        )
        #expect(!layout.controlsRegion.intersects(crease))
        #expect(!layout.artworkRegion.intersects(crease))
        #expect(layout.controlsRegion.height == 0)
        #expect(layout.artworkRegion.height == 758)
    }

    @Test func simulatedFoldSplitsContainerInHalf() {
        let portrait = HalfFoldInfo.simulated(in: CGRect(x: 0, y: 0, width: 400, height: 800))
        #expect(portrait.orientation == .horizontal)
        #expect(portrait.creaseFrame.midY == 400)
        let landscape = HalfFoldInfo.simulated(in: CGRect(x: 0, y: 0, width: 1200, height: 800))
        #expect(landscape.orientation == .vertical)
        #expect(landscape.creaseFrame.midX == 600)
        let layout = HalfFoldLayout(container: CGSize(width: 1200, height: 800), fold: landscape)
        #expect(!layout.controlsRegion.intersects(landscape.creaseFrame))
        #expect(layout.controlsRegion.width > 500)
    }

    // MARK: 时间与进度

    @Test func timeFormatting() {
        #expect(NowPlayingTimeFormatter.string(from: nil) == "--:--")
        #expect(NowPlayingTimeFormatter.string(from: .nan) == "--:--")
        #expect(NowPlayingTimeFormatter.string(from: .infinity) == "--:--")
        #expect(NowPlayingTimeFormatter.string(from: 0) == "0:00")
        #expect(NowPlayingTimeFormatter.string(from: 5.9) == "0:05")
        #expect(NowPlayingTimeFormatter.string(from: 65) == "1:05")
        #expect(NowPlayingTimeFormatter.string(from: 600) == "10:00")
        #expect(NowPlayingTimeFormatter.string(from: 3725) == "1:02:05")
        #expect(NowPlayingTimeFormatter.string(from: -3) == "0:00")
        #expect(NowPlayingTimeFormatter.remaining(position: 65, duration: 200) == "-2:15")
        #expect(NowPlayingTimeFormatter.remaining(position: 300, duration: 200) == "-0:00")
        #expect(NowPlayingTimeFormatter.remaining(position: 65, duration: nil) == "--:--")
        #expect(NowPlayingTimeFormatter.spoken(nil) == String(localized: "未知"))
        #expect(!NowPlayingTimeFormatter.spoken(75).isEmpty)
    }

    @Test func draggingOnlyUpdatesDisplayAndSeeksOnceOnRelease() {
        let spy = CommandSpy()
        let actions = NowPlayingActions(mode: .live, sink: spy)
        var scrubber = ProgressScrubber()

        #expect(scrubber.editingChanged(true, currentPosition: 30) == nil)
        #expect(scrubber.isDragging)
        for value in [40.0, 70, 95] {
            if let target = scrubber.valueChanged(to: value) { actions.seek(to: target) }
        }
        #expect(spy.calls.isEmpty)
        #expect(scrubber.displayedPosition(playerPosition: 31) == 95)

        if let target = scrubber.editingChanged(false, currentPosition: 95) { actions.seek(to: target) }
        #expect(spy.calls == [.seek(95)])
        #expect(scrubber.editingChanged(false, currentPosition: 95) == nil)
        #expect(scrubber.displayedPosition(playerPosition: 31) == 31)
        #expect(spy.calls.count == 1)
    }

    @Test func accessibilityAdjustmentSeeksImmediately() {
        var scrubber = ProgressScrubber()
        #expect(scrubber.valueChanged(to: 50) == 50)
        #expect(!scrubber.isDragging)
    }

    // MARK: 命令

    @Test func playbackCommandsDelegateToCoordinator() async {
        let spy = CommandSpy()
        let actions = NowPlayingActions(mode: .live, sink: spy)
        #expect(actions.isInteractive)
        await actions.togglePlayPause()
        await actions.skipToNext()
        await actions.skipToPrevious()
        await actions.retry()
        actions.seek(to: 12)
        actions.toggleShuffle()
        actions.cycleRepeat()
        #expect(spy.calls == [.togglePlayPause, .skipToNext, .skipToPrevious, .retry, .seek(12), .toggleShuffle, .cycleRepeat])
    }

    @Test func queueEditsDelegateToCoordinatorWithFullQueueIndices() async {
        let spy = CommandSpy()
        let actions = NowPlayingActions(mode: .live, sink: spy)
        let item = NowPlayingContent.sample.queue[2]
        actions.remove(item)
        // 当前曲目在 0，“接下来”从完整队列的 1 开始。
        actions.moveUpcoming(from: [0], to: 3, upcomingStart: 1)
        // 队列里点歌：按条目 id 交给协调器跳转。
        await actions.play(item)
        #expect(spy.calls == [.remove(item.entryID), .move([1], 4), .playEntry(item.entryID)])
    }

    @Test func upcomingIndicesMapToFullQueue() {
        #expect(QueueIndexMapping.upcomingStart(currentIndex: nil, count: 5) == 0)
        #expect(QueueIndexMapping.upcomingStart(currentIndex: 2, count: 5) == 3)
        #expect(QueueIndexMapping.upcomingStart(currentIndex: 4, count: 5) == 5)
        let moved = QueueIndexMapping.fullQueueMove(from: [0, 2], to: 4, upcomingStart: 3)
        #expect(moved.source == IndexSet([3, 5]))
        #expect(moved.destination == 7)
    }

    // MARK: 示例内容

    @Test func sampleModeNeverTriggersCommands() async {
        let spy = CommandSpy()
        let actions = NowPlayingActions(mode: .sample(.sample), sink: spy)
        #expect(!actions.isInteractive)
        await actions.togglePlayPause()
        await actions.skipToNext()
        await actions.skipToPrevious()
        await actions.retry()
        actions.seek(to: 10)
        actions.toggleShuffle()
        actions.cycleRepeat()
        actions.remove(NowPlayingContent.sample.queue[1])
        actions.moveUpcoming(from: [0], to: 2, upcomingStart: 1)
        await actions.play(NowPlayingContent.sample.queue[1])
        #expect(spy.calls.isEmpty)
    }

    @Test func sampleContentUsesPlaceholdersAndIsPaused() throws {
        let sample = NowPlayingContent.sample
        let track = try #require(sample.track)
        #expect(isPlaceholder(track.artwork))
        #expect(sample.queue.allSatisfy { isPlaceholder($0.track.artwork) })
        #expect(sample.status == .paused)
        #expect(sample.currentIndex == 0)
        #expect(sample.queue.first?.track == track)
        #expect(sample.duration != nil)
    }

    // MARK: 状态与调试钩子

    @Test func statusMessages() {
        #expect(NowPlayingStatusMessage(status: .playing) == nil)
        #expect(NowPlayingStatusMessage(status: .paused) == nil)
        #expect(NowPlayingStatusMessage(status: .idle) == nil)
        #expect(NowPlayingStatusMessage(status: .loading)?.showsProgress == true)
        #expect(NowPlayingStatusMessage(status: .interrupted) != nil)
        let failed = NowPlayingStatusMessage(status: .failed(.network))
        #expect(failed?.showsRetry == (PlayerError.network.recoveryAction == .retry))
        // 失败条的文案经 `PlayerErrorMessage`：开播电台没有订阅时用电台的说法，歌曲仍是原文案。
        let station = StationItem(id: "ra.test", name: "测试电台")
        #expect(NowPlayingStatusMessage(status: .failed(.subscriptionRequired), errorStation: station)?.text == "播放电台需要 Apple Music 订阅")
        #expect(NowPlayingStatusMessage(status: .failed(.subscriptionRequired))?.text == PlayerError.subscriptionRequired.errorDescription)
    }

    @Test func demoScreenParsing() {
        #expect(AppDemoScreen.parse("nowPlaying:classic:compact") == .nowPlaying(layout: .classic, form: .compact))
        #expect(AppDemoScreen.parse("nowPlaying:classic:wide") == .nowPlaying(layout: .classic, form: .wide))
        #expect(AppDemoScreen.parse("nowPlaying:vinyl:halfFold") == .nowPlaying(layout: .vinyl, form: .halfFold))
        #expect(AppDemoScreen.parse("nowPlaying") == .nowPlaying(layout: .classic, form: nil))
        #expect(AppDemoScreen.parse("nowPlaying:retro:wide") == nil)
        #expect(AppDemoScreen.parse("nowPlaying:classic:tall") == nil)
    }
}
