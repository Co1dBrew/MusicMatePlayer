import MusicMateCore
import SwiftUI

/// `classic` 模板：
/// - compact：顶栏（收起按钮在右上）→ 封面 → 曲目信息 → 进度 → 播放控制 → 音量 + AirPlay 一行 → 队列按钮；
/// - wide：封面在左，信息、控件与队列按钮在右；
/// - halfFold：封面与信息在折痕一侧（上 / 左），控件在另一侧（下 / 右），两侧按 `HalfFoldLayout` 离折痕留出间隙；次区够高时控件下方内嵌队列。
/// 队列按钮打开队列时，封面的位置（compact 的封面、wide 的左栏、halfFold 主区的封面）换成可滚动的 `NowPlayingQueuePanel`，
/// 再点恢复封面（`NowPlayingRegionPlan`，开关状态在 `NowPlayingView`）。
/// Duo 外屏（窄屏 + 竖向栏，F7）的 compact 不用队列按钮：同一列播放器撑满第一屏，往下滑接队列，整页一起滚动（`NowPlayingQueuePage`）。
/// 封面尺寸按 `theme.shape.artworkScale`，圆角与阴影由 `ArtworkView` 取主题；放不下（如最大无障碍字号）时滚动。
struct ClassicNowPlayingTemplate: NowPlayingTemplate {
    let context: NowPlayingLayoutContext

    @Environment(\.theme) private var theme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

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

    /// 纵向间距：取主题间距，最多 16，免得常用字号下也要滚动。
    private var spacing: CGFloat { min(CGFloat(theme.shape.spacing), 16) }
    private var margin: CGFloat { max(16, CGFloat(theme.shape.spacing) + 4) }
    private var isAccessibilitySize: Bool { dynamicTypeSize.isAccessibilitySize }
    private var regions: NowPlayingRegionPlan {
        context.regionPlan(layout: .classic, isAccessibilitySize: isAccessibilitySize)
    }

    private func artworkSide(width: CGFloat, height: CGFloat) -> CGFloat {
        max(96, min(width * CGFloat(theme.shape.artworkScale), height))
    }

    private func artwork(side: CGFloat) -> some View {
        let isPlaying = context.source.status.isPlaying
        // 暂停时略微缩小；Reduce Motion（motion 为 none）时不缩放、不做动画。
        return ArtworkView(source: context.source.track?.artwork, size: side)
            .scaleEffect(theme.motion.isEnabled && !isPlaying ? 0.94 : 1)
            .animation(theme.motion.animation, value: isPlaying)
    }

    /// 封面区：封面，或队列打开时的队列面板（填满所给区域）。切换动效由 `NowPlayingView` 的 `withAnimation` 驱动。
    @ViewBuilder
    private func cover(_ regions: NowPlayingRegionPlan, side: CGFloat) -> some View {
        if regions.cover == .queue {
            NowPlayingQueuePanel(source: context.source, actions: context.actions)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .transition(.opacity)
        } else {
            artwork(side: side)
                .transition(.opacity)
        }
    }

    // MARK: compact

    private var compact: some View {
        let size = context.size
        let side = artworkSide(width: size.width - margin * 2, height: size.height * (isAccessibilitySize ? 0.28 : 0.4))
        let regions = self.regions
        return Group {
            if regions.scrollsIntoQueue {
                // Duo 外屏（F7）：播放器撑满第一屏，往下滑接队列，整页一起滚动；左右边距由 List 行给。
                NowPlayingQueuePage(context: context, rowInset: margin, opensAtQueue: regions.opensAtQueue) {
                    compactPlayer(regions, side: side)
                }
            } else {
                fitOrScroll(compactPlayer(regions, side: side).padding(.horizontal, margin))
            }
        }
        .themedBackground(decoration: .topTrailing)
    }

    /// compact 的一列：顶栏 → 封面（或队列）→ 信息 → 进度 → 播放控制 → 音量 + AirPlay（→ 队列按钮）。
    private func compactPlayer(_ regions: NowPlayingRegionPlan, side: CGFloat) -> some View {
        VStack(spacing: spacing) {
            NowPlayingTopBar(onClose: context.onClose)
            // 队列与封面占同样高度，切换时下面的控件不跳动。
            cover(regions, side: side)
                .frame(maxWidth: .infinity)
                .frame(height: side)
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
        let size = context.size
        // 两栏：平分，控件栏至少 320 pt（强制 wide 的窄宽度下由封面栏让出宽度，控件不被挤到贴边）。
        let columns = NowPlayingForm.wideColumns(width: size.width, margin: margin)
        let side = artworkSide(width: columns.artwork, height: size.height - 44 - margin * 2)
        let regions = self.regions
        return VStack(spacing: 0) {
            NowPlayingTopBar(onClose: context.onClose)
                .padding(.horizontal, margin)
            HStack(spacing: margin) {
                // 队列打开时左栏整栏换成队列（从顶栏下到底边），右栏控件照常可用。
                cover(regions, side: side)
                    .frame(width: columns.artwork)
                    .frame(maxHeight: .infinity)
                controlsColumn(includesInfo: true, regions: regions)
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

    /// 主区：顶栏、封面（或队列）与信息。
    func halfFoldPrimary(size: CGSize) -> some View {
        let reserved: CGFloat = 44 + (isAccessibilitySize ? 220 : 96) + spacing * 3
        let side = artworkSide(width: size.width - margin * 2, height: size.height - reserved)
        return fitOrScroll(
            VStack(spacing: spacing) {
                NowPlayingTopBar(onClose: context.onClose)
                Spacer(minLength: 0)
                cover(regions, side: side)
                    .frame(maxWidth: .infinity)
                    .frame(height: side)
                NowPlayingTrackInfo(source: context.source, actions: context.actions)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, margin)
        )
    }

    /// 次区：进度、播放控制、音量 + AirPlay；够高时接内嵌队列，否则下面是队列按钮。
    func halfFoldSecondary(size: CGSize) -> some View {
        controlsColumn(includesInfo: false, regions: regions)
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

    /// 信息（可选）+ 进度 + 播放控制 + 音量 / AirPlay（+ 队列按钮）；`showsInlineQueue`（halfFold 次区够高）时下面接内嵌队列，
    /// 否则居中、放不下就滚动。
    @ViewBuilder
    private func controlsColumn(includesInfo: Bool, regions: NowPlayingRegionPlan) -> some View {
        let controls = VStack(spacing: spacing) {
            if includesInfo {
                NowPlayingTrackInfo(source: context.source, actions: context.actions, alignment: .leading)
            }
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
