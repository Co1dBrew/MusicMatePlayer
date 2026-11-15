import SwiftUI

/// 宽布局的常驻“正在播放 / 队列”栏（`MainTabView` 放在选中标签的内容右侧，按内容区可用宽度显示，见 `AdaptiveLayoutPolicy`；
/// 显示时不显示迷你播放条）。
/// - 数据只读 PlayerCoordinator（与正在播放页同一套 `NowPlayingSource` / `NowPlayingActions` 与控件），不挂反馈宿主（主界面已有）；
/// - “展开”打开完整播放器覆盖层；
/// - 折痕：外层 `.halfFoldDetection()` 注入，本栏按 `DockedPlayerLayout` 分区避让（横向折痕时上块封面与信息、下块控制与内嵌队列卡片）；
/// - 单列（没有横向折痕穿过本栏）时整栏是一个 List（`QueueView(source:actions:rowInset:leadingRow:)`）：第一行是播放器头部
///   （封面、曲目信息与“展开”、进度、一行播放控制、音量与 AirPlay 一行），不可编辑、无分隔线、透明背景；后面直接接队列
///   （“播放队列 / 编辑”、“正在播放 / 接下来”），没有卡片背景和边框。整栏一起上下滚动：往上推时头部滚出视野、整栏变成队列；
///   左滑删除、拖动排序、点歌跳转照常，编辑模式只影响队列行。头部尺寸见 `DockedPanelSizing`（大封面，上方留白不贴顶）。
///   头部的进度条 / 音量条按下到松手期间整栏 `scrollDisabled`（`SliderTrackingState`，SEEK3），横拖不被纵向滚动抢走。
struct DockedNowPlayingPanel: View {
    @Environment(PlayerCoordinator.self) private var player
    @Environment(AppRouter.self) private var router
    @Environment(\.theme) private var theme
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.nowPlayingHalfFold) private var injectedHalfFold
    /// 单列 List 里的进度条 / 音量条正在跟踪触摸时 List 暂停滚动（SEEK3）。
    @State private var sliderTracking = SliderTrackingState()

    init() {}

    private static let verticalPadding: CGFloat = 12
    private var spacing: CGFloat { min(CGFloat(theme.shape.spacing), 14) }
    /// 左右边距：主题 spacing，至少 16。单列 List 里头部与队列行共用（`rowInset`），左右对齐。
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
                    let sizing = DockedPanelSizing(height: layout.primary.height, width: layout.primary.width - 2 * margin)
                    // List 铺满整块（左右与上下的留白由各行自己给），滚动时内容可以一直推到栏的上下边缘。
                    region(layout.primary, padded: false) { singleColumn(source, actions, sizing: sizing) }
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

    private func region<Content: View>(_ rect: CGRect, padded: Bool = true, @ViewBuilder content: () -> Content) -> some View {
        content()
            .padding(.horizontal, padded ? margin : 0)
            .padding(.vertical, padded ? Self.verticalPadding : 0)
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

    /// 在单列 List 的行里也只响应自己的点按区（默认样式的按钮会把整行变成点按区）。
    private var expandButton: some View {
        Button {
            router.presentNowPlaying()
        } label: {
            Image(systemName: "arrow.up.left.and.arrow.down.right")
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel("打开完整播放器")
    }

    /// 单列：整栏一个 List，播放器头部是第一行，后面是紧凑样式的队列，一起滚动。
    private func singleColumn(_ source: NowPlayingSource, _ actions: NowPlayingActions, sizing: DockedPanelSizing) -> some View {
        QueueView(source: source, actions: actions, rowInset: margin) {
            playerHeader(source, actions, sizing: sizing)
        }
        // 横拖进度条 / 音量条时不被纵向滚动抢走：滑块按下到松手（或被取消）期间整栏不滚动（SEEK3）。
        .scrollDisabled(sliderTracking.isActive)
        .environment(\.sliderTracking, sliderTracking)
    }

    /// 单列 List 的第一行：封面（上方留 `DockedPanelSizing.topSpacing`）、曲目信息与“展开”、进度、
    /// 一行播放控制（随机 · 上一首 · 播放 / 暂停 · 下一首 · 循环，大字号放不下时分两行）、音量与 AirPlay 一行。
    private func playerHeader(_ source: NowPlayingSource, _ actions: NowPlayingActions, sizing: DockedPanelSizing) -> some View {
        VStack(spacing: spacing) {
            ArtworkView(source: source.track?.artwork, size: sizing.artworkSide)
                .frame(maxWidth: .infinity)
            HStack(alignment: .top, spacing: 8) {
                NowPlayingTrackInfo(source: source, actions: actions, alignment: .leading)
                expandButton
            }
            NowPlayingProgressBar(source: source, actions: actions)
            NowPlayingTransportControls(source: source, actions: actions, isCompact: true)
            NowPlayingOutputControls(isLive: true)
        }
        .padding(.top, DockedPanelSizing.topSpacing)
        .padding(.bottom, 8)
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
            NowPlayingOutputControls(isLive: true, isStacked: true)
            embeddedQueue(source, actions)
        }
    }

    /// 折痕分区时的内嵌队列：紧凑样式（标题行、分区标题更矮，行高不变）的卡片，卡片内单独滚动。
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
