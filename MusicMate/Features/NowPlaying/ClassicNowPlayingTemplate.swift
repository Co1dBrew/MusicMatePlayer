import MusicMateCore
import SwiftUI

/// `classic` 模板：
/// - compact：封面在上 → 曲目信息 → 进度 → 播放控制 → 底部音量 / AirPlay / 队列按钮（队列以 sheet 打开）；
/// - wide：封面在左，信息、控件与队列在右；
/// - halfFold：封面与信息在折痕一侧（上 / 左），控件与队列在另一侧（下 / 右），两侧按 `HalfFoldLayout` 离折痕留出间隙。
/// 封面尺寸按 `theme.shape.artworkScale`，圆角与阴影由 `ArtworkView` 取主题；放不下（如最大无障碍字号）时滚动，队列改为 sheet。
struct ClassicNowPlayingTemplate: NowPlayingTemplate {
    let context: NowPlayingLayoutContext

    @Environment(\.theme) private var theme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.layoutDirection) private var layoutDirection
    @State private var isQueuePresented = false

    init(context: NowPlayingLayoutContext) {
        self.context = context
    }

    var body: some View {
        Group {
            switch context.form {
            case .compact:
                compact
            case .wide:
                wide
            case .halfFold:
                halfFold
            }
        }
        .sheet(isPresented: $isQueuePresented) {
            QueueView(source: context.source, actions: context.actions, onDone: { isQueuePresented = false })
                .padding(.top, 12)
                .presentationDetents([.medium, .large])
                .themedBackground()
        }
    }

    // MARK: 尺寸

    /// 纵向间距：取主题间距，最多 16，免得常用字号下也要滚动。
    private var spacing: CGFloat { min(CGFloat(theme.shape.spacing), 16) }
    private var margin: CGFloat { max(16, CGFloat(theme.shape.spacing) + 4) }
    private var isAccessibilitySize: Bool { dynamicTypeSize.isAccessibilitySize }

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

    // MARK: compact

    private var compact: some View {
        let size = context.size
        let side = artworkSide(width: size.width - margin * 2, height: size.height * (isAccessibilitySize ? 0.28 : 0.4))
        return fitOrScroll(
            VStack(spacing: spacing) {
                NowPlayingTopBar(onClose: context.onClose)
                artwork(side: side)
                NowPlayingTrackInfo(source: context.source, actions: context.actions)
                NowPlayingProgressBar(source: context.source, actions: context.actions)
                NowPlayingTransportControls(source: context.source, actions: context.actions)
                Spacer(minLength: 0)
                NowPlayingOutputControls(isLive: !context.source.isSample, onShowQueue: { isQueuePresented = true })
            }
            .padding(.horizontal, margin)
            .padding(.bottom, 4)
        )
        .themedBackground(decoration: .topTrailing)
    }

    // MARK: wide

    private var wide: some View {
        let size = context.size
        // 两栏：平分，控件栏至少 320 pt（强制 wide 的窄宽度下由封面栏让出宽度，控件与队列不被挤到贴边）。
        let columns = NowPlayingForm.wideColumns(width: size.width, margin: margin)
        let side = artworkSide(width: columns.artwork, height: size.height - 44 - margin * 2)
        return VStack(spacing: 0) {
            NowPlayingTopBar(onClose: context.onClose)
                .padding(.horizontal, margin)
            HStack(spacing: margin) {
                artwork(side: side)
                    .frame(width: columns.artwork)
                    .frame(maxHeight: .infinity)
                controlsColumn(includesInfo: true, inlineQueue: !isAccessibilitySize)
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

    /// 主区：顶栏、封面与信息。
    func halfFoldPrimary(size: CGSize) -> some View {
        let reserved: CGFloat = 44 + (isAccessibilitySize ? 220 : 96) + spacing * 3
        let side = artworkSide(width: size.width - margin * 2, height: size.height - reserved)
        return fitOrScroll(
            VStack(spacing: spacing) {
                NowPlayingTopBar(onClose: context.onClose)
                Spacer(minLength: 0)
                artwork(side: side)
                NowPlayingTrackInfo(source: context.source, actions: context.actions)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, margin)
        )
    }

    /// 次区：进度、播放控制、音量 / AirPlay，高度够时接内嵌队列。
    func halfFoldSecondary(size: CGSize) -> some View {
        controlsColumn(includesInfo: false, inlineQueue: !isAccessibilitySize && size.height >= 480)
            .padding(.horizontal, margin)
            .padding(.vertical, spacing / 2)
    }

    // MARK: 共用

    /// 信息（可选）+ 进度 + 播放控制 + 音量 / AirPlay；`inlineQueue` 时下面接内嵌队列，否则居中、放不下就滚动，队列改用按钮打开 sheet。
    @ViewBuilder
    private func controlsColumn(includesInfo: Bool, inlineQueue: Bool) -> some View {
        let showQueue: (() -> Void)? = inlineQueue ? nil : { isQueuePresented = true }
        let controls = VStack(spacing: spacing) {
            if includesInfo {
                NowPlayingTrackInfo(source: context.source, actions: context.actions, alignment: .leading)
            }
            NowPlayingProgressBar(source: context.source, actions: context.actions)
            NowPlayingTransportControls(source: context.source, actions: context.actions)
            NowPlayingOutputControls(isLive: !context.source.isSample, onShowQueue: showQueue)
        }
        if inlineQueue {
            VStack(spacing: spacing) {
                // 与卡片里的队列行同一左右内边距：控件与队列左右对齐，都不贴卡片边。
                controls
                    .padding(.horizontal, QueueView.horizontalInset(spacing: theme.shape.spacing))
                QueueView(source: context.source, actions: context.actions)
                    .padding(.top, 8)
                    .themedCard(padded: false)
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
