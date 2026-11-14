import SwiftUI

/// 宽布局的常驻“正在播放 / 队列”栏（`MainTabView` 按可用宽度显示，见 `AdaptiveLayoutPolicy`；显示时不显示迷你播放条）。
/// - 数据只读 PlayerCoordinator（与正在播放页同一套 `NowPlayingSource` / `NowPlayingActions` 与控件），不挂反馈宿主（主界面已有）；
/// - 右上“展开”打开完整播放器覆盖层；
/// - 折痕：外层 `.halfFoldDetection()` 注入，本栏按 `DockedPlayerLayout` 分区避让；
/// - 单列时按 `DockedPanelSizing` 分配高度：高的时候大封面在曲目信息上方，矮的时候（如 Duo 内屏横持）小图与曲目信息、“展开”并排，
///   队列至少分到约 38%（曲目信息与控件区高度实测）；播放控制排成一行、内嵌队列用紧凑样式，Duo 内屏横持时队列约露出 3 行。
struct DockedNowPlayingPanel: View {
    @Environment(PlayerCoordinator.self) private var player
    @Environment(AppRouter.self) private var router
    @Environment(\.theme) private var theme
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.nowPlayingHalfFold) private var injectedHalfFold

    /// 单列高度分配用的实测高度；量到之前用估计值。
    @State private var infoHeight = DockedPanelSizing.estimatedInfoHeight
    @State private var controlsHeight = DockedPanelSizing.estimatedControlsHeight

    init() {}

    private static let verticalPadding: CGFloat = 12
    private var spacing: CGFloat { min(CGFloat(theme.shape.spacing), 14) }
    /// 左右边距：主题 spacing，至少 16（队列卡片内另有 `QueueView.horizontalInset`）。
    private var margin: CGFloat { max(16, CGFloat(theme.shape.spacing)) }

    var body: some View {
        let source = NowPlayingSource(mode: .live, player: player)
        let actions = NowPlayingActions(mode: .live, sink: player)
        GeometryReader { proxy in
            let fold = injectedHalfFold?.localized(to: proxy.frame(in: .global))
            let layout = DockedPlayerLayout(size: proxy.size, fold: fold)
            ZStack(alignment: .topLeading) {
                if source.track == nil {
                    region(layout.primary) { emptyState }
                } else if let secondary = layout.secondary {
                    region(layout.primary) {
                        nowPlayingSection(source, actions, artworkLimit: layout.primary.height * 0.55)
                    }
                    region(secondary) { controlsAndQueue(source, actions) }
                } else {
                    let sizing = DockedPanelSizing(
                        height: layout.primary.height - 2 * Self.verticalPadding,
                        width: layout.primary.width - 2 * margin,
                        infoHeight: infoHeight,
                        controlsHeight: controlsHeight,
                        spacing: spacing
                    )
                    region(layout.primary) { singleColumn(source, actions, sizing: sizing) }
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
            // 分区按物理位置（折痕不随书写方向翻转），各块内部恢复原书写方向。
            .environment(\.layoutDirection, .leftToRight)
        }
        // 安全区之外再避让容器圆角与 occlusion（Duo 内屏横持时前摄挖孔落在本栏顶部）。
        .screenEdgeAvoidance()
        .themedBackground()
        .overlay(alignment: .leading) {
            Rectangle()
                .fill(.separator)
                .frame(width: 0.5)
                .ignoresSafeArea()
                .accessibilityHidden(true)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("正在播放")
    }

    private func region<Content: View>(_ rect: CGRect, @ViewBuilder content: () -> Content) -> some View {
        content()
            .padding(.horizontal, margin)
            .padding(.vertical, Self.verticalPadding)
            .environment(\.layoutDirection, layoutDirection)
            .frame(width: rect.width, height: rect.height, alignment: .top)
            .offset(x: rect.minX, y: rect.minY)
    }

    private var header: some View {
        HStack {
            Text("正在播放")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            expandButton
        }
    }

    private var expandButton: some View {
        Button {
            router.presentNowPlaying()
        } label: {
            Image(systemName: "arrow.up.left.and.arrow.down.right")
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("打开完整播放器")
    }

    /// 单列：封面形态与边长按 `DockedPanelSizing`，控件区固定紧凑（随机、上一首、播放 / 暂停、下一首、循环一行，
    /// 音量与 AirPlay 一行），队列拿剩下的全部。
    /// 控件区内容不随封面形态变化，曲目信息并排时只会更高，所以实测值不会让形态来回切换。
    private func singleColumn(_ source: NowPlayingSource, _ actions: NowPlayingActions, sizing: DockedPanelSizing) -> some View {
        VStack(spacing: spacing) {
            switch sizing.placement {
            case .stacked:
                header
                ArtworkView(source: source.track?.artwork, size: sizing.artworkSide)
                    .frame(maxWidth: .infinity)
                measuredTrackInfo(source, actions)
            case .inline:
                HStack(spacing: 12) {
                    ArtworkView(source: source.track?.artwork, size: sizing.artworkSide)
                    measuredTrackInfo(source, actions)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    expandButton
                }
            }
            VStack(spacing: spacing) {
                NowPlayingProgressBar(source: source, actions: actions)
                NowPlayingTransportControls(source: source, actions: actions, isCompact: true)
                NowPlayingOutputControls(isLive: true, onShowQueue: nil, isCompact: true)
            }
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.height
            } action: { height in
                controlsHeight = height
            }
            embeddedQueue(source, actions)
        }
    }

    private func measuredTrackInfo(_ source: NowPlayingSource, _ actions: NowPlayingActions) -> some View {
        NowPlayingTrackInfo(source: source, actions: actions, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.height
            } action: { height in
                infoHeight = height
            }
    }

    /// 折痕分区时的上块（封面与信息）。
    private func nowPlayingSection(_ source: NowPlayingSource, _ actions: NowPlayingActions, artworkLimit: CGFloat) -> some View {
        VStack(spacing: spacing) {
            header
            ArtworkView(source: source.track?.artwork, size: max(0, artworkLimit))
                .frame(maxWidth: .infinity)
            NowPlayingTrackInfo(source: source, actions: actions, alignment: .leading)
        }
    }

    /// 折痕分区时的下块（控制与队列）。
    private func controlsAndQueue(_ source: NowPlayingSource, _ actions: NowPlayingActions) -> some View {
        VStack(spacing: spacing) {
            NowPlayingProgressBar(source: source, actions: actions)
            NowPlayingTransportControls(source: source, actions: actions)
            NowPlayingOutputControls(isLive: true, onShowQueue: nil)
            embeddedQueue(source, actions)
        }
    }

    /// 内嵌队列用紧凑样式（标题行、分区标题更矮，行高不变）。
    private func embeddedQueue(_ source: NowPlayingSource, _ actions: NowPlayingActions) -> some View {
        QueueView(source: source, actions: actions, isCompact: true)
            .padding(.top, 4)
            .themedCard(padded: false)
    }

    private var emptyState: some View {
        VStack(spacing: spacing) {
            header
            ContentUnavailableView(
                "未在播放",
                systemImage: "music.note",
                description: Text("从资料库或搜索选一首歌开始播放，正在播放与队列会显示在这里。")
            )
            .frame(maxHeight: .infinity)
        }
    }
}
