import MusicMateCore
import SwiftUI

/// 正在播放页布局模板（主题 `layoutId` 选择，只作用于本页）。每个模板自己实现 compact / wide / halfFold 三种形态，
/// 控件复用 `NowPlayingControls.swift` 与 `QueueView`，背景用 `.themedBackground(decoration:)`（装饰图位置由模板决定）。
/// 各区域显示什么（封面 / 队列、队列按钮、halfFold 内嵌队列）由 `context.regionPlan(layout:isAccessibilitySize:)` 决定，模板只负责摆放。
/// 现有 `ClassicNowPlayingTemplate`、`VinylNowPlayingTemplate`；新增模板实现本协议并在 `NowPlayingView.template(_:)` 加分支
/// （docs/themes/developer-guide.md 第 9 节）。
protocol NowPlayingTemplate: View {
    associatedtype HalfFoldPrimary: View
    associatedtype HalfFoldSecondary: View

    init(context: NowPlayingLayoutContext)

    /// halfFold 主区（折痕上 / 左）：封面一侧（顶栏、封面 / 唱片等）。`size` 为该区可用尺寸（已避开折痕）。
    /// 由 `NowPlayingHalfFoldArrangement` 摆放：iOS 27.1+ 真实折痕时放进 `ArrangementView` 主区，否则放在 `HalfFoldLayout.artworkRegion`。
    @ViewBuilder func halfFoldPrimary(size: CGSize) -> HalfFoldPrimary
    /// halfFold 次区（折痕下 / 右）：控制与队列。
    @ViewBuilder func halfFoldSecondary(size: CGSize) -> HalfFoldSecondary
}

/// 交给模板的排版上下文。
struct NowPlayingLayoutContext {
    /// 形态；halfFold 的折痕已换成本页坐标。
    let form: NowPlayingForm
    /// 本页可用区域（安全区内）。
    let size: CGSize
    let source: NowPlayingSource
    let actions: NowPlayingActions
    /// 关闭完整播放器；示例内容模式为 nil（关闭按钮只做外观）。
    let onClose: (() -> Void)?
    /// 队列开关（`NowPlayingView` 持有，两个模板共用）：打开时封面区换成队列，见 `NowPlayingRegionPlan`。
    var isQueueShown = false
    /// 切换队列开关（主题动效；Reduce Motion 时无动画）。
    var toggleQueue: () -> Void = {}
    /// 整页滚动（F7，Duo 外屏）：播放器下面接队列、一起竖向滚动，没有队列按钮
    /// （`NowPlayingRegionPlan.scrollsIntoQueue(isLive:form:verticalEdge:horizontalSizeClass:)`）。
    var scrollsIntoQueue = false

    /// halfFold 时的分区（封面区 / 控件区，都避开折痕并留出间隙）。
    var halfFoldLayout: HalfFoldLayout? {
        form.halfFoldInfo.map { HalfFoldLayout(container: size, fold: $0) }
    }

    /// 本页各区域显示什么（模板传自己的 layoutId）。
    func regionPlan(layout: ThemeLayoutID, isAccessibilitySize: Bool) -> NowPlayingRegionPlan {
        NowPlayingRegionPlan(
            layout: layout,
            form: form,
            container: size,
            isAccessibilitySize: isAccessibilitySize,
            isQueueShown: isQueueShown,
            scrollsIntoQueue: scrollsIntoQueue
        )
    }
}

/// 正在播放页（PRD 4 节）：点迷你播放条后以覆盖层打开（`router.isNowPlayingPresented`，compact 下即全屏）。
/// - 模板按 `theme.layoutId`（或 `preferredLayout`）选择；形态按水平尺寸类别与可用宽度 / 注入的折痕决定（或 `preferredForm`），
///   见 `NowPlayingForm.resolve(horizontalSizeClass:availableWidth:halfFold:)`；
/// - 顶栏的收起按钮在右上（`NowPlayingTopBar`）；`.live` 且竖向栏（iOS 27.1+，iPhone Duo）时挪进状态栏所在的竖条、
///   时钟下方（UI7，`nowPlayingSideBarCloseButton(onClose:)`）。队列按钮切换队列显示（状态在本层，`NowPlayingRegionPlan`），
///   换模板 / 形态时保留；Duo 外屏这类窄屏 + 竖向栏的 compact 形态不用队列按钮，整页滚动：播放器下面直接接队列（F7，
///   `NowPlayingQueuePage`），开关为打开时一打开就滚到队列；
/// - `.live` 时外层 `.screenEdgeAvoidance()`：安全区之外再避开屏幕圆角与 occlusion 遮挡区，模板拿到的尺寸已扣掉它们
///   （Duo 内屏横持时状态栏在 trailing 安全区的竖条里，模板内容在其左侧、不会压到）。
/// - `.live`：数据全部来自 PlayerCoordinator，自带 `.appFeedbackHost()`（打开期间由它显示播放错误与订阅页）。
/// - `.sample(.sample)`：示例内容（主题预览用），控件不触发播放，不挂反馈宿主。
struct NowPlayingView: View {
    private let mode: NowPlayingMode
    private let preferredForm: NowPlayingForm?
    private let preferredLayout: ThemeLayoutID?

    @Environment(PlayerCoordinator.self) private var player
    @Environment(AppRouter.self) private var router
    @Environment(\.theme) private var theme
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.nowPlayingHalfFold) private var injectedHalfFold
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isQueueShown: Bool

    /// - Parameters:
    ///   - preferredForm: 指定形态（预览用）；halfFold 的折痕为本页坐标。nil 时自动决定。
    ///   - preferredLayout: 指定模板（预览用）；nil 时跟随当前主题。
    init(mode: NowPlayingMode = .live, preferredForm: NowPlayingForm? = nil, preferredLayout: ThemeLayoutID? = nil) {
        self.mode = mode
        self.preferredForm = preferredForm
        self.preferredLayout = preferredLayout
        _isQueueShown = State(initialValue: Self.initiallyShowsQueue(mode: mode))
    }

    var body: some View {
        ToolbarVerticalEdgeReader { verticalEdge in
            GeometryReader { proxy in
                let animation = reduceMotion ? nil : theme.motion.animation
                let pageForm = form(in: proxy)
                let context = NowPlayingLayoutContext(
                    form: pageForm,
                    size: proxy.size,
                    source: NowPlayingSource(mode: mode, player: player),
                    actions: NowPlayingActions(mode: mode, sink: player),
                    onClose: onClose,
                    isQueueShown: isQueueShown,
                    toggleQueue: { withAnimation(animation) { isQueueShown.toggle() } },
                    scrollsIntoQueue: NowPlayingRegionPlan.scrollsIntoQueue(
                        isLive: mode.isLive, form: pageForm, verticalEdge: verticalEdge, horizontalSizeClass: horizontalSizeClass
                    )
                )
                template(context)
                    .modifier(NowPlayingArtworkColors(source: context.source))
                    .frame(width: proxy.size.width, height: proxy.size.height)
                    .overlay(alignment: .topLeading) { creaseOverlay(context.form) }
                    .accessibilityAction(.magicTap) {
                        Task { await context.actions.togglePlayPause() }
                    }
                    .accessibilityAction(.escape) {
                        onClose?()
                    }
            }
        }
        // 安全区之外再避让屏幕圆角与 occlusion（Duo 内屏横持时顶部安全区为 0、前摄挖孔在上沿）；预览缩略页不需要。
        .screenEdgeAvoidance(isEnabled: mode.isLive)
        // 竖向栏时收起按钮放进状态栏所在的竖条（UI7）；挂在避让外面，读的是系统安全区。示例页（onClose == nil）不挂。
        .nowPlayingSideBarCloseButton(onClose: onClose)
        // 竖向栏时“收藏 / 添加到歌单”组合也在竖条里，与主界面同一位置（收起按钮下方）。
        .nowPlayingSideBarSaveGroup(isEnabled: mode.isLive)
        .appFeedbackHost(isActive: mode.isLive)
    }

    /// 收起：实时模式关掉覆盖层；示例内容为 nil（按钮只做外观）。
    private var onClose: (() -> Void)? {
        mode.isLive ? { router.dismissNowPlaying() } : nil
    }

    @ViewBuilder
    private func template(_ context: NowPlayingLayoutContext) -> some View {
        switch layoutID {
        case .classic:
            ClassicNowPlayingTemplate(context: context)
        case .vinyl:
            VinylNowPlayingTemplate(context: context)
        }
    }

    private var layoutID: ThemeLayoutID {
        #if DEBUG_PANEL
        if mode.isLive, let layout = Self.demo?.layout {
            return layout
        }
        #endif
        return preferredLayout ?? theme.layoutId
    }

    private func form(in proxy: GeometryProxy) -> NowPlayingForm {
        #if DEBUG_PANEL
        if mode.isLive, let demoForm = Self.demo?.form {
            switch demoForm {
            case .compact: return .compact
            case .wide: return .wide
            case .halfFold: return .halfFold(.simulated(in: CGRect(origin: .zero, size: proxy.size)))
            }
        }
        #endif
        if let preferredForm {
            return preferredForm
        }
        let fold = injectedHalfFold?.localized(to: proxy.frame(in: .global))
        return NowPlayingForm.resolve(horizontalSizeClass: horizontalSizeClass, availableWidth: proxy.size.width, halfFold: fold)
    }

    /// 队列开关的初始值：关闭；DEBUG_PANEL 截图钩子 `nowPlaying:…:queue` / `guessYouLikeStream:queue` / `weatherScene:<情境>:queue`
    /// 时为打开（只作用于实时模式）：原布局一打开就显示队列，整页滚动（F7）时一打开就滚到队列那一段。
    private static func initiallyShowsQueue(mode: NowPlayingMode) -> Bool {
        #if DEBUG_PANEL
        return mode.isLive && AppDemoScreen.fromLaunchArguments()?.opensNowPlayingQueue == true
        #else
        return false
        #endif
    }

    /// DEBUG_PANEL：画出折痕区域（模拟或注入的），没有折叠设备也能检查避让。
    @ViewBuilder
    private func creaseOverlay(_ form: NowPlayingForm) -> some View {
        #if DEBUG_PANEL
        if let crease = form.halfFoldInfo?.creaseFrame {
            Rectangle()
                .fill(Color.red.opacity(0.22))
                .frame(width: crease.width, height: crease.height)
                .offset(x: crease.minX, y: crease.minY)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        #endif
    }

    #if DEBUG_PANEL
    /// 截图钩子 `-MMDemoScreen nowPlaying:<classic|vinyl>:<compact|wide|halfFold>[:queue]`（只作用于实时模式）。
    private static let demo: (layout: ThemeLayoutID, form: NowPlayingDemoForm?, showsQueue: Bool)? = {
        guard case let .nowPlaying(layout, form, showsQueue)? = AppDemoScreen.fromLaunchArguments() else { return nil }
        return (layout, form, showsQueue)
    }()
    #endif
}

/// 读 iOS 27.1+ 的 `toolbarVerticalEdge`（竖向栏所在的边）交给 `content`；更早的系统没有竖向栏，给 nil。
/// 正在播放页用它判断是否整页滚动（`NowPlayingRegionPlan.scrollsIntoQueue`）。
private struct ToolbarVerticalEdgeReader<Content: View>: View {
    @ViewBuilder let content: (HorizontalEdge?) -> Content

    var body: some View {
        if #available(iOS 27.1, *) {
            EdgeAware(content: content)
        } else {
            content(nil)
        }
    }

    @available(iOS 27.1, *)
    private struct EdgeAware: View {
        let content: (HorizontalEdge?) -> Content
        @Environment(\.toolbarVerticalEdge) private var verticalEdge

        var body: some View {
            content(verticalEdge)
        }
    }
}

/// 动态封面配色：主题开了 `dynamicArtworkColors` 时，按当前封面主色派生本页主题再注入（Core `DynamicArtworkPalette`：
/// 对比度达标、语义色不变）。当前曲目只在这里读取，换歌时只有这一层重新计算。
private struct NowPlayingArtworkColors: ViewModifier {
    let source: NowPlayingSource

    @Environment(\.theme) private var theme

    func body(content: Content) -> some View {
        let pageTheme = theme.applyingArtworkColors(from: source.track?.artwork)
        content
            .environment(\.theme, pageTheme)
            .tint(pageTheme.colors.accent)
    }
}
