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

    /// SEEK3：一次触摸几十次移动只改显示，松手只提交 1 次、为最后的值；之后回到显示播放器进度。
    @Test func dragWithManyMovesCommitsOnceOnRelease() {
        let spy = CommandSpy()
        let actions = NowPlayingActions(mode: .live, sink: spy)
        var scrubber = ProgressScrubber()

        scrubber.touchBegan(at: 30)
        #expect(scrubber.isDragging)
        for step in 1...40 {
            scrubber.touchMoved(to: 30 + Double(step) * 2.5)
        }
        #expect(scrubber.displayedPosition(playerPosition: 31) == 130)
        #expect(spy.calls.isEmpty)

        let commit = scrubber.touchEnded(at: 130)
        #expect(commit == ProgressScrubber.Commit(target: 130, reason: .release))
        if let commit { actions.seek(to: commit.target) }
        #expect(spy.calls == [.seek(130)])
        #expect(!scrubber.isDragging)
        #expect(scrubber.displayedPosition(playerPosition: 31) == 31)
        // 重复的松手、松手后才送到的值都不再提交
        #expect(scrubber.touchEnded(at: 130) == nil)
        scrubber.touchMoved(to: 131)
        #expect(scrubber.touchEnded(at: 131) == nil)
        #expect(scrubber.displayedPosition(playerPosition: 31) == 31)
    }

    /// SEEK3：移动中途触摸被取消只提交 1 次（最后的值）；取消后继续送来的移动不提交、不改显示。
    @Test func cancelledTouchCommitsOnceAndIgnoresLaterMoves() {
        var scrubber = ProgressScrubber()
        scrubber.touchBegan(at: 50)
        scrubber.touchMoved(to: 60)
        scrubber.touchMoved(to: 75)
        #expect(scrubber.touchCancelled(at: 75) == ProgressScrubber.Commit(target: 75, reason: .cancel))
        for value in stride(from: 76.0, through: 120, by: 2) {
            scrubber.touchMoved(to: value)
        }
        #expect(scrubber.displayedPosition(playerPosition: 75) == 75)
        #expect(scrubber.touchCancelled(at: 120) == nil)
        #expect(scrubber.touchEnded(at: 120) == nil)
        #expect(!scrubber.isDragging)
    }

    /// 没有按下就送来的取值（旧规则当成 VoiceOver 调节逐个提交）一律不提交；按住不动再松手也不 seek。
    @Test func valuesOutsideTouchAndTouchWithoutMovementNeverCommit() {
        var scrubber = ProgressScrubber()
        var commits: [ProgressScrubber.Commit] = []
        for value in stride(from: 10.0, through: 90, by: 2) {
            scrubber.touchMoved(to: value)
        }
        #expect(scrubber.displayedPosition(playerPosition: 5) == 5)
        scrubber.touchBegan(at: 40)
        if let commit = scrubber.touchEnded(at: 40) { commits.append(commit) }
        #expect(commits.isEmpty)
    }

    /// 快速连拖 5 次（每次几十次移动）：每次松手各提交 1 次，顺序与拖动一致；上一次没收到松手时新的按下取代它（不提交）。
    @Test func rapidDragsCommitOncePerRelease() {
        var scrubber = ProgressScrubber()
        var commits: [TimeInterval] = []
        var start = 20.0
        for target in [70.0, 20, 150, 5, 100] {
            scrubber.touchBegan(at: start)
            for step in 1...30 {
                scrubber.touchMoved(to: start + (target - start) * Double(step) / 30)
            }
            if let commit = scrubber.touchEnded(at: target) { commits.append(commit.target) }
            start = target
        }
        #expect(commits == [70, 20, 150, 5, 100])

        scrubber.touchBegan(at: 10)
        scrubber.touchMoved(to: 40)
        scrubber.touchBegan(at: 40)
        scrubber.touchMoved(to: 80)
        #expect(scrubber.touchEnded(at: 80) == ProgressScrubber.Commit(target: 80, reason: .release))
        #expect(!scrubber.isDragging)
    }

    /// VoiceOver 快速连续调节合并成一次提交（最后的值）；显示立刻跟随；相隔够久的调节各提交一次。
    @Test func accessibilityAdjustmentsCoalesce() {
        let delay = ProgressScrubber.accessibilityCoalescingDelay
        var scrubber = ProgressScrubber()
        scrubber.accessibilityAdjusted(to: 50, now: 0)
        #expect(scrubber.displayedPosition(playerPosition: 30) == 50)
        #expect(scrubber.flushAccessibility(now: delay / 2) == nil)
        scrubber.accessibilityAdjusted(to: 60, now: 0.1)
        let due = scrubber.accessibilityAdjusted(to: 70, now: 0.2)
        #expect(due == 0.2 + delay)
        #expect(scrubber.flushAccessibility(now: 0.1 + delay) == nil)
        #expect(scrubber.displayedPosition(playerPosition: 30) == 70)
        #expect(scrubber.flushAccessibility(now: due) == ProgressScrubber.Commit(target: 70, reason: .accessibility))
        #expect(scrubber.flushAccessibility(now: due + 1) == nil)
        #expect(scrubber.displayedPosition(playerPosition: 70) == 70)

        // 相隔超过合并窗口：每次调节各提交一次
        scrubber.accessibilityAdjusted(to: 80, now: 5)
        #expect(scrubber.flushAccessibility(now: 5 + delay)?.target == 80)
        scrubber.accessibilityAdjusted(to: 90, now: 6)
        #expect(scrubber.flushAccessibility(now: 6 + delay)?.target == 90)

        // 按下取代还没提交的调节
        scrubber.accessibilityAdjusted(to: 100, now: 8)
        scrubber.touchBegan(at: 90)
        #expect(scrubber.flushAccessibility(now: 9) == nil)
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
        #expect(AppDemoScreen.parse("nowPlaying:classic:wide") == .nowPlaying(layout: .classic, form: .wide, showsQueue: false))
        #expect(AppDemoScreen.parse("nowPlaying:vinyl:halfFold") == .nowPlaying(layout: .vinyl, form: .halfFold))
        #expect(AppDemoScreen.parse("nowPlaying") == .nowPlaying(layout: .classic, form: nil))
        #expect(AppDemoScreen.parse("nowPlaying:retro:wide") == nil)
        #expect(AppDemoScreen.parse("nowPlaying:classic:tall") == nil)
        // 末段 `queue`：队列已打开（截图用）。
        #expect(AppDemoScreen.parse("nowPlaying:classic:wide:queue") == .nowPlaying(layout: .classic, form: .wide, showsQueue: true))
        #expect(AppDemoScreen.parse("nowPlaying:vinyl:compact:queue") == .nowPlaying(layout: .vinyl, form: .compact, showsQueue: true))
        #expect(AppDemoScreen.parse("nowPlaying:classic:wide:list") == nil)
        #expect(AppDemoScreen.parse("nowPlaying:classic:wide:queue:more") == nil)
    }

    // MARK: 区域内容（队列开关，UI4）

    /// compact / wide：没有内嵌队列，总有队列按钮；开关打开时封面区（封面 / 唱片）换成队列，无障碍字号也一样（不再用 sheet）。
    @Test(arguments: [ThemeLayoutID.classic, .vinyl], [NowPlayingForm.compact, .wide])
    func queueToggleSwapsCoverRegion(_ layout: ThemeLayoutID, _ form: NowPlayingForm) {
        let size = form == .wide ? CGSize(width: 1032, height: 1300) : CGSize(width: 393, height: 760)
        let cover: NowPlayingRegionPlan.Cover = layout == .classic ? .artwork : .vinylDisc
        for isAccessibilitySize in [false, true] {
            let closed = NowPlayingRegionPlan(
                layout: layout, form: form, container: size, isAccessibilitySize: isAccessibilitySize, isQueueShown: false
            )
            #expect(closed.cover == cover)
            #expect(closed.showsQueueToggle)
            #expect(!closed.showsInlineQueue)

            let open = NowPlayingRegionPlan(
                layout: layout, form: form, container: size, isAccessibilitySize: isAccessibilitySize, isQueueShown: true
            )
            #expect(open.cover == .queue)
            #expect(open.showsQueueToggle)
            #expect(!open.showsInlineQueue)
        }
    }

    /// halfFold：次区够高（≥ 480 pt、非无障碍字号）时保持内嵌队列分区、没有按钮，开关打开也不换封面（不出现两份队列）；
    /// 否则同 compact / wide，用按钮把主区的封面换成队列。
    @Test(arguments: [ThemeLayoutID.classic, .vinyl])
    func halfFoldKeepsInlineQueueOnlyWhenSecondaryIsTall(_ layout: ThemeLayoutID) {
        let cover: NowPlayingRegionPlan.Cover = layout == .classic ? .artwork : .vinylDisc
        // 左右分（竖直折痕）：次区与页面同高。
        let sideBySide = CGSize(width: 890, height: 626)
        let vertical = NowPlayingForm.halfFold(
            HalfFoldInfo(creaseFrame: CGRect(x: 437, y: 0, width: 16, height: 626), orientation: .vertical)
        )
        for isQueueShown in [false, true] {
            let plan = NowPlayingRegionPlan(
                layout: layout, form: vertical, container: sideBySide, isAccessibilitySize: false, isQueueShown: isQueueShown
            )
            #expect(plan.showsInlineQueue)
            #expect(!plan.showsQueueToggle)
            #expect(plan.cover == cover)
        }
        let large = NowPlayingRegionPlan(
            layout: layout, form: vertical, container: sideBySide, isAccessibilitySize: true, isQueueShown: true
        )
        #expect(!large.showsInlineQueue)
        #expect(large.showsQueueToggle)
        #expect(large.cover == .queue)

        // 上下分（横向折痕）：次区约 425 pt，不够内嵌。
        let stacked = CGSize(width: 626, height: 890)
        let horizontal = NowPlayingForm.halfFold(
            HalfFoldInfo(creaseFrame: CGRect(x: 0, y: 437, width: 626, height: 16), orientation: .horizontal)
        )
        let closed = NowPlayingRegionPlan(
            layout: layout, form: horizontal, container: stacked, isAccessibilitySize: false, isQueueShown: false
        )
        #expect(!closed.showsInlineQueue)
        #expect(closed.showsQueueToggle)
        #expect(closed.cover == cover)
        let open = NowPlayingRegionPlan(
            layout: layout, form: horizontal, container: stacked, isAccessibilitySize: false, isQueueShown: true
        )
        #expect(open.cover == .queue)
    }

    /// 队列按钮的无障碍标签随开关切换。
    @Test func queueToggleTitleFollowsState() {
        #expect(NowPlayingQueueToggle.title(isOn: false) == String(localized: "播放队列"))
        #expect(NowPlayingQueueToggle.title(isOn: true) == String(localized: "关闭播放队列"))
        #expect(NowPlayingQueueToggle.title(isOn: false) != NowPlayingQueueToggle.title(isOn: true))
    }

    // MARK: 整页滚动（F7，Duo 外屏）

    /// 实时模式的 compact（单栏）形态，在窄屏有竖向栏（Duo 外屏）或宽屏（Duo 内屏竖持）时整页滚动；普通 iPhone 竖屏
    /// （窄屏、没有竖向栏）、wide / halfFold 形态与主题预览的示例页照旧用队列按钮。
    @Test func scrollsIntoQueueOnCoverScreenAndInnerPortrait() {
        func scrolls(
            isLive: Bool = true, form: NowPlayingForm = .compact, edge: HorizontalEdge?, sizeClass: UserInterfaceSizeClass?
        ) -> Bool {
            NowPlayingRegionPlan.scrollsIntoQueue(isLive: isLive, form: form, verticalEdge: edge, horizontalSizeClass: sizeClass)
        }
        let halfFold = NowPlayingForm.halfFold(
            HalfFoldInfo(creaseFrame: CGRect(x: 0, y: 437, width: 626, height: 16), orientation: .horizontal)
        )
        // Duo 外屏（窄屏 + 竖向栏，两侧都算）。
        #expect(scrolls(edge: .trailing, sizeClass: .compact))
        #expect(scrolls(edge: .leading, sizeClass: .compact))
        // Duo 内屏竖持：宽屏里的单栏播放页（没有竖向栏）。宽屏单栏有竖向栏时同样整页滚动。
        #expect(scrolls(edge: nil, sizeClass: .regular))
        #expect(scrolls(edge: .trailing, sizeClass: .regular))
        // 普通 iPhone 竖屏、尺寸类别未知时照旧。
        #expect(!scrolls(edge: nil, sizeClass: .compact))
        #expect(!scrolls(edge: .trailing, sizeClass: nil))
        #expect(!scrolls(edge: nil, sizeClass: nil))
        // 非单栏形态与示例页照旧（内屏横持 / iPad 是 wide，半折是 halfFold）。
        #expect(!scrolls(form: .wide, edge: .trailing, sizeClass: .compact))
        #expect(!scrolls(form: .wide, edge: nil, sizeClass: .regular))
        #expect(!scrolls(form: halfFold, edge: .trailing, sizeClass: .compact))
        #expect(!scrolls(form: halfFold, edge: nil, sizeClass: .regular))
        #expect(!scrolls(isLive: false, edge: .trailing, sizeClass: .compact))
        #expect(!scrolls(isLive: false, edge: nil, sizeClass: .regular))
        // 窄屏时与边缘避让同一条件：避让认定有竖向栏那一边时才整页滚动。
        for edge in [HorizontalEdge.leading, .trailing, nil] {
            let hasSideBar = ScreenEdgeAvoidance.sideBarEdge(verticalEdge: edge, horizontalSizeClass: .compact) != nil
            #expect(scrolls(edge: edge, sizeClass: .compact) == hasSideBar)
        }
    }

    /// 整页滚动：没有队列按钮、不内嵌队列，封面区始终是封面 / 唱片；开关为打开时改成一打开就滚到队列（`opensAtQueue`）。
    /// 原布局不变：开关打开时封面区换成队列，不滚动。
    @Test(arguments: [ThemeLayoutID.classic, .vinyl])
    func scrollingPageKeepsCoverAndOpensAtQueue(_ layout: ThemeLayoutID) {
        let size = CGSize(width: 300, height: 640)
        let cover: NowPlayingRegionPlan.Cover = layout == .classic ? .artwork : .vinylDisc
        for isAccessibilitySize in [false, true] {
            for isQueueShown in [false, true] {
                let scrolling = NowPlayingRegionPlan(
                    layout: layout, form: .compact, container: size, isAccessibilitySize: isAccessibilitySize,
                    isQueueShown: isQueueShown, scrollsIntoQueue: true
                )
                #expect(scrolling.scrollsIntoQueue)
                #expect(scrolling.cover == cover)
                #expect(!scrolling.showsQueueToggle)
                #expect(!scrolling.showsInlineQueue)
                #expect(scrolling.opensAtQueue == isQueueShown)

                let toggled = NowPlayingRegionPlan(
                    layout: layout, form: .compact, container: size, isAccessibilitySize: isAccessibilitySize, isQueueShown: isQueueShown
                )
                #expect(!toggled.scrollsIntoQueue)
                #expect(!toggled.opensAtQueue)
                #expect(toggled.showsQueueToggle)
                #expect(toggled.cover == (isQueueShown ? .queue : cover))
            }
        }
    }

    /// 截图钩子 `…:queue`（`opensNowPlayingQueue` 即队列开关的初始值）：整页滚动时一打开就滚到队列那一段、封面不换；
    /// 原布局照旧是封面区换成队列。不带 `:queue` 时停在播放器。
    @Test func queueHooksOpenScrollingPageAtQueue() throws {
        let hooks: [(value: String, opensQueue: Bool)] = [
            ("weatherScene:rainy:queue", true),
            ("weatherScene:rainy", false),
            ("nowPlaying:classic:compact:queue", true),
            ("nowPlaying:vinyl:compact:queue", true),
            ("nowPlaying:classic", false),
            ("guessYouLikeStream:queue", true),
        ]
        for hook in hooks {
            let isQueueShown = try #require(AppDemoScreen.parse(hook.value)).opensNowPlayingQueue
            #expect(isQueueShown == hook.opensQueue, "\(hook.value)")
            let size = CGSize(width: 300, height: 640)
            let scrolling = NowPlayingRegionPlan(
                layout: .classic, form: .compact, container: size, isAccessibilitySize: false, isQueueShown: isQueueShown,
                scrollsIntoQueue: true
            )
            #expect(scrolling.opensAtQueue == hook.opensQueue, "\(hook.value)")
            #expect(scrolling.cover == .artwork, "\(hook.value)")
            let toggled = NowPlayingRegionPlan(
                layout: .classic, form: .compact, container: size, isAccessibilitySize: false, isQueueShown: isQueueShown
            )
            #expect(toggled.cover == (hook.opensQueue ? .queue : .artwork), "\(hook.value)")
            #expect(!toggled.opensAtQueue, "\(hook.value)")
        }
    }
}

/// 收起按钮位置（UI7）：竖向栏时放进该边的竖条、状态栏内容下方，否则留在顶栏。
struct NowPlayingCloseButtonPlacementTests {
    private typealias Placement = NowPlayingCloseButtonPlacement
    /// Duo 外屏竖持量级的窗口（466×678）。62 pt 的竖条比系统竖条（72 pt）窄，按钮在竖条正中；外屏实测的 84 pt 竖条见
    /// `wide…StripAlignsButtonWithSystemItems`。
    private let container = CGSize(width: 466, height: 678)

    @Test func staysInTopBarWithoutVerticalBar() {
        #expect(Placement.resolve(verticalEdge: nil, edgeInset: 62, container: container, statusBarFrame: nil) == .topBar)
    }

    @Test func staysInTopBarWhenStripIsTooNarrow() {
        #expect(Placement.resolve(verticalEdge: .trailing, edgeInset: 43, container: container, statusBarFrame: nil) == .topBar)
        #expect(Placement.resolve(verticalEdge: .trailing, edgeInset: 0, container: container, statusBarFrame: nil) == .topBar)
    }

    @Test func trailingStripPlacesButtonBelowStatusBar() {
        let statusBar = CGRect(x: 404, y: 0, width: 62, height: 90)
        let placement = Placement.resolve(verticalEdge: .trailing, edgeInset: 62, container: container, statusBarFrame: statusBar)
        #expect(placement == .sideBar(center: CGPoint(x: 435, y: 90 + Placement.statusBarGap + 22)))
    }

    @Test func leadingStripCentersButtonInStrip() {
        let statusBar = CGRect(x: 0, y: 0, width: 62, height: 90)
        let placement = Placement.resolve(verticalEdge: .leading, edgeInset: 62, container: container, statusBarFrame: statusBar)
        #expect(placement == .sideBar(center: CGPoint(x: 31, y: 90 + Placement.statusBarGap + 22)))
    }

    @Test func missingStatusBarFrameFallsBackToAThirdOfTheHeight() {
        let placement = Placement.resolve(verticalEdge: .trailing, edgeInset: 62, container: container, statusBarFrame: nil)
        #expect(placement == .sideBar(center: CGPoint(x: 435, y: container.height * Placement.fallbackHeightFraction)))
    }

    /// 顶部横条（宽过竖条）、整条竖条、空矩形、不在竖条里的矩形都不可信，改用兜底位置。
    @Test(arguments: [
        CGRect(x: 0, y: 0, width: 466, height: 54),
        CGRect(x: 404, y: 0, width: 62, height: 678),
        CGRect.zero,
        CGRect(x: 0, y: 0, width: 62, height: 90),
    ])
    func untrustworthyStatusBarFrameFallsBack(statusBar: CGRect) {
        let placement = Placement.resolve(verticalEdge: .trailing, edgeInset: 62, container: container, statusBarFrame: statusBar)
        #expect(placement == .sideBar(center: CGPoint(x: 435, y: container.height * Placement.fallbackHeightFraction)))
    }

    @Test func fallbackKeepsClearOfStatusItemsInShortWindows() {
        let short = CGSize(width: 600, height: 300)
        let placement = Placement.resolve(verticalEdge: .trailing, edgeInset: 62, container: short, statusBarFrame: nil)
        #expect(placement == .sideBar(center: CGPoint(x: 569, y: Placement.fallbackMinimumCenterY)))
    }

    @Test func staysInTopBarWhenStripCannotFitButton() {
        let tiny = CGSize(width: 400, height: 140)
        #expect(Placement.resolve(verticalEdge: .trailing, edgeInset: 62, container: tiny, statusBarFrame: nil) == .topBar)
    }

    /// 外屏竖持实测：右侧竖条 84 pt。按钮与系统元素同在离内容区边界（382）36 pt 的中心线上，离屏幕边 48 pt，不在竖条正中（42 pt）。
    @Test func wideTrailingStripAlignsButtonWithSystemItems() {
        let statusBar = CGRect(x: 382, y: 0, width: 84, height: 90)
        let placement = Placement.resolve(verticalEdge: .trailing, edgeInset: 84, container: container, statusBarFrame: statusBar)
        #expect(placement == .sideBar(center: CGPoint(x: 418, y: 90 + Placement.statusBarGap + 22)))
    }

    /// 外屏横持：竖条在左侧（leading），偏移方向相反。
    @Test func wideLeadingStripAlignsButtonWithSystemItems() {
        let statusBar = CGRect(x: 0, y: 0, width: 84, height: 90)
        let placement = Placement.resolve(verticalEdge: .leading, edgeInset: 84, container: container, statusBarFrame: statusBar)
        #expect(placement == .sideBar(center: CGPoint(x: 48, y: 90 + Placement.statusBarGap + 22)))
    }
}

/// 竖向栏竖条的中心线（F6）：系统竖条约 72 pt 宽、贴着内容区边界，中心离内容区边界 36 pt；竖条更窄时至少取正中。
struct SideBarStripTests {
    /// 外屏竖持（右侧竖条）与横持（左侧竖条）：窗口 466 pt、竖条 84 pt，中心离屏幕边 48 pt、离内容区边界 36 pt。
    @Test func wideStripCenterIsHalfASystemStripFromTheContentEdge() {
        #expect(SideBarStrip.centerX(windowWidth: 466, edge: .trailing, edgeInset: 84) == 418)
        #expect(SideBarStrip.centerX(windowWidth: 466, edge: .leading, edgeInset: 84) == 48)
        #expect(SideBarStrip.centerDistanceFromScreenEdge(edgeInset: 84) == 84 - SideBarStrip.systemHalfWidth)
    }

    /// 比系统竖条窄的竖条（62 pt）按正中摆，与原来一致；正好 72 pt 时两种算法重合。
    @Test func narrowStripKeepsCenterHalfway() {
        #expect(SideBarStrip.centerX(windowWidth: 466, edge: .trailing, edgeInset: 62) == 435)
        #expect(SideBarStrip.centerX(windowWidth: 466, edge: .leading, edgeInset: 62) == 31)
        #expect(SideBarStrip.centerDistanceFromScreenEdge(edgeInset: 72) == 36)
    }
}
