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

    /// SEEK3：显隐带滞回（860 显示、840 收起）。宽度在两个门槛之间来回时保持原状，不抖动。
    @Test func dockedPlayerVisibilityHasHysteresis() {
        func run(_ widths: [CGFloat], from initial: Bool) -> [Bool] {
            var shown = initial
            return widths.map { width in
                shown = AdaptiveLayoutPolicy.showsDockedPlayer(availableWidth: width, isShown: shown)
                return shown
            }
        }
        // 未显示：到 860 才显示；Duo 内屏横持 867 显示
        #expect(run([0, 850, 859.5, 860], from: false) == [false, false, false, true])
        #expect(run([867], from: false) == [true])
        // 显示后在 840–860 之间来回（如 867 ↔ 851、845 ↔ 865）不收起，低于 840 才收起
        #expect(run([851, 867, 851, 867, 845, 865, 840], from: true) == Array(repeating: true, count: 7))
        #expect(run([839.5], from: true) == [false])
        // 收起后在 840–860 之间来回不重新显示
        #expect(run([845, 855, 841, 859, 845], from: false) == Array(repeating: false, count: 5))
        // 跨过两侧门槛来回才切换
        #expect(run([870, 830, 870, 830], from: false) == [true, false, true, false])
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

    // MARK: 常驻栏头部尺寸

    /// 常驻栏内容宽度：栏宽减左右各 16。
    private func dockedContentWidth(availableWidth: CGFloat) -> CGFloat {
        AdaptiveLayoutPolicy.dockedPlayerWidth(availableWidth: availableWidth) - 32
    }

    @Test func duoLandscapePanelUsesWidthLimitedLargeArtwork() {
        // Duo 内屏横持：可用约 890×635 → 栏宽 300，内容宽 268。整栏一起滚动，不再为队列留高度：
        // 封面不再缩成 56 pt 并排小图，取满内容宽（高度上限 635 × 45% ≈ 285 更大）。
        let width = dockedContentWidth(availableWidth: 890)
        let result = DockedPanelSizing(height: 635, width: width)
        #expect(width == 268)
        #expect(result.artworkSide == 268)
        #expect(result.artworkSide < 635 * DockedPanelSizing.artworkHeightShare)
    }

    @Test func tallIPadPortraitPanelKeepsFullWidthArtwork() {
        // 13 英寸 iPad 竖屏：可用 1032×约 1300 → 栏宽约 310，内容宽约 278；封面受宽度限制。
        let width = dockedContentWidth(availableWidth: 1032)
        let result = DockedPanelSizing(height: 1300, width: width)
        #expect(result.artworkSide == width.rounded(.down))
        #expect(DockedPanelSizing.artworkRange.contains(result.artworkSide))
    }

    @Test func wideLandscapePanelCapsArtworkAtUpperBound() {
        // 13 英寸 iPad 横屏：栏宽 380、内容宽 348、栏高约 990 → 封面取上限 320，不铺满宽度。
        let thirteen = DockedPanelSizing(height: 990, width: dockedContentWidth(availableWidth: 1376))
        #expect(thirteen.artworkSide == DockedPanelSizing.artworkRange.upperBound)
        // 11 英寸 iPad 横屏：内容宽约 326、栏高约 790（45% ≈ 355）→ 同样取上限。
        let eleven = DockedPanelSizing(height: 790, width: dockedContentWidth(availableWidth: 1194))
        #expect(eleven.artworkSide == 320)
    }

    @Test func shortPanelLimitsArtworkByHeightThenLowerBound() {
        // 栏高先到：500 × 45% = 225。
        #expect(DockedPanelSizing(height: 500, width: 348).artworkSide == 225)
        // 再矮停在下限 120（头部超出可见高度时整栏可滚动）。
        #expect(DockedPanelSizing(height: 200, width: 268).artworkSide == 120)
        #expect(DockedPanelSizing(height: -10, width: 268).artworkSide == 120)
        // 任何情况下不超过内容宽度，也不为负。
        #expect(DockedPanelSizing(height: 600, width: 100).artworkSide == 100)
        #expect(DockedPanelSizing(height: 600, width: -5).artworkSide == 0)
    }

    @Test func artworkLeavesTopSpacingBelowSafeArea() {
        #expect((16...24).contains(DockedPanelSizing.topSpacing))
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
