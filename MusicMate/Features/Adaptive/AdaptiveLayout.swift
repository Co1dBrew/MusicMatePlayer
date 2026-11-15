import CoreGraphics

// 自适应布局的纯函数（PRD FR-AD-01、流程 C）：常驻栏阈值、折痕检测、系统分栏比例、折痕避让、常驻栏分区、铰链反馈。
// 全部 nonisolated、不依赖 iOS 27.1 类型，iOS 26 与单测都能用；视图层在 `AdaptiveViews.swift`。

// MARK: - 常驻栏

/// 宽布局策略：只看**标签内容区的可用宽度**（安全区内，已扣掉竖向标签栏 / 侧栏；`MainTabView` 在选中标签里量），
/// 不看机型、不把 regular size class 当成 Duo 内屏。
///
/// 阈值 860 pt 的取舍（常驻栏 300–380 pt，到阈值时取下限 300，内容区至少约 560 pt，比任何 iPhone 竖屏都宽）：
/// - iPhone 竖屏 375–440；横屏扣掉两侧安全区约 750–830 → 不显示；
/// - iPhone Duo 内屏竖持约 626 → 不显示；横持约 890 → 显示（PRD FR-AD-01、流程 C：内屏横持时常驻“正在播放 / 队列”栏）。
///   890 时常驻栏 300、内容区约 590。Duo 内屏横持（iOS 27.1+）是竖向栏布局：状态栏在右侧竖条（trailing 安全区，已不计入宽度），
///   标签栏是否摆进这条竖条由系统决定（`toolbarVerticalEdge`），前提是 TabView 贴着右缘（`MainTabView`）；不竖放时标签栏是
///   内容底部的悬浮条，同样不占宽度（不是顶部标签栏）。iPad 上是顶部悬浮标签栏；用户展开侧栏挤窄内容区时按内容区宽度走
///   （可能收起常驻栏），收起侧栏即恢复；
/// - iPad 11 英寸级竖屏 744–834 → 不显示（内容区优先）；13 英寸竖屏 1024 / 1032 与所有 iPad 横屏 1133–1376 → 显示；
/// - 阈值离 iPhone 横屏（最宽约 832）、11 英寸竖屏（834）与 Duo 横持（890）各有 26–30 pt 余量，安全区小幅变化不会来回切换；
///   Duo 横持的安全区内宽度以真机为准（M0 F5），低于 860 时要回头调整阈值。
/// Split View / 台前调度窗口同样只按窗口宽度走。
nonisolated enum AdaptiveLayoutPolicy {
    /// 显示常驻栏所需的最小可用宽度。
    static let dockedPlayerMinimumWidth: CGFloat = 860
    /// 常驻栏宽度：可用宽度的 30%，限制在此范围内。
    static let dockedPlayerWidthRange: ClosedRange<CGFloat> = 300...380

    /// 常驻栏已显示时，可用宽度低于这个值才收起（滞回，SEEK3）。Duo 内屏横持约 867，只比显示门槛多 7 pt：
    /// 安全区、竖向栏、迷你播放条显隐带来的几 pt 变化不能让常驻栏来回切换（每次切换都重建常驻栏、打断栏内的拖动）。
    static let dockedPlayerHideBelowWidth: CGFloat = 840

    static func showsDockedPlayer(availableWidth: CGFloat) -> Bool {
        availableWidth >= dockedPlayerMinimumWidth
    }

    /// 带滞回的显隐（`MainTabView` 用）：未显示时可用宽度 ≥ 860 才显示，已显示时 < 840 才收起，两者之间保持原状。
    static func showsDockedPlayer(availableWidth: CGFloat, isShown: Bool) -> Bool {
        isShown ? availableWidth >= dockedPlayerHideBelowWidth : showsDockedPlayer(availableWidth: availableWidth)
    }

    static func dockedPlayerWidth(availableWidth: CGFloat) -> CGFloat {
        min(max(availableWidth * 0.3, dockedPlayerWidthRange.lowerBound), dockedPlayerWidthRange.upperBound)
    }

    /// 迷你播放条：有当前曲目且没有常驻栏时才显示（两者互斥，不出现两套入口）。
    static func showsMiniPlayer(isDockedPlayerVisible: Bool, hasCurrentTrack: Bool) -> Bool {
        hasCurrentTrack && !isDockedPlayerVisible
    }

    /// iOS 26.0 的迷你播放条：26.0 没有 `tabViewBottomAccessory(isEnabled:)`，附件一直挂着、关不掉，这里只决定附件里放不放
    /// 迷你播放条——有常驻栏时不放（附件内容为空），否则放（没有当前曲目时显示“未在播放”）。与 `showsMiniPlayer`（26.1+）一样
    /// 不和常驻栏同时出现；为什么不按条件挂附件见 `MiniPlayerAccessory`。
    static func showsMiniPlayerInPersistentAccessory(isDockedPlayerVisible: Bool) -> Bool {
        !isDockedPlayerVisible
    }
}

// MARK: - 折痕检测

/// `ReservedRegion` 的轻量快照：`frame` 为读取它的 GeometryProxy 的本地坐标（物理方向，不随 RTL 镜像）。
nonisolated struct ReservedRegionSnapshot: Equatable, Sendable {
    var frame: CGRect
    var isActive: Bool
}

/// division 保留区域 → 半折信息。
nonisolated enum HalfFoldDetector {
    /// - 只取激活的区域（division 只在折叠姿态激活）；多个时取面积最大的（同面积取更长的）；
    /// - 方向：区域宽 ≥ 高为横向折痕（内容分上下），否则为竖直折痕（分左右）；
    /// - `containerGlobalFrame`：读取区域的 GeometryProxy 的全局 frame，用来把本地坐标换成全局坐标
    ///   （`\.nowPlayingHalfFold` 约定为全局坐标，正在播放页再用 `localized(to:)` 换回自身坐标）。
    /// 没有激活区域时为 nil。结果标记 `isSystemReported`（真实折痕，可用 `ArrangementView`）。
    static func halfFold(from regions: [ReservedRegionSnapshot], containerGlobalFrame: CGRect) -> HalfFoldInfo? {
        let candidates = regions.filter { region in
            let frame = region.frame
            return region.isActive && !frame.isNull && !frame.isInfinite && (frame.width > 0 || frame.height > 0)
        }
        guard let crease = candidates.max(by: { rank($0.frame) < rank($1.frame) })?.frame else { return nil }
        return HalfFoldInfo(
            creaseFrame: crease.offsetBy(dx: containerGlobalFrame.minX, dy: containerGlobalFrame.minY),
            orientation: crease.width >= crease.height ? .horizontal : .vertical,
            isSystemReported: true
        )
    }

    private static func rank(_ frame: CGRect) -> (CGFloat, CGFloat) {
        (frame.width * frame.height, frame.width + frame.height)
    }
}

// MARK: - 系统分栏比例

/// `ArrangementView(.split)` 主区（封面）所占比例，让分界落在折痕中线上（`splitArrangementLayoutRatio`）。
/// 系统选哪条轴由它决定，两条轴的理想比例都按折痕中线给出；限制在 `ratioRange`，免得一块过小。
nonisolated struct HalfFoldSplit: Equatable, Sendable {
    static let ratioRange: ClosedRange<CGFloat> = 0.2...0.8

    /// 左右分时主区所占宽度比例：折痕中线 x / 容器宽。
    let horizontalRatio: CGFloat
    /// 上下分时主区所占高度比例：折痕中线 y / 容器高。
    let verticalRatio: CGFloat

    /// `fold` 为容器坐标（`HalfFoldInfo.localized(to:)` 之后）。
    init(container: CGSize, fold: HalfFoldInfo) {
        horizontalRatio = Self.ratio(fold.creaseFrame.midX, of: container.width)
        verticalRatio = Self.ratio(fold.creaseFrame.midY, of: container.height)
    }

    private static func ratio(_ position: CGFloat, of length: CGFloat) -> CGFloat {
        guard length > 0 else { return 0.5 }
        return min(max(position / length, ratioRange.lowerBound), ratioRange.upperBound)
    }
}

// MARK: - 折痕避让

/// 让内容避开折痕：折痕（四周加 `gap`）与容器相交时，取容器里不与它相交的最大矩形（折痕上 / 下 / 左 / 右四块中面积最大者）；
/// 不相交时为整个容器。`ArrangementView` 的两块由系统定位，块内再用它避让，关键按钮就不会落在折痕上。
nonisolated enum CreaseAvoidance {
    static func contentRect(in bounds: CGRect, avoiding creases: [CGRect], gap: CGFloat = HalfFoldLayout.defaultGap) -> CGRect {
        creases.reduce(bounds) { rect, crease in contentRect(in: rect, avoiding: crease, gap: gap) }
    }

    static func contentRect(in bounds: CGRect, avoiding crease: CGRect, gap: CGFloat) -> CGRect {
        let blocked = crease.insetBy(dx: -gap, dy: -gap)
        guard blocked.intersects(bounds) else { return bounds }
        let candidates = [
            CGRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: blocked.minY - bounds.minY),
            CGRect(x: bounds.minX, y: blocked.maxY, width: bounds.width, height: bounds.maxY - blocked.maxY),
            CGRect(x: bounds.minX, y: bounds.minY, width: blocked.minX - bounds.minX, height: bounds.height),
            CGRect(x: blocked.maxX, y: bounds.minY, width: bounds.maxX - blocked.maxX, height: bounds.height),
        ].filter { $0.width > 0 && $0.height > 0 }
        return candidates.max { $0.width * $0.height < $1.width * $1.height }
            ?? CGRect(origin: bounds.origin, size: .zero)
    }
}

// MARK: - 常驻栏分区

/// 常驻栏的分区（本栏坐标）：没有折痕时整栏一列；横向折痕穿过本栏时上块放封面与信息、下块放控制与队列（`HalfFoldLayout`）；
/// 竖直折痕穿过本栏（窄栏不宜再分左右）时整列放进折痕一侧较大的一块。
nonisolated struct DockedPlayerLayout: Equatable, Sendable {
    /// 封面与信息；单列时也放控制与队列。
    let primary: CGRect
    /// 控制与队列；nil 为单列。
    let secondary: CGRect?

    /// `fold` 为本栏坐标（`localized(to:)` 之后），nil 为没有折痕穿过本栏。
    init(size: CGSize, fold: HalfFoldInfo?) {
        let bounds = CGRect(origin: .zero, size: size)
        switch fold?.orientation {
        case .horizontal?:
            let layout = HalfFoldLayout(container: size, fold: fold!)
            primary = layout.artworkRegion
            secondary = layout.controlsRegion
        case .vertical?:
            primary = CreaseAvoidance.contentRect(in: bounds, avoiding: [fold!.creaseFrame])
            secondary = nil
        case nil:
            primary = bounds
            secondary = nil
        }
    }
}

// MARK: - 常驻栏头部尺寸

/// 常驻栏单列（`DockedPlayerLayout.secondary == nil`）时播放器头部的尺寸。单列整栏是一个 List（播放器头部 + 队列一起上下滚动，
/// 往上推时头部滚出视野、整栏变成队列），所以不再为队列预留高度：
/// - 封面是方形大图，边长取 min(内容宽度, 栏高 × 45%)，限制在 120–320 pt（任何情况下都不超过内容宽度）；
/// - 封面上方留 `topSpacing`（安全区之下 20 pt），不贴顶。
/// 默认字号下：Duo 内屏横持（栏约 300×635，内容宽 268）封面 268（宽度先到，高度上限约 285），头部之下先露出队列标题行，往上推看队列；
/// 13 英寸 iPad 竖屏（内容宽约 278、栏高约 1300）封面取满宽；iPad 横屏（内容宽 326–348）封面取上限 320；栏高低于约 267 pt 时封面停在 120。
nonisolated struct DockedPanelSizing: Equatable, Sendable {
    /// 封面边长相对栏高的上限比例。
    static let artworkHeightShare: CGFloat = 0.45
    /// 封面边长范围。
    static let artworkRange: ClosedRange<CGFloat> = 120...320
    /// 封面上方的留白（安全区之下）。
    static let topSpacing: CGFloat = 20

    let artworkSide: CGFloat

    /// - `height`：栏高（安全区内，即单列 List 的可见高度）；`width`：内容宽度（栏宽减左右边距）。
    init(height: CGFloat, width: CGFloat) {
        let width = max(0, width)
        let preferred = min(width, max(0, height) * Self.artworkHeightShare)
        let clamped = min(max(preferred, Self.artworkRange.lowerBound), Self.artworkRange.upperBound)
        artworkSide = min(clamped, width).rounded(.down)
    }
}

// MARK: - 铰链

/// 铰链只用于细节反馈、不驱动布局：只在进入 / 退出半开（`partiallyOpen`）时各反馈一次，角度连续变化不触发。
nonisolated enum HingeTransition: Equatable, Sendable {
    case enteredHalfOpen
    case leftHalfOpen

    static func between(wasHalfOpen: Bool, isHalfOpen: Bool) -> HingeTransition? {
        switch (wasHalfOpen, isHalfOpen) {
        case (false, true): .enteredHalfOpen
        case (true, false): .leftHalfOpen
        default: nil
        }
    }

    /// 是否给触感反馈：Reduce Motion 打开时不给。
    static func playsHaptic(reduceMotion: Bool) -> Bool {
        !reduceMotion
    }

    /// 日志文案（只记状态）。
    var logMessage: String {
        switch self {
        case .enteredHalfOpen: "hinge: entered half-open"
        case .leftHalfOpen: "hinge: left half-open"
        }
    }
}
