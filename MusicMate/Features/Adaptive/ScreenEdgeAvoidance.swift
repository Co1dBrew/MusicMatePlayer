import SwiftUI

// 正在播放页（覆盖层）与常驻栏在**安全区之外**再让出的边距：容器圆角（`GeometryProxy.containerCornerInsets`）与
// iOS 27.1+ 激活的 occlusion 保留区域。Duo 内屏横持时状态栏移到侧边、顶部安全区为 0，前摄挖孔只报成 occlusion、
// 不算进安全区，内容原来会顶着屏幕上沿、钻到挖孔下面。

// MARK: - 纯函数

/// 避让计算（纯函数，单测覆盖）：每个障碍物（圆角占的角块、occlusion 区域）只推开**代价最小**的一条边——
/// 把这条边内移到障碍物另一侧所需距离最小者（贴顶的挖孔推顶边、角块推较短的一边）；各边取所有障碍物的最大值。
/// 坐标为容器本地坐标、按书写方向（x 从 leading 量起）；不在容器内的障碍物忽略；
/// 推开任何一边都要超过该方向 `maximumFraction` 的障碍物也忽略（不为避让把页面挤没）。
nonisolated enum ScreenEdgeAvoidance {
    /// 按书写方向的内边距。
    nonisolated struct Insets: Equatable, Sendable {
        var top: CGFloat = 0
        var leading: CGFloat = 0
        var bottom: CGFloat = 0
        var trailing: CGFloat = 0

        static let zero = Insets()
    }

    /// occlusion 区域外再留的间隙。
    static let occlusionGap: CGFloat = 4
    /// 单个障碍物最多让出该方向尺寸的比例。
    static let maximumFraction: CGFloat = 0.25

    static func insets(container: CGSize, obstacles: [CGRect]) -> Insets {
        let bounds = CGRect(origin: .zero, size: container)
        var result = Insets.zero
        for obstacle in obstacles {
            let area = obstacle.intersection(bounds)
            guard !area.isNull, area.width > 0, area.height > 0 else { continue }
            // 把每条边内移到障碍物另一侧所需的距离，取最小者（同值时先上下、后左右）。
            let top = area.maxY
            let bottom = container.height - area.minY
            let leading = area.maxX
            let trailing = container.width - area.minX
            let cheapest = min(top, bottom, leading, trailing)
            let isVertical = cheapest == top || cheapest == bottom
            guard cheapest <= (isVertical ? container.height : container.width) * maximumFraction else { continue }
            if cheapest == top {
                result.top = max(result.top, top)
            } else if cheapest == bottom {
                result.bottom = max(result.bottom, bottom)
            } else if cheapest == leading {
                result.leading = max(result.leading, leading)
            } else {
                result.trailing = max(result.trailing, trailing)
            }
        }
        return result
    }

    /// 四个角被容器圆角占去的尺寸 → 角块矩形（尺寸为 0 的角在 `insets` 里自然忽略）。
    /// - Parameter sideBarEdge: 外屏竖向栏所在的边（F5）：这一边的两个角在竖条里、安全区之外，内容本来就停在竖条旁边，不再避让
    ///   （照算会把竖条宽度又让一遍：Duo 外屏竖持实测内容右侧多空出 84 pt，正好一条竖条宽）。nil 时四个角都算。
    static func cornerObstacles(
        in size: CGSize,
        topLeading: CGSize,
        topTrailing: CGSize,
        bottomLeading: CGSize,
        bottomTrailing: CGSize,
        sideBarEdge: HorizontalEdge? = nil
    ) -> [CGRect] {
        let topLeading = sideBarEdge == .leading ? .zero : topLeading
        let bottomLeading = sideBarEdge == .leading ? .zero : bottomLeading
        let topTrailing = sideBarEdge == .trailing ? .zero : topTrailing
        let bottomTrailing = sideBarEdge == .trailing ? .zero : bottomTrailing
        return [
            CGRect(origin: .zero, size: topLeading),
            CGRect(origin: CGPoint(x: size.width - topTrailing.width, y: 0), size: topTrailing),
            CGRect(origin: CGPoint(x: 0, y: size.height - bottomLeading.height), size: bottomLeading),
            CGRect(
                origin: CGPoint(x: size.width - bottomTrailing.width, y: size.height - bottomTrailing.height),
                size: bottomTrailing
            ),
        ]
    }

    /// 哪一边的角不用避让（`cornerObstacles(sideBarEdge:)`）：只在外屏这类窄屏（compact）有竖向栏时是竖向栏那一边。
    /// 宽屏（Duo 内屏横持，有常驻栏）、没有竖向栏（普通 iPhone、iPad）时为 nil，照旧四个角都算。
    static func sideBarEdge(verticalEdge: HorizontalEdge?, horizontalSizeClass: UserInterfaceSizeClass?) -> HorizontalEdge? {
        horizontalSizeClass == .compact ? verticalEdge : nil
    }
}

// MARK: - 视图

extension View {
    /// 在安全区之外再让出容器圆角与激活的 occlusion 区域（`ScreenEdgeAvoidance`）。用 `safeAreaPadding` 加进安全区，
    /// 所以内容（含内部 GeometryReader 量到的尺寸）避开它们，而忽略安全区的主题背景照常铺满。
    /// 挂在正在播放页与常驻栏外层；`isEnabled == false`（主题预览里的缩略页）时原样返回。
    func screenEdgeAvoidance(isEnabled: Bool = true) -> some View {
        modifier(ScreenEdgeAvoidanceModifier(isEnabled: isEnabled))
    }
}

private struct ScreenEdgeAvoidanceModifier: ViewModifier {
    let isEnabled: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if isEnabled {
            if #available(iOS 27.1, *) {
                content.modifier(SideBarAware())
            } else {
                content.modifier(Avoidance(sideBarEdge: nil))
            }
        } else {
            content
        }
    }

    /// 读竖向栏所在的边与水平尺寸类别（iOS 27.1+；更早的系统没有竖向栏），定下哪一边的角不用避让。
    @available(iOS 27.1, *)
    private struct SideBarAware: ViewModifier {
        @Environment(\.toolbarVerticalEdge) private var verticalEdge
        @Environment(\.horizontalSizeClass) private var horizontalSizeClass

        func body(content: Content) -> some View {
            content.modifier(Avoidance(
                sideBarEdge: ScreenEdgeAvoidance.sideBarEdge(verticalEdge: verticalEdge, horizontalSizeClass: horizontalSizeClass)
            ))
        }
    }
}

private struct Avoidance: ViewModifier {
    /// 不用避让角的那一边（外屏竖向栏所在的边），见 `ScreenEdgeAvoidance.sideBarEdge(verticalEdge:horizontalSizeClass:)`。
    let sideBarEdge: HorizontalEdge?

    @Environment(\.layoutDirection) private var layoutDirection

    func body(content: Content) -> some View {
        GeometryReader { proxy in
            content
                .safeAreaPadding(Self.insets(in: proxy, isRightToLeft: layoutDirection == .rightToLeft, sideBarEdge: sideBarEdge))
        }
    }

    private static func insets(in proxy: GeometryProxy, isRightToLeft: Bool, sideBarEdge: HorizontalEdge?) -> EdgeInsets {
        let size = proxy.size
        let corners = proxy.containerCornerInsets
        var obstacles = ScreenEdgeAvoidance.cornerObstacles(
            in: size,
            topLeading: corners.topLeading,
            topTrailing: corners.topTrailing,
            bottomLeading: corners.bottomLeading,
            bottomTrailing: corners.bottomTrailing,
            sideBarEdge: sideBarEdge
        )
        if #available(iOS 27.1, *) {
            let gap = ScreenEdgeAvoidance.occlusionGap
            obstacles += ReservedRegionReader.snapshots(in: proxy, kind: .occlusion)
                .filter(\.isActive)
                .map { region in
                    // 保留区域是物理坐标；换成按书写方向的坐标（RTL 时左右镜像），再向外留出间隙。
                    var frame = region.frame
                    if isRightToLeft {
                        frame.origin.x = size.width - frame.maxX
                    }
                    return frame.insetBy(dx: -gap, dy: -gap)
                }
        }
        let insets = ScreenEdgeAvoidance.insets(container: size, obstacles: obstacles)
        return EdgeInsets(top: insets.top, leading: insets.leading, bottom: insets.bottom, trailing: insets.trailing)
    }
}
