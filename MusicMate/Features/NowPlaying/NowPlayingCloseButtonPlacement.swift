import SwiftUI
import UIKit

// 全屏播放页收起按钮的位置（真机反馈 UI7）。iOS 27.1 起 iPhone Duo 用竖向栏（内屏横持、外屏竖持等，`toolbarVerticalEdge`
// 非 nil）时，状态栏摆在屏幕一侧的竖条里——这条竖条就是该边的安全区 inset（在安全区外）。用户希望收起按钮也放进这条竖条、
// 时钟与状态图标下方；其他情况（普通 iPhone、iPad、没有竖向栏）仍在顶栏右上（`NowPlayingTopBar`）。

// MARK: - 纯函数

/// 收起按钮放哪里（纯函数，单测覆盖）。
nonisolated enum NowPlayingCloseButtonPlacement: Equatable, Sendable {
    /// 顶栏右上（左侧等宽占位让标题居中）。
    case topBar
    /// 竖向栏所在边的竖条里；`center` 为按钮中心，坐标是铺满窗口的容器本地坐标（按书写方向，x 从 leading 量起），
    /// x 在竖条中心线上（`SideBarStrip`，与系统的时钟、返回按钮、标签组对齐）。
    case sideBar(center: CGPoint)

    /// 按钮边长（`.themedIcon` 的最小触控区）；竖条至少这么宽才放进去，否则留在顶栏。
    static let buttonSide: CGFloat = 44
    /// 按钮与状态栏内容下沿的间距。
    static let statusBarGap: CGFloat = 12
    /// 状态栏矩形取不到或不可信时，按钮中心放在容器高度的这个比例处：用户真机截图（Duo 内屏横持）标注在约 1/3 高度，
    /// 竖条里的时钟与状态图标只占顶部约 90 pt（约 15%）。
    static let fallbackHeightFraction: CGFloat = 1.0 / 3.0
    /// 兜底位置的下限（按钮中心离顶边）：容器较矮时按钮上沿也在顶部 100 pt 之下，不压时钟与状态图标。
    static let fallbackMinimumCenterY: CGFloat = 100 + buttonSide / 2

    /// - Parameters:
    ///   - verticalEdge: `toolbarVerticalEdge`（iOS 27.1+；没有竖向栏或旧系统为 nil）。
    ///   - edgeInset: 该边的安全区 inset（竖条宽度）。
    ///   - container: 铺满窗口的容器尺寸（含安全区）。
    ///   - statusBarFrame: 状态栏矩形，已换成容器本地、按书写方向的坐标；取不到为 nil。
    static func resolve(
        verticalEdge: HorizontalEdge?,
        edgeInset: CGFloat,
        container: CGSize,
        statusBarFrame: CGRect?
    ) -> Self {
        guard let verticalEdge, edgeInset >= buttonSide, container.width > edgeInset, container.height > 0 else {
            return .topBar
        }
        let strip = CGRect(
            x: verticalEdge == .leading ? 0 : container.width - edgeInset,
            y: 0,
            width: edgeInset,
            height: container.height
        )
        let centerY: CGFloat
        if let bottom = statusBarBottom(statusBarFrame, strip: strip) {
            centerY = bottom + statusBarGap + buttonSide / 2
        } else {
            centerY = max(container.height * fallbackHeightFraction, fallbackMinimumCenterY)
        }
        // 竖条放不下（窗口太矮）时留在顶栏。
        guard centerY + buttonSide / 2 <= container.height else { return .topBar }
        let centerX = SideBarStrip.centerX(windowWidth: container.width, edge: verticalEdge, edgeInset: edgeInset)
        return .sideBar(center: CGPoint(x: centerX, y: centerY))
    }

    /// 状态栏矩形可信时返回它的下沿：非空、落在竖条里（容 1 pt 误差）、下沿不超过容器一半高——是竖条顶部的时钟与图标，
    /// 而不是顶部横条（宽过竖条）或整条竖条。其余情况返回 nil，改用兜底位置。
    static func statusBarBottom(_ frame: CGRect?, strip: CGRect) -> CGFloat? {
        guard let frame, !frame.isNull, !frame.isInfinite, frame.width > 0, frame.height > 0 else { return nil }
        let tolerance: CGFloat = 1
        guard frame.minX >= strip.minX - tolerance, frame.maxX <= strip.maxX + tolerance,
              frame.minY >= strip.minY - tolerance, frame.maxY <= strip.minY + strip.height / 2 else { return nil }
        return frame.maxY
    }
}

/// 当前窗口场景的状态栏矩形（`UIStatusBarManager.statusBarFrame`，场景坐标；全屏窗口即窗口坐标）。取前台激活的场景：
/// 竖向栏只出现在 iPhone（单场景），多窗口的 iPad 上不会用到。
enum SceneStatusBar {
    static func frame() -> CGRect? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        return scene?.statusBarManager?.statusBarFrame
    }
}

// MARK: - 视图

extension View {
    /// 全屏播放页：竖向栏时把收起按钮放进竖条（`NowPlayingCloseButtonPlacement`），顶栏随之不放按钮与占位
    /// （`\.nowPlayingTopBarShowsCloseButton`）。挂在 `.screenEdgeAvoidance()` 外面，读系统安全区；
    /// `onClose == nil`（主题预览里的示例页）或 iOS 27.1 以前原样返回，按钮留在顶栏。
    func nowPlayingSideBarCloseButton(onClose: (() -> Void)?) -> some View {
        modifier(NowPlayingSideBarCloseButtonModifier(onClose: onClose))
    }
}

private struct NowPlayingSideBarCloseButtonModifier: ViewModifier {
    let onClose: (() -> Void)?

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 27.1, *) {
            if let onClose {
                content.modifier(Host(onClose: onClose))
            } else {
                content
            }
        } else {
            content
        }
    }

    /// 窗口几何：本层在安全区内，窗口 = 尺寸 + 安全区（同 `LayoutDebugOverlay`）；状态栏矩形在几何变化时重读。
    private nonisolated struct WindowGeometry: Equatable, Sendable {
        var size: CGSize = .zero
        var insets = EdgeInsets()
        var statusBarFrame: CGRect?

        var windowSize: CGSize {
            CGSize(width: size.width + insets.leading + insets.trailing, height: size.height + insets.top + insets.bottom)
        }
    }

    @available(iOS 27.1, *)
    private struct Host: ViewModifier {
        let onClose: () -> Void

        @Environment(\.toolbarVerticalEdge) private var verticalEdge
        @Environment(\.layoutDirection) private var layoutDirection
        @State private var geometry = WindowGeometry()

        func body(content: Content) -> some View {
            let placement = NowPlayingCloseButtonPlacement.resolve(
                verticalEdge: verticalEdge,
                edgeInset: verticalEdge == .leading ? geometry.insets.leading : geometry.insets.trailing,
                container: geometry.windowSize,
                statusBarFrame: geometry.statusBarFrame
            )
            content
                .environment(\.nowPlayingTopBarShowsCloseButton, placement == .topBar)
                .onGeometryChange(for: WindowGeometry.self) { proxy in
                    WindowGeometry(size: proxy.size, insets: proxy.safeAreaInsets)
                } action: { measured in
                    var updated = measured
                    updated.statusBarFrame = Self.localStatusBarFrame(
                        windowWidth: measured.windowSize.width,
                        isRightToLeft: layoutDirection == .rightToLeft
                    )
                    // 相同的值不写回：免得几何回调与重绘互相触发（SEEK3 真机日志有 `Geometry action is cycling`）。
                    if geometry != updated { geometry = updated }
                }
                .overlay {
                    if case .sideBar(let center) = placement {
                        NowPlayingCloseButton(onClose: onClose)
                            // 竖条宽度固定（系统状态栏也不随字号放大），按钮限制在 xxxLarge 内免得超出竖条；
                            // 更大字号长按显示大内容查看器（同系统栏）。
                            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                            .accessibilityShowsLargeContentViewer()
                            .position(center)
                            .ignoresSafeArea(.container)
                    }
                }
        }

        /// 状态栏矩形换成按书写方向的坐标（物理坐标，RTL 时左右镜像），同 `ScreenEdgeAvoidance` 对保留区域的处理。
        private static func localStatusBarFrame(windowWidth: CGFloat, isRightToLeft: Bool) -> CGRect? {
            guard var frame = SceneStatusBar.frame() else { return nil }
            if isRightToLeft {
                frame.origin.x = windowWidth - frame.maxX
            }
            return frame
        }
    }
}

private nonisolated struct NowPlayingTopBarShowsCloseButtonKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    /// 顶栏是否放收起按钮（默认是）；全屏播放页把按钮挪进竖向栏的竖条时为 false（`nowPlayingSideBarCloseButton(onClose:)`）。
    nonisolated var nowPlayingTopBarShowsCloseButton: Bool {
        get { self[NowPlayingTopBarShowsCloseButtonKey.self] }
        set { self[NowPlayingTopBarShowsCloseButtonKey.self] = newValue }
    }
}
