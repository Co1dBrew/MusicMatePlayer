import CoreGraphics

// 自适应布局的纯函数（PRD FR-AD-01、流程 C）：常驻栏阈值、折痕检测、系统分栏比例、折痕避让、常驻栏分区、铰链反馈。
// 全部 nonisolated、不依赖 iOS 27.1 类型，iOS 26 与单测都能用；视图层在 `AdaptiveViews.swift`。

// MARK: - 常驻栏

/// 宽布局策略：只看主界面**安全区内的可用宽度**，不看机型、不把 regular size class 当成 Duo 内屏。
///
/// 阈值 860 pt 的取舍（常驻栏 300–380 pt，到阈值时取下限 300，内容区至少约 560 pt，比任何 iPhone 竖屏都宽）：
/// - iPhone 竖屏 375–440；横屏扣掉两侧安全区约 750–830 → 不显示；
/// - iPhone Duo 内屏竖持约 626 → 不显示；横持约 890 → 显示（PRD FR-AD-01、流程 C：内屏横持时常驻“正在播放 / 队列”栏）。
///   890 时常驻栏 300、内容区约 590。regular 宽度下 `.sidebarAdaptable` 默认是顶部标签栏，不占内容宽度；
///   用户手动展开侧栏时内容区会变窄，收起即恢复，不为此单独处理；
/// - iPad 11 英寸级竖屏 744–834 → 不显示（内容区优先）；13 英寸竖屏 1024 / 1032 与所有 iPad 横屏 1133–1376 → 显示；
/// - 阈值离 iPhone 横屏（最宽约 832）、11 英寸竖屏（834）与 Duo 横持（890）各有 26–30 pt 余量，安全区小幅变化不会来回切换；
///   Duo 横持的安全区内宽度以真机为准（M0 F5），低于 860 时要回头调整阈值。
/// Split View / 台前调度窗口同样只按窗口宽度走。
nonisolated enum AdaptiveLayoutPolicy {
    /// 显示常驻栏所需的最小可用宽度。
    static let dockedPlayerMinimumWidth: CGFloat = 860
    /// 常驻栏宽度：可用宽度的 30%，限制在此范围内。
    static let dockedPlayerWidthRange: ClosedRange<CGFloat> = 300...380

    static func showsDockedPlayer(availableWidth: CGFloat) -> Bool {
        availableWidth >= dockedPlayerMinimumWidth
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

// MARK: - 常驻栏高度分配

/// 常驻栏单列（`DockedPlayerLayout.secondary == nil`）时的高度分配：内容区高宽（扣掉上下内边距与左右边距）→ 封面形态与边长、预计留给队列卡片的高度。
/// 曲目信息与控件区（进度、一行播放控制、音量与 AirPlay 一行）的高度由视图实测后传入（随字号、主题变化），标题行按 44 pt 算：
/// - 先给队列留内容高度的 38%，且不少于 240 pt（紧凑队列卡片：标题行、两个分区标题 + 约 3 行）；
/// - 剩下的给曲目信息上方的大封面，不超过内容宽度与 320 pt；不足 120 pt 时改为 56 pt 小图与曲目信息、“展开”按钮并排一行
///   （标题行并入这一行），省下的高度全给队列。
/// 默认字号下：Duo 内屏横持（内容约 268×611）并排、队列约 347 pt；11 英寸 iPad 横屏（约 326×766）刚好放下约 138 pt 的大封面；
/// 13 英寸 iPad 竖屏（约 278×1276）大封面取满宽；内容高度低于约 736 pt 都走并排。
/// 极矮（内容高约 410 以下）时并排后队列仍不到 35%，全部队列从“展开”看。
/// 队列是弹性的，实际拿到剩下的全部；`queueHeight` 只用于判断与测试。
nonisolated struct DockedPanelSizing: Equatable, Sendable {
    enum ArtworkPlacement: Equatable, Sendable {
        /// 大封面在曲目信息上方，标题行单独一行。
        case stacked
        /// 小封面、曲目信息与“展开”按钮并排一行。
        case inline
    }

    /// 队列至少分到的内容高度比例。
    static let queueShare: CGFloat = 0.38
    /// 队列至少分到的高度（紧凑队列卡片：标题行、两个分区标题 + 约 3 行）。
    static let queueMinimumHeight: CGFloat = 240
    /// 大封面边长范围；算出来低于下限时改为并排。
    static let stackedArtworkRange: ClosedRange<CGFloat> = 120...320
    /// 并排时的小封面边长。
    static let inlineArtworkSide: CGFloat = 56
    /// 标题行高度（“展开”按钮的 44 pt 点按区）。
    static let headerHeight: CGFloat = 44
    /// 实测之前用的估计值（默认字号：曲目信息三行；控件区为进度、一行播放控制、音量与 AirPlay 一行，含间距）。
    static let estimatedInfoHeight: CGFloat = 68
    static let estimatedControlsHeight: CGFloat = 168

    let placement: ArtworkPlacement
    let artworkSide: CGFloat
    /// 预计留给队列卡片的高度（含卡片顶部内边距）。
    let queueHeight: CGFloat

    /// - `spacing`：各块之间的间距（常驻栏的 VStack spacing）。
    init(height: CGFloat, width: CGFloat, infoHeight: CGFloat, controlsHeight: CGFloat, spacing: CGFloat) {
        let height = max(0, height)
        let queueTarget = min(height, max(height * Self.queueShare, Self.queueMinimumHeight))
        // 大封面：标题行、封面、曲目信息、控件区、队列五块，四个间距。
        let stackedChrome = Self.headerHeight + infoHeight + controlsHeight + 4 * spacing
        let stackedSide = min(height - stackedChrome - queueTarget, max(0, width), Self.stackedArtworkRange.upperBound)
            .rounded(.down)
        if stackedSide >= Self.stackedArtworkRange.lowerBound {
            placement = .stacked
            artworkSide = stackedSide
            queueHeight = height - stackedChrome - stackedSide
        } else {
            // 并排：一行（小封面、曲目信息、“展开”取最高）、控件区、队列三块，两个间距。
            let row = max(Self.inlineArtworkSide, infoHeight, Self.headerHeight)
            placement = .inline
            artworkSide = Self.inlineArtworkSide
            queueHeight = max(0, height - row - controlsHeight - 2 * spacing)
        }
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
