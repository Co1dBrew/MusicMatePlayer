import CoreGraphics
import Testing
@testable import MusicMate

/// 自适应布局（U5）：常驻栏阈值、迷你播放条互斥、division → HalfFoldInfo、系统分栏比例与折痕避让、常驻栏分区、铰链反馈。
@Suite("自适应布局")
struct AdaptiveLayoutTests {
    private let duoPortrait = CGRect(x: 0, y: 0, width: 626, height: 890)
    private let tolerance: CGFloat = 0.001

    // MARK: 常驻栏

    @Test func dockedPlayerFollowsAvailableWidthOnly() {
        let cases: [(String, CGFloat, Bool)] = [
            ("iPhone 竖屏", 393, false),
            ("iPhone Pro Max 竖屏", 440, false),
            ("iPhone Pro Max 横屏（安全区内）", 832, false),
            ("Duo 内屏竖持", 626, false),
            ("Duo 内屏横持", 890, true),
            ("阈值下沿", 859, false),
            ("阈值", 860, true),
            ("iPad mini 竖屏", 744, false),
            ("iPad Pro 11 竖屏", 834, false),
            ("iPad Pro 13 竖屏", 1032, true),
            ("iPad mini 横屏", 1133, true),
            ("iPad Pro 11 横屏", 1210, true),
            ("iPad Pro 13 横屏", 1376, true),
        ]
        for (name, width, expected) in cases {
            #expect(AdaptiveLayoutPolicy.showsDockedPlayer(availableWidth: width) == expected, "\(name) \(width)")
        }
    }

    @Test func dockedPlayerWidthLeavesRoomForContent() {
        for width: CGFloat in [860, 890, 1032, 1133, 1210, 1376] {
            let dock = AdaptiveLayoutPolicy.dockedPlayerWidth(availableWidth: width)
            #expect(AdaptiveLayoutPolicy.dockedPlayerWidthRange.contains(dock))
            #expect(width - dock >= 560, "\(width)")
        }
    }

    @Test func miniPlayerAndDockedPlayerAreMutuallyExclusive() {
        for width: CGFloat in [393, 626, 834, 859, 860, 890, 1210] {
            for hasTrack in [false, true] {
                let dock = AdaptiveLayoutPolicy.showsDockedPlayer(availableWidth: width)
                let mini = AdaptiveLayoutPolicy.showsMiniPlayer(isDockedPlayerVisible: dock, hasCurrentTrack: hasTrack)
                #expect(!(dock && mini), "\(width) \(hasTrack)")
                #expect(mini == (hasTrack && !dock), "\(width) \(hasTrack)")
            }
        }
    }

    @Test func persistentAccessoryOnIOS26_0LeavesMiniPlayerOutWhileDocked() {
        // iOS 26.0 附件关不掉：有常驻栏时附件里不放迷你播放条（内容为空），没有常驻栏时放（无曲目时为“未在播放”）。
        for width: CGFloat in [393, 626, 834, 859, 860, 890, 1210] {
            let dock = AdaptiveLayoutPolicy.showsDockedPlayer(availableWidth: width)
            let mini = AdaptiveLayoutPolicy.showsMiniPlayerInPersistentAccessory(isDockedPlayerVisible: dock)
            #expect(!(dock && mini), "\(width)")
            #expect(mini == !dock, "\(width)")
        }
    }

    // MARK: division → HalfFoldInfo

    @Test func noRegionsOrInactiveRegionsMeanNoHalfFold() {
        #expect(HalfFoldDetector.halfFold(from: [], containerGlobalFrame: duoPortrait) == nil)
        let inactive = [ReservedRegionSnapshot(frame: CGRect(x: 0, y: 435, width: 626, height: 20), isActive: false)]
        #expect(HalfFoldDetector.halfFold(from: inactive, containerGlobalFrame: duoPortrait) == nil)
    }

    @Test func horizontalCreaseBecomesGlobalHalfFold() {
        let regions = [ReservedRegionSnapshot(frame: CGRect(x: 0, y: 435, width: 626, height: 20), isActive: true)]
        let fold = HalfFoldDetector.halfFold(from: regions, containerGlobalFrame: CGRect(x: 10, y: 50, width: 626, height: 890))
        #expect(fold == HalfFoldInfo(
            creaseFrame: CGRect(x: 10, y: 485, width: 626, height: 20),
            orientation: .horizontal,
            isSystemReported: true
        ))
    }

    @Test func verticalCreaseIncludingZeroThicknessLine() {
        let landscape = CGRect(x: 0, y: 0, width: 890, height: 626)
        let thick = [ReservedRegionSnapshot(frame: CGRect(x: 435, y: 0, width: 20, height: 626), isActive: true)]
        #expect(HalfFoldDetector.halfFold(from: thick, containerGlobalFrame: landscape)?.orientation == .vertical)
        let line = [ReservedRegionSnapshot(frame: CGRect(x: 445, y: 0, width: 0, height: 626), isActive: true)]
        let fold = HalfFoldDetector.halfFold(from: line, containerGlobalFrame: landscape)
        #expect(fold?.orientation == .vertical)
        #expect(fold?.creaseFrame == CGRect(x: 445, y: 0, width: 0, height: 626))
    }

    @Test func largestActiveRegionWins() {
        let regions = [
            ReservedRegionSnapshot(frame: CGRect(x: 0, y: 0, width: 626, height: 60), isActive: false),
            ReservedRegionSnapshot(frame: CGRect(x: 0, y: 200, width: 626, height: 8), isActive: true),
            ReservedRegionSnapshot(frame: CGRect(x: 0, y: 435, width: 626, height: 20), isActive: true),
        ]
        let fold = HalfFoldDetector.halfFold(from: regions, containerGlobalFrame: duoPortrait)
        #expect(fold?.creaseFrame == CGRect(x: 0, y: 435, width: 626, height: 20))
    }

    // MARK: 半折叠时控制区不压折痕

    @Test func detectedCreaseKeepsBothRegionsOffTheCrease() throws {
        let cases: [(CGSize, CGRect)] = [
            (CGSize(width: 626, height: 890), CGRect(x: 0, y: 435, width: 626, height: 20)),
            (CGSize(width: 890, height: 626), CGRect(x: 435, y: 0, width: 20, height: 626)),
        ]
        for (container, crease) in cases {
            let bounds = CGRect(origin: .zero, size: container)
            let detected = try #require(HalfFoldDetector.halfFold(
                from: [ReservedRegionSnapshot(frame: crease, isActive: true)], containerGlobalFrame: bounds
            ))
            let local = try #require(detected.localized(to: bounds))
            #expect(local.isSystemReported)
            let layout = HalfFoldLayout(container: container, fold: local)
            #expect(!layout.controlsRegion.intersects(crease))
            #expect(!layout.artworkRegion.intersects(crease))
            #expect(layout.controlsRegion.width > 0 && layout.controlsRegion.height > 0)
        }
    }

    @Test func systemSplitRatioFollowsCreaseAndPanesAvoidIt() {
        let container = CGSize(width: 626, height: 890)
        let crease = CGRect(x: 0, y: 300, width: 626, height: 24)
        let split = HalfFoldSplit(container: container, fold: HalfFoldInfo(creaseFrame: crease, orientation: .horizontal))
        #expect(abs(split.verticalRatio - 312 / 890) < tolerance)
        #expect(abs(split.horizontalRatio - 0.5) < tolerance)

        // 系统把分界放在比例处（折痕中线）：两块各自避让后都不与折痕（含间隙）相交。
        let boundary = container.height * split.verticalRatio
        let panes = [
            CGRect(x: 0, y: 0, width: container.width, height: boundary),
            CGRect(x: 0, y: boundary, width: container.width, height: container.height - boundary),
        ]
        let gap = HalfFoldLayout.defaultGap
        for pane in panes {
            let localCrease = crease.offsetBy(dx: -pane.minX, dy: -pane.minY)
            let content = CreaseAvoidance.contentRect(in: CGRect(origin: .zero, size: pane.size), avoiding: [localCrease])
                .offsetBy(dx: pane.minX, dy: pane.minY)
            #expect(content.height > 0)
            #expect(content.maxY <= crease.minY - gap + tolerance || content.minY >= crease.maxY + gap - tolerance)
        }
    }

    @Test func splitRatioIsClamped() {
        let container = CGSize(width: 626, height: 890)
        let nearTop = HalfFoldInfo(creaseFrame: CGRect(x: 0, y: 10, width: 626, height: 10), orientation: .horizontal)
        #expect(HalfFoldSplit(container: container, fold: nearTop).verticalRatio == HalfFoldSplit.ratioRange.lowerBound)
        #expect(HalfFoldSplit(container: .zero, fold: nearTop).verticalRatio == 0.5)
    }

    @Test func creaseAvoidanceKeepsBoundsWhenCreaseIsElsewhere() {
        let bounds = CGRect(x: 0, y: 0, width: 300, height: 400)
        #expect(CreaseAvoidance.contentRect(in: bounds, avoiding: []) == bounds)
        #expect(CreaseAvoidance.contentRect(in: bounds, avoiding: [CGRect(x: 0, y: 600, width: 300, height: 20)]) == bounds)
        let vertical = CreaseAvoidance.contentRect(in: bounds, avoiding: [CGRect(x: 100, y: 0, width: 20, height: 400)])
        #expect(vertical == CGRect(x: 132, y: 0, width: 168, height: 400))
    }

    // MARK: 常驻栏分区

    @Test func dockedPanelSplitsOnHorizontalCreaseAndAvoidsVertical() throws {
        let size = CGSize(width: 340, height: 890)
        let flat = DockedPlayerLayout(size: size, fold: nil)
        #expect(flat.primary == CGRect(origin: .zero, size: size))
        #expect(flat.secondary == nil)

        let crease = CGRect(x: 0, y: 435, width: 340, height: 20)
        let split = DockedPlayerLayout(size: size, fold: HalfFoldInfo(creaseFrame: crease, orientation: .horizontal))
        let controls = try #require(split.secondary)
        #expect(!split.primary.intersects(crease))
        #expect(!controls.intersects(crease))

        let vertical = CGRect(x: 100, y: 0, width: 20, height: 890)
        let column = DockedPlayerLayout(size: size, fold: HalfFoldInfo(creaseFrame: vertical, orientation: .vertical))
        #expect(column.secondary == nil)
        #expect(!column.primary.intersects(vertical))
        #expect(column.primary.minX >= vertical.maxX)
    }

    // MARK: 常驻栏高度分配

    /// 默认字号的实测值：曲目信息三行 68、控件区 168（进度、一行播放控制、音量与 AirPlay 一行），间距 14。
    private func sizing(height: CGFloat, width: CGFloat, info: CGFloat = 68, controls: CGFloat = 168) -> DockedPanelSizing {
        DockedPanelSizing(height: height, width: width, infoHeight: info, controlsHeight: controls, spacing: 14)
    }

    /// 常驻栏内容宽度：栏宽减左右各 16。
    private func dockedContentWidth(availableWidth: CGFloat) -> CGFloat {
        AdaptiveLayoutPolicy.dockedPlayerWidth(availableWidth: availableWidth) - 32
    }

    @Test func duoLandscapePanelGoesInlineAndQueueGetsItsShare() {
        // Duo 内屏横持：可用约 890×635 → 栏宽 300，内容约 268×611。旧分配（封面 30%、标题行单列、音量与 AirPlay 两行）队列不到 40 pt；
        // Q2 播放控制两行时约 291 pt，Q1a 播放控制并成一行后约 347 pt（紧凑队列卡片约露出 3 行）。
        let height: CGFloat = 611
        let result = sizing(height: height, width: dockedContentWidth(availableWidth: 890))
        #expect(result.placement == .inline)
        #expect(result.artworkSide == DockedPanelSizing.inlineArtworkSide)
        #expect(result.queueHeight == height - 68 - 168 - 2 * 14)
        #expect(result.queueHeight - sizing(height: height, width: 268, controls: 224).queueHeight == 56)
        #expect(result.queueHeight >= height * DockedPanelSizing.queueShare)
        #expect(result.queueHeight >= DockedPanelSizing.queueMinimumHeight)
    }

    @Test func tallIPadPortraitPanelKeepsFullWidthArtwork() {
        // 13 英寸 iPad 竖屏：可用 1032×约 1300 → 栏宽约 310，内容约 278×1276；封面受宽度限制，多余高度给队列。
        let height: CGFloat = 1276
        let width = dockedContentWidth(availableWidth: 1032)
        let result = sizing(height: height, width: width)
        #expect(result.placement == .stacked)
        #expect(result.artworkSide == width.rounded(.down))
        #expect(result.queueHeight == height - (44 + 68 + 168 + 4 * 14) - result.artworkSide)
        #expect(result.queueHeight >= height * DockedPanelSizing.queueShare)
    }

    @Test func mediumHeightShrinksArtworkAndKeepsQueueShare() {
        // 13 英寸 iPad 横屏：可用 1376×1032 → 栏宽 380，内容约 348×964；封面缩到范围内，队列约 38%。
        let height: CGFloat = 964
        let result = sizing(height: height, width: dockedContentWidth(availableWidth: 1376))
        #expect(result.placement == .stacked)
        #expect(DockedPanelSizing.stackedArtworkRange.contains(result.artworkSide))
        #expect(result.artworkSide < 300)
        #expect(result.queueHeight >= height * DockedPanelSizing.queueShare)
        #expect(result.queueHeight < height * DockedPanelSizing.queueShare + 1)
        // 11 英寸 iPad 横屏（内容约 326×766）：播放控制一行后刚好放下下限附近的大封面（约 138 pt）；再矮约 30 pt 就改为并排。
        let eleven = sizing(height: 766, width: dockedContentWidth(availableWidth: 1194))
        #expect(eleven.placement == .stacked)
        #expect(eleven.artworkSide == 138)
        #expect(sizing(height: 735, width: dockedContentWidth(availableWidth: 1194)).placement == .inline)
        // 控件区按两行（旧估计 224）算时同样高度放不下，仍是并排。
        #expect(sizing(height: 766, width: dockedContentWidth(availableWidth: 1194), controls: 224).placement == .inline)
    }

    @Test func veryShortPanelStaysInlineAndNeverGoesNegative() {
        let short = sizing(height: 476, width: 268)
        #expect(short.placement == .inline)
        #expect(short.queueHeight == CGFloat(476 - 68 - 168 - 2 * 14))
        let tiny = sizing(height: 200, width: 268)
        #expect(tiny.placement == .inline)
        #expect(tiny.queueHeight == 0)
        #expect(sizing(height: -10, width: 268).queueHeight == 0)
    }

    @Test func tallerMeasuredChromeSwitchesToInlineSooner() {
        // 大字号：曲目信息与控件区实测变高，同样 964 高也改为并排，并排行取曲目信息的高度。
        let result = sizing(height: 964, width: 348, info: 160, controls: 420)
        #expect(result.placement == .inline)
        #expect(result.queueHeight == CGFloat(964 - 160 - 420 - 2 * 14))
        // 曲目信息并排时更高只会让大封面更难放下：不会在两种形态之间来回切换。
        let stacked = sizing(height: 964, width: 348, info: 68)
        let tallerInfo = sizing(height: 964, width: 348, info: 68 + 60)
        #expect(stacked.placement == .stacked)
        #expect(tallerInfo.artworkSide < stacked.artworkSide)
    }

    // MARK: 铰链

    @Test func hingeFeedbackOnlyOnHalfOpenTransitions() {
        #expect(HingeTransition.between(wasHalfOpen: false, isHalfOpen: true) == .enteredHalfOpen)
        #expect(HingeTransition.between(wasHalfOpen: true, isHalfOpen: false) == .leftHalfOpen)
        #expect(HingeTransition.between(wasHalfOpen: true, isHalfOpen: true) == nil)
        #expect(HingeTransition.between(wasHalfOpen: false, isHalfOpen: false) == nil)
        #expect(HingeTransition.playsHaptic(reduceMotion: false))
        #expect(!HingeTransition.playsHaptic(reduceMotion: true))
    }

    #if DEBUG_PANEL
    @Test func creaseOverlayLaunchArguments() {
        let name = DebugLayoutSettings.overlayArgument
        #expect(!DebugLayoutSettings.flag(name, in: ["app"]))
        #expect(DebugLayoutSettings.flag(name, in: ["app", name]))
        #expect(DebugLayoutSettings.flag(name, in: ["app", name, "YES"]))
        #expect(!DebugLayoutSettings.flag(name, in: ["app", name, "NO"]))
        #expect(DebugLayoutSettings.flag(name, in: ["app", name, "-MMDemoScreen", "main"]))
        #expect(DebugLayoutSettings.value(after: DebugLayoutSettings.orientationArgument, in: ["-MMInterfaceOrientation", "landscape"]) == "landscape")
    }
    #endif
}
