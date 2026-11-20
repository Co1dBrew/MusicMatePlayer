import MusicMateCore
import SwiftUI

/// `vinyl` 模板（主题 `layoutId: vinyl`）：
/// - compact：顶栏（收起按钮在右上）→ 大唱片（中心圆形标签是当前封面，占直径 40%）→ 曲目信息 → 进度 → 播放控制 → 音量 + AirPlay 一行 → 队列按钮；
/// - wide：唱片在左，信息、控件与队列按钮在右；
/// - halfFold：唱片在折痕一侧（上 / 左），信息与控件在另一侧（下 / 右），分区用 `HalfFoldLayout`（`VinylLayoutPlan`）；次区够高时控件下方内嵌队列。
/// 队列按钮打开队列时，唱片的位置换成可滚动的 `NowPlayingQueuePanel`，再点恢复唱片（`NowPlayingRegionPlan`，与 classic 同一规则）。
/// Duo 外屏（窄屏 + 竖向栏，F7）的 compact 不用队列按钮：同一列播放器撑满第一屏，往下滑接队列，整页一起滚动（`NowPlayingQueuePage`）。
/// 唱片图优先用主题的 `vinylDisc`，没有就代码绘制（同心纹路）。图片只替换图形：控件、触控区与无障碍标签都来自
/// `NowPlayingControls.swift` 与 `QueueView`；唱片对 VoiceOver 隐藏、不接收点按。唱片播放时匀速旋转（`VinylSpinClock`），
/// 主题动效关闭、系统减少动态效果或示例内容时静止。装饰图放在唱片后方一侧。
struct VinylNowPlayingTemplate: NowPlayingTemplate {
    let context: NowPlayingLayoutContext

    @Environment(\.theme) private var theme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(context: NowPlayingLayoutContext) {
        self.context = context
    }

    var body: some View {
        switch context.form {
        case .compact:
            compact
        case .wide:
            wide
        case .halfFold:
            halfFold
        }
    }

    // MARK: 尺寸

    private var spacing: CGFloat { min(CGFloat(theme.shape.spacing), 16) }
    private var margin: CGFloat { max(16, CGFloat(theme.shape.spacing) + 4) }
    private var isAccessibilitySize: Bool { dynamicTypeSize.isAccessibilitySize }

    private var plan: VinylLayoutPlan {
        VinylLayoutPlan(
            form: context.form,
            container: context.size,
            margin: margin,
            spacing: spacing,
            isAccessibilitySize: isAccessibilitySize
        )
    }

    private func discView(diameter: CGFloat) -> some View {
        VinylDiscView(
            artwork: context.source.track?.artwork,
            diameter: diameter,
            isSpinning: VinylSpinClock.shouldSpin(
                isPlaying: context.source.status.isPlaying,
                motionEnabled: theme.motion.isEnabled,
                reduceMotion: reduceMotion,
                isSample: context.source.isSample
            )
        )
    }

    /// 填满所给区域、居中的唱片；直径再按实际区域夹一次（顶栏比预估高时也不越出分区）。
    private func discArea(maxDiameter: CGFloat) -> some View {
        GeometryReader { proxy in
            discView(diameter: max(0, min(maxDiameter, proxy.size.width, proxy.size.height)))
                .frame(width: proxy.size.width, height: proxy.size.height)
        }
    }

    private var regions: NowPlayingRegionPlan {
        context.regionPlan(layout: .vinyl, isAccessibilitySize: isAccessibilitySize)
    }

    /// 唱片区：填满所给区域的唱片（`discArea`），或队列打开时的队列面板。切换动效由 `NowPlayingView` 的 `withAnimation` 驱动。
    @ViewBuilder
    private func cover(_ regions: NowPlayingRegionPlan, maxDiameter: CGFloat) -> some View {
        if regions.cover == .queue {
            NowPlayingQueuePanel(source: context.source, actions: context.actions)
                .transition(.opacity)
        } else {
            discArea(maxDiameter: maxDiameter)
                .transition(.opacity)
        }
    }

    // MARK: compact

    private var compact: some View {
        let diameter = plan.discDiameter
        let regions = self.regions
        return Group {
            if regions.scrollsIntoQueue {
                // Duo 外屏（F7）：播放器撑满第一屏，往下滑接队列，整页一起滚动；左右边距由 List 行给。
                NowPlayingQueuePage(context: context, rowInset: margin, opensAtQueue: regions.opensAtQueue) {
                    compactPlayer(regions, diameter: diameter)
                }
            } else {
                fitOrScroll(compactPlayer(regions, diameter: diameter).padding(.horizontal, margin))
            }
        }
        .themedBackground(decoration: .topTrailing)
    }

    /// compact 的一列：顶栏 → 唱片（或队列）→ 信息 → 进度 → 播放控制 → 音量 + AirPlay（→ 队列按钮）。
    private func compactPlayer(_ regions: NowPlayingRegionPlan, diameter: CGFloat) -> some View {
        VStack(spacing: spacing) {
            NowPlayingTopBar(onClose: context.onClose)
            // 队列与唱片占同样高度，切换时下面的控件不跳动。
            cover(regions, maxDiameter: diameter)
                .frame(height: diameter)
            NowPlayingTrackInfo(source: context.source, actions: context.actions)
            NowPlayingProgressBar(source: context.source, actions: context.actions)
            NowPlayingTransportControls(source: context.source, actions: context.actions)
            Spacer(minLength: 0)
            outputAndQueueToggle(regions)
        }
        .padding(.bottom, 4)
    }

    // MARK: wide

    private var wide: some View {
        let plan = self.plan
        let regions = self.regions
        return VStack(spacing: 0) {
            NowPlayingTopBar(onClose: context.onClose)
                .padding(.horizontal, margin)
            HStack(spacing: margin) {
                // 队列打开时左栏整栏换成队列，右栏控件照常可用。
                cover(regions, maxDiameter: plan.discDiameter)
                    .frame(width: plan.discRegion.width)
                    .frame(maxHeight: .infinity)
                controlsColumn(regions: regions)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .padding([.horizontal, .bottom], margin)
        }
        .themedBackground(decoration: .bottomLeading)
    }

    // MARK: halfFold

    @ViewBuilder
    private var halfFold: some View {
        if let fold = context.form.halfFoldInfo {
            NowPlayingHalfFoldArrangement(fold: fold, container: context.size) { size in
                halfFoldPrimary(size: size)
            } secondary: { size in
                halfFoldSecondary(size: size)
            }
            .themedBackground(decoration: fold.orientation == .horizontal ? .topTrailing : .bottomLeading)
        } else {
            compact
        }
    }

    /// 主区：顶栏与唱片或队列（唱片直径按本区尺寸算，同 `VinylLayoutPlan` 的 halfFold 分区）。
    func halfFoldPrimary(size: CGSize) -> some View {
        VStack(spacing: 0) {
            NowPlayingTopBar(onClose: context.onClose)
                .padding(.horizontal, margin)
            cover(regions, maxDiameter: VinylLayoutPlan.halfFoldDiscDiameter(in: size, margin: margin, spacing: spacing))
                .padding(.horizontal, margin)
                .padding(.vertical, spacing)
        }
    }

    /// 次区：信息、进度、播放控制、音量 + AirPlay；够高时接内嵌队列，否则下面是队列按钮。
    func halfFoldSecondary(size: CGSize) -> some View {
        controlsColumn(regions: regions)
            .padding(.horizontal, margin)
            .padding(.vertical, spacing / 2)
    }

    // MARK: 共用

    /// 音量 + AirPlay 一行，下面按需接队列按钮。
    @ViewBuilder
    private func outputAndQueueToggle(_ regions: NowPlayingRegionPlan) -> some View {
        NowPlayingOutputControls(isLive: !context.source.isSample)
        if regions.showsQueueToggle {
            NowPlayingQueueToggle(isOn: context.isQueueShown, action: context.toggleQueue)
        }
    }

    /// 信息 + 进度 + 播放控制 + 音量 / AirPlay（+ 队列按钮）；`showsInlineQueue`（halfFold 次区够高）时下面接内嵌队列，
    /// 否则居中、放不下就滚动。
    @ViewBuilder
    private func controlsColumn(regions: NowPlayingRegionPlan) -> some View {
        let controls = VStack(spacing: spacing) {
            NowPlayingTrackInfo(source: context.source, actions: context.actions, alignment: .leading)
            NowPlayingProgressBar(source: context.source, actions: context.actions)
            NowPlayingTransportControls(source: context.source, actions: context.actions)
            outputAndQueueToggle(regions)
        }
        if regions.showsInlineQueue {
            VStack(spacing: spacing) {
                // 与队列行同一左右内边距：控件与队列左右对齐。
                controls
                    .padding(.horizontal, QueueView.horizontalInset(spacing: theme.shape.spacing))
                NowPlayingQueuePanel(source: context.source, actions: context.actions)
            }
        } else {
            fitOrScroll(controls.frame(maxHeight: .infinity))
        }
    }

    /// 放得下就不滚动（`Spacer` 才能撑开），放不下（如最大无障碍字号）才滚动，关键控件始终可达。
    private func fitOrScroll<Content: View>(_ content: Content) -> some View {
        ViewThatFits(in: .vertical) {
            content
            ScrollView {
                content
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }
}

// MARK: - 分区

/// vinyl 模板的分区（本页坐标，纯函数，供单测检查）：唱片区、唱片实际占的正方形、信息与控件区。
/// - compact：唱片居上，直径最多占高度的 42%（无障碍字号 28%），控件区在其下；
/// - wide：左右两栏，唱片在左栏居中；
/// - halfFold：直接用 `HalfFoldLayout` 的封面区 / 控件区，唱片放在封面区顶栏以下、四周留边，所以唱片与控件都不压折痕。
nonisolated struct VinylLayoutPlan: Equatable, Sendable {
    /// 封面标签占唱片直径的比例。
    static let labelFraction: CGFloat = 0.4
    /// 预估的顶栏高度（关闭按钮 44 pt）。
    static let topBarHeight: CGFloat = 44

    let discRegion: CGRect
    let discFrame: CGRect
    let controlsRegion: CGRect

    var discDiameter: CGFloat { discFrame.width }

    /// halfFold 主区里唱片的最大直径（与 `init` 的 halfFold 分支同一算法）：扣掉左右边距、顶栏与上下间距。
    static func halfFoldDiscDiameter(in size: CGSize, margin: CGFloat, spacing: CGFloat) -> CGFloat {
        side(width: max(0, size.width - margin * 2), height: max(0, size.height - topBarHeight - spacing * 2), minimum: 0)
    }

    init(form: NowPlayingForm, container: CGSize, margin: CGFloat, spacing: CGFloat, isAccessibilitySize: Bool) {
        let top = Self.topBarHeight
        switch form {
        case .compact:
            let fraction: CGFloat = isAccessibilitySize ? 0.28 : 0.42
            let diameter = Self.side(width: container.width - margin * 2, height: container.height * fraction, minimum: 96)
            discRegion = CGRect(x: 0, y: top, width: container.width, height: diameter + spacing * 2)
            discFrame = CGRect(x: (container.width - diameter) / 2, y: top + spacing, width: diameter, height: diameter)
            controlsRegion = CGRect(
                x: 0, y: discRegion.maxY,
                width: container.width, height: max(0, container.height - discRegion.maxY)
            )
        case .wide:
            // 两栏同 classic（`NowPlayingForm.wideColumns`）：平分，控件栏至少 320 pt，窄时唱片栏让出宽度。
            let columns = NowPlayingForm.wideColumns(width: container.width, margin: margin)
            let height = max(0, container.height - top - margin)
            discRegion = CGRect(x: margin, y: top, width: columns.artwork, height: height)
            controlsRegion = CGRect(x: margin * 2 + columns.artwork, y: top, width: columns.controls, height: height)
            let diameter = Self.side(width: columns.artwork, height: height - margin, minimum: 96)
            discFrame = CGRect(x: discRegion.midX - diameter / 2, y: discRegion.midY - diameter / 2, width: diameter, height: diameter)
        case .halfFold(let fold):
            let layout = HalfFoldLayout(container: container, fold: fold)
            discRegion = layout.artworkRegion
            controlsRegion = layout.controlsRegion
            let room = CGRect(
                x: discRegion.minX + margin,
                y: discRegion.minY + top + spacing,
                width: max(0, discRegion.width - margin * 2),
                height: max(0, discRegion.height - top - spacing * 2)
            )
            let diameter = Self.side(width: room.width, height: room.height, minimum: 0)
            discFrame = CGRect(x: room.midX - diameter / 2, y: room.midY - diameter / 2, width: diameter, height: diameter)
        }
    }

    /// 正方形边长：不超过宽、高，尽量不小于 `minimum`（宽度不够时以宽度为准）。
    private static func side(width: CGFloat, height: CGFloat, minimum: CGFloat) -> CGFloat {
        max(0, min(width, max(minimum, height)))
    }
}

// MARK: - 旋转

/// 唱片旋转：角度只由累计转动时长决定（纯函数）。状态只在开始 / 停止转动时写入，每帧由 `TimelineView` 的时刻读出角度；
/// 暂停时停在当前角度，继续时从该角度接着转。
nonisolated struct VinylSpinClock: Equatable, Sendable {
    /// 转一圈的秒数。
    static let secondsPerRevolution: TimeInterval = 8

    /// 之前各段转动累计的秒数。
    private(set) var accumulated: TimeInterval = 0
    /// 当前这段开始转动的时刻；静止时为 nil。
    private(set) var runningSince: Date?

    var isRunning: Bool { runningSince != nil }

    /// 开始 / 停止转动；重复设置同一状态不影响累计值。
    mutating func setRunning(_ running: Bool, at date: Date) {
        if running {
            if runningSince == nil {
                runningSince = date
            }
        } else if let start = runningSince {
            accumulated += max(0, date.timeIntervalSince(start))
            runningSince = nil
        }
    }

    /// 截至 `date` 的累计转动秒数（早于本段开始的时刻不倒退）。
    func elapsed(at date: Date) -> TimeInterval {
        accumulated + (runningSince.map { max(0, date.timeIntervalSince($0)) } ?? 0)
    }

    /// `date` 时刻的角度（度，0..<360）。
    func degrees(at date: Date) -> Double {
        Self.degrees(forElapsed: elapsed(at: date))
    }

    /// 由累计转动秒数算角度（度，0..<360）。
    static func degrees(
        forElapsed elapsed: TimeInterval,
        secondsPerRevolution: TimeInterval = VinylSpinClock.secondsPerRevolution
    ) -> Double {
        guard elapsed.isFinite, elapsed > 0, secondsPerRevolution > 0 else { return 0 }
        return (elapsed / secondsPerRevolution).truncatingRemainder(dividingBy: 1) * 360
    }

    /// 是否转：正在播放，且主题动效打开、系统没开减少动态效果、不是示例内容。
    static func shouldSpin(isPlaying: Bool, motionEnabled: Bool, reduceMotion: Bool, isSample: Bool) -> Bool {
        isPlaying && motionEnabled && !reduceMotion && !isSample
    }
}

// MARK: - 唱片图形

/// 唱片（纯装饰）：唱片图 + 中心圆形封面标签，按 `VinylSpinClock` 旋转。对 VoiceOver 隐藏（曲目信息由文字朗读），不接收点按。
private struct VinylDiscView: View {
    let artwork: ArtworkSource?
    let diameter: CGFloat
    let isSpinning: Bool

    @Environment(\.theme) private var theme
    @State private var clock = VinylSpinClock()

    var body: some View {
        let isDrawn = theme.assets.vinylDisc == nil
        TimelineView(.animation(minimumInterval: nil, paused: !isSpinning)) { timeline in
            VinylRecord(artwork: artwork, diameter: diameter)
                .equatable()
                .rotationEffect(.degrees(clock.degrees(at: timeline.date)))
        }
        .frame(width: diameter, height: diameter)
        .background {
            if isDrawn {
                // 阴影放在不转的底盘上，旋转时不用每帧重算。
                Circle()
                    .fill(VinylRecord.vinylColor)
                    .shadow(color: theme.shadowColor, radius: theme.shape.shadowRadius, y: theme.shape.shadowRadius / 3)
            }
        }
        .overlay {
            if isDrawn {
                VinylSheen(diameter: diameter)
            }
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
        .onAppear {
            clock.setRunning(isSpinning, at: .now)
        }
        .onChange(of: isSpinning) { _, spinning in
            clock.setRunning(spinning, at: .now)
        }
    }
}

/// 一张唱片的图形（不含旋转）：唱片图或代码绘制的唱片 + 封面标签 + 中心孔。输入不变就不重算，旋转时每帧只改变换。
private struct VinylRecord: View, Equatable {
    /// 代码绘制唱片的底色（黑胶本身的颜色，不随主题变）。
    nonisolated static let vinylColor = Color(red: 0.07, green: 0.07, blue: 0.08)

    let artwork: ArtworkSource?
    let diameter: CGFloat

    @Environment(\.theme) private var theme

    nonisolated static func == (lhs: VinylRecord, rhs: VinylRecord) -> Bool {
        lhs.artwork == rhs.artwork && lhs.diameter == rhs.diameter
    }

    var body: some View {
        let hole = max(3, diameter * 0.025)
        ZStack {
            if let image = theme.assets.vinylDisc {
                ThemeImageView(source: image.source, packageDirectory: theme.packageDirectory)
            } else {
                VinylGrooves()
            }
            ArtworkView(source: artwork, size: diameter * VinylLayoutPlan.labelFraction)
                .clipShape(Circle())
            Circle()
                .fill(theme.colors.background)
                .frame(width: hole, height: hole)
        }
        .frame(width: diameter, height: diameter)
    }
}

/// 代码绘制的唱片（主题没有 vinylDisc 时）：黑胶底色 + 同心纹路 + 外缘高光。
private struct VinylGrooves: View {
    var body: some View {
        let base = VinylRecord.vinylColor
        Canvas { context, size in
            let radius = min(size.width, size.height) / 2
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            func circle(_ r: CGFloat) -> Path {
                Path(ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))
            }
            context.fill(circle(radius), with: .color(base))
            let grooves = 30
            for index in 0..<grooves {
                let r = radius * (0.43 + 0.53 * CGFloat(index) / CGFloat(grooves - 1))
                let opacity = index.isMultiple(of: 5) ? 0.11 : 0.05
                context.stroke(circle(r), with: .color(.white.opacity(opacity)), lineWidth: max(0.5, radius * 0.005))
            }
            context.stroke(circle(radius - 0.75), with: .color(.white.opacity(0.14)), lineWidth: 1.5)
        }
    }
}

/// 不随唱片转动的反光（只给代码绘制的唱片），避开中心标签。
private struct VinylSheen: View {
    let diameter: CGFloat

    var body: some View {
        AngularGradient(
            colors: [.clear, .white.opacity(0.13), .clear, .clear, .white.opacity(0.09), .clear, .clear],
            center: .center
        )
        .mask {
            Circle().strokeBorder(lineWidth: diameter * (0.5 - VinylLayoutPlan.labelFraction / 2))
        }
        .frame(width: diameter, height: diameter)
    }
}
