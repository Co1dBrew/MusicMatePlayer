import SwiftUI

/// 整页滚动的全屏播放页（F7；Duo 外屏这类窄屏 + 竖向栏的 compact 形态，`NowPlayingRegionPlan.scrollsIntoQueue`；classic / vinyl 共用）。
/// 一整页竖向滚动：第一屏是模板的播放器（顶栏、封面 / 唱片、信息、进度、播放控制、音量，撑满一屏，没有队列按钮），
/// 往下滑接着就是队列（“播放队列 / 编辑”、“正在播放 / 接下来”），往上滑回到播放器。
/// 写法同常驻栏单列（UI3，`DockedNowPlayingPanel`）：整页是 `QueueView(source:actions:rowInset:leadingRow:)` 的一个 List，
/// 播放器是第一行；拖动排序、左滑删除、点歌跳转、电台 / 流的说明与限制都来自 `QueueView`，编辑模式只影响队列行。
/// 进度条 / 音量条按下到松手期间整页不滚动（`SliderTrackingState`，SEEK3）。`opensAtQueue`（截图钩子 `…:queue`）时一打开就滚到队列那一段。
struct NowPlayingQueuePage<Player: View>: View {
    private let source: NowPlayingSource
    private let actions: NowPlayingActions
    /// 第一屏的高度：本页可用高度（安全区与屏幕边缘避让之内）。
    private let screenHeight: CGFloat
    /// 播放器与队列各行共用的左右边距（模板的 margin），左右对齐。
    private let rowInset: CGFloat
    private let opensAtQueue: Bool
    private let player: Player

    @State private var sliderTracking = SliderTrackingState()

    init(context: NowPlayingLayoutContext, rowInset: CGFloat, opensAtQueue: Bool, @ViewBuilder player: () -> Player) {
        self.source = context.source
        self.actions = context.actions
        self.screenHeight = context.size.height
        self.rowInset = rowInset
        self.opensAtQueue = opensAtQueue
        self.player = player()
    }

    var body: some View {
        ScrollViewReader { reader in
            QueueView(source: source, actions: actions, rowInset: rowInset) {
                firstScreen
            }
            // 横拖进度条 / 音量条时不被纵向滚动抢走（SEEK3，同常驻栏）。
            .scrollDisabled(sliderTracking.isActive)
            .environment(\.sliderTracking, sliderTracking)
            .task {
                guard opensAtQueue else { return }
                // 等 List 第一次布局完（行高定下来）再滚，太早滚不到位。
                try? await Task.sleep(for: .milliseconds(400))
                guard !Task.isCancelled else { return }
                reader.scrollTo(QueueView.headerRowID, anchor: .top)
            }
        }
    }

    /// 第一屏：放得下时撑满一屏（播放器里的 `Spacer` 才能把音量行推到底），放不下（如最大无障碍字号）时按内容的自然高度，
    /// 整页本来就能滚动（同模板的 `fitOrScroll`）。List 的行高不受限，这里的最小 / 理想高度给的就是一屏。
    private var firstScreen: some View {
        ViewThatFits(in: .vertical) {
            player
            player.fixedSize(horizontal: false, vertical: true)
        }
        .frame(minHeight: screenHeight, idealHeight: screenHeight, alignment: .top)
    }
}
