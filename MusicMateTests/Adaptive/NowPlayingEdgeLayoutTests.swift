import CoreGraphics
import SwiftUI
import Testing
@testable import MusicMate

/// Duo 内屏等宽度下的正在播放排版：形态按可用宽度（不只按 size class）、wide 两栏的最小列宽、
/// 屏幕圆角 / occlusion 避让、队列内边距。
@Suite("正在播放：可用宽度与边缘避让")
struct NowPlayingEdgeLayoutTests {
    // MARK: 形态

    @Test func formFollowsAvailableWidthNotJustSizeClass() {
        let cases: [(String, UserInterfaceSizeClass?, CGFloat, NowPlayingForm)] = [
            ("iPhone 竖屏", .compact, 393, .compact),
            ("Duo 外屏", .compact, 466, .compact),
            ("Duo 内屏竖持（regular 但窄）", .regular, 626, .compact),
            ("阈值下沿", .regular, 699, .compact),
            ("阈值", .regular, 700, .wide),
            ("iPad mini 竖屏", .regular, 744, .wide),
            ("iPad Pro 11 竖屏", .regular, 834, .wide),
            ("Duo 内屏横持", .regular, 890, .wide),
            ("iPad Pro 13 竖屏", .regular, 1032, .wide),
            ("尺寸类别未知、宽", nil, 1032, .wide),
            ("尺寸类别未知、窄", nil, 626, .compact),
            ("够宽但水平 compact", .compact, 834, .compact),
        ]
        for (name, sizeClass, width, expected) in cases {
            let form = NowPlayingForm.resolve(horizontalSizeClass: sizeClass, availableWidth: width, halfFold: nil)
            #expect(form == expected, "\(name) \(width)")
        }
        let fold = HalfFoldInfo(creaseFrame: CGRect(x: 0, y: 400, width: 626, height: 20), orientation: .horizontal)
        #expect(NowPlayingForm.resolve(horizontalSizeClass: .regular, availableWidth: 626, halfFold: fold) == .halfFold(fold))
    }

    // MARK: wide 两栏

    @Test func wideColumnsSplitEvenlyWhenWideEnough() {
        let margin: CGFloat = 20
        for width: CGFloat in [700, 834, 890, 1032] {
            let columns = NowPlayingForm.wideColumns(width: width, margin: margin)
            #expect(columns.artwork == columns.controls, "\(width)")
            #expect(columns.artwork + columns.controls == width - margin * 3, "\(width)")
        }
    }

    @Test func wideColumnsKeepControlsUsableWhenNarrow() {
        let margin: CGFloat = 20
        // 强制 wide 的 Duo 内屏竖持 626 等：控件栏保底 320，封面栏让出宽度。
        for width: CGFloat in [466, 626, 699] {
            let columns = NowPlayingForm.wideColumns(width: width, margin: margin)
            #expect(columns.controls == NowPlayingForm.wideMinimumControlsWidth, "\(width)")
            #expect(columns.artwork >= 0, "\(width)")
            #expect(abs(columns.artwork + columns.controls - (width - margin * 3)) < 0.001, "\(width)")
        }
        // 连控件栏都放不下：全给控件栏，不出现负宽度。
        let tiny = NowPlayingForm.wideColumns(width: 300, margin: margin)
        #expect(tiny.artwork == 0)
        #expect(tiny.controls == 240)
    }

    @Test func vinylWidePlanAtDuoPortraitKeepsColumnsApart() {
        let size = CGSize(width: 626, height: 890)
        let plan = VinylLayoutPlan(form: .wide, container: size, margin: 20, spacing: 16, isAccessibilitySize: false)
        #expect(plan.controlsRegion.width >= NowPlayingForm.wideMinimumControlsWidth)
        #expect(plan.controlsRegion.maxX <= size.width - 20 + 0.001)
        #expect(plan.discRegion.minX >= 20)
        #expect(!plan.discRegion.intersects(plan.controlsRegion))
        #expect(plan.discFrame.width <= plan.discRegion.width + 0.001)
    }

    // MARK: 圆角与 occlusion 避让

    @Test func occlusionNearTopEdgePushesOnlyTheTop() {
        // Duo 内屏横持（安全区内约 867×635，顶部安全区为 0）：前摄挖孔在上沿偏右。
        let size = CGSize(width: 867, height: 635)
        let camera = CGRect(x: 676, y: 21, width: 59, height: 37)
        let insets = ScreenEdgeAvoidance.insets(container: size, obstacles: [camera])
        #expect(insets == ScreenEdgeAvoidance.Insets(top: 58, leading: 0, bottom: 0, trailing: 0))
    }

    @Test func occlusionNearTrailingEdgePushesTrailing() {
        let size = CGSize(width: 626, height: 890)
        let sensor = CGRect(x: 600, y: 400, width: 20, height: 60)
        let insets = ScreenEdgeAvoidance.insets(container: size, obstacles: [sensor])
        #expect(insets == ScreenEdgeAvoidance.Insets(top: 0, leading: 0, bottom: 0, trailing: 26))
    }

    @Test func cornersPushTheCheaperEdgeAndEdgesTakeTheMaximum() {
        let size = CGSize(width: 626, height: 890)
        let obstacles = ScreenEdgeAvoidance.cornerObstacles(
            in: size,
            topLeading: CGSize(width: 12, height: 10),
            topTrailing: CGSize(width: 30, height: 14),
            bottomLeading: .zero,
            bottomTrailing: CGSize(width: 8, height: 20)
        )
        let insets = ScreenEdgeAvoidance.insets(container: size, obstacles: obstacles)
        #expect(insets == ScreenEdgeAvoidance.Insets(top: 14, leading: 0, bottom: 0, trailing: 8))
    }

    /// F5：Duo 外屏竖持（安全区内 382×644，竖条在 trailing、84 pt 宽）：竖条那一边的角块不再避让，内容只让出安全区里的竖条，
    /// 不再多空一条竖条宽；另一边的角照旧避让。
    @Test func cornersOnTheSideBarEdgeAreNotAvoidedAgain() {
        let size = CGSize(width: 382, height: 644)
        let topLeading = CGSize(width: 20, height: 18)
        let sideBarCorner = CGSize(width: 84, height: 200)
        func insets(sideBarEdge: HorizontalEdge?, leadingBar: Bool = false) -> ScreenEdgeAvoidance.Insets {
            let obstacles = ScreenEdgeAvoidance.cornerObstacles(
                in: size,
                topLeading: leadingBar ? sideBarCorner : topLeading,
                topTrailing: leadingBar ? topLeading : sideBarCorner,
                bottomLeading: leadingBar ? sideBarCorner : .zero,
                bottomTrailing: leadingBar ? .zero : sideBarCorner,
                sideBarEdge: sideBarEdge
            )
            return ScreenEdgeAvoidance.insets(container: size, obstacles: obstacles)
        }
        // 不传竖向栏（原来的算法）：竖条那一边又让出 84 pt。
        #expect(insets(sideBarEdge: nil) == ScreenEdgeAvoidance.Insets(top: 18, leading: 0, bottom: 0, trailing: 84))
        #expect(insets(sideBarEdge: .trailing) == ScreenEdgeAvoidance.Insets(top: 18, leading: 0, bottom: 0, trailing: 0))
        // 竖条在 leading（如从右到左书写）：对称。
        #expect(insets(sideBarEdge: .leading, leadingBar: true) == ScreenEdgeAvoidance.Insets(top: 18, leading: 0, bottom: 0, trailing: 0))
        #expect(insets(sideBarEdge: nil, leadingBar: true) == ScreenEdgeAvoidance.Insets(top: 18, leading: 84, bottom: 0, trailing: 0))
    }

    /// F5 只改外屏（窄屏 + 竖向栏）：Duo 内屏横持（regular，有常驻栏）、没有竖向栏的普通 iPhone / iPad 照旧四个角都避让。
    @Test func sideBarEdgeOnlyOnCompactWidthWithVerticalBar() {
        #expect(ScreenEdgeAvoidance.sideBarEdge(verticalEdge: .trailing, horizontalSizeClass: .compact) == .trailing)
        #expect(ScreenEdgeAvoidance.sideBarEdge(verticalEdge: .leading, horizontalSizeClass: .compact) == .leading)
        #expect(ScreenEdgeAvoidance.sideBarEdge(verticalEdge: .trailing, horizontalSizeClass: .regular) == nil)
        #expect(ScreenEdgeAvoidance.sideBarEdge(verticalEdge: .trailing, horizontalSizeClass: nil) == nil)
        #expect(ScreenEdgeAvoidance.sideBarEdge(verticalEdge: nil, horizontalSizeClass: .compact) == nil)
        #expect(ScreenEdgeAvoidance.sideBarEdge(verticalEdge: nil, horizontalSizeClass: .regular) == nil)
    }

    @Test func obstaclesOutsideEmptyOrTooLargeAreIgnored() {
        let size = CGSize(width: 626, height: 890)
        // 在容器外（如安全区里的状态栏一侧）、空矩形、null
        let ignored = [CGRect(x: 700, y: 10, width: 40, height: 40), .zero, .null]
        #expect(ScreenEdgeAvoidance.insets(container: size, obstacles: ignored) == .zero)
        // 推开任何一边都要超过 1/4：不处理，不为避让把页面挤没
        let huge = CGRect(x: 200, y: 300, width: 200, height: 200)
        #expect(ScreenEdgeAvoidance.insets(container: size, obstacles: [huge]) == .zero)
        #expect(ScreenEdgeAvoidance.insets(container: size, obstacles: []) == .zero)
    }

    // MARK: 队列内边距

    @Test func queueInsetFollowsThemeSpacingWithFloor() {
        #expect(QueueView.horizontalInset(spacing: 16) == 16)
        #expect(QueueView.horizontalInset(spacing: 24) == 24)
        #expect(QueueView.horizontalInset(spacing: 8) == 12)
    }
}
