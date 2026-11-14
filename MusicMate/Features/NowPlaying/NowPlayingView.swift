import MusicMateCore
import SwiftUI

/// 正在播放页布局模板（主题 `layoutId` 选择，只作用于本页）。每个模板自己实现 compact / wide / halfFold 三种形态，
/// 控件复用 `NowPlayingControls.swift` 与 `QueueView`，背景用 `.themedBackground(decoration:)`（装饰图位置由模板决定）。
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

    /// halfFold 时的分区（封面区 / 控件区，都避开折痕并留出间隙）。
    var halfFoldLayout: HalfFoldLayout? {
        form.halfFoldInfo.map { HalfFoldLayout(container: size, fold: $0) }
    }
}

/// 正在播放页（PRD 4 节）：点迷你播放条后以覆盖层打开（`router.isNowPlayingPresented`，compact 下即全屏）。
/// - 模板按 `theme.layoutId`（或 `preferredLayout`）选择；形态按水平尺寸类别与可用宽度 / 注入的折痕决定（或 `preferredForm`），
///   见 `NowPlayingForm.resolve(horizontalSizeClass:availableWidth:halfFold:)`；
/// - `.live` 时外层 `.screenEdgeAvoidance()`：安全区之外再避开屏幕圆角与 occlusion 遮挡区，模板拿到的尺寸已扣掉它们。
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

    /// - Parameters:
    ///   - preferredForm: 指定形态（预览用）；halfFold 的折痕为本页坐标。nil 时自动决定。
    ///   - preferredLayout: 指定模板（预览用）；nil 时跟随当前主题。
    init(mode: NowPlayingMode = .live, preferredForm: NowPlayingForm? = nil, preferredLayout: ThemeLayoutID? = nil) {
        self.mode = mode
        self.preferredForm = preferredForm
        self.preferredLayout = preferredLayout
    }

    var body: some View {
        GeometryReader { proxy in
            let onClose: (() -> Void)? = mode.isLive ? { router.dismissNowPlaying() } : nil
            let context = NowPlayingLayoutContext(
                form: form(in: proxy),
                size: proxy.size,
                source: NowPlayingSource(mode: mode, player: player),
                actions: NowPlayingActions(mode: mode, sink: player),
                onClose: onClose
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
        // 安全区之外再避让屏幕圆角与 occlusion（Duo 内屏横持时顶部安全区为 0、前摄挖孔在上沿）；预览缩略页不需要。
        .screenEdgeAvoidance(isEnabled: mode.isLive)
        .appFeedbackHost(isActive: mode.isLive)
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
    /// 截图钩子 `-MMDemoScreen nowPlaying:<classic|vinyl>:<compact|wide|halfFold>`（只作用于实时模式）。
    private static let demo: (layout: ThemeLayoutID, form: NowPlayingDemoForm?)? = {
        guard case let .nowPlaying(layout, form)? = AppDemoScreen.fromLaunchArguments() else { return nil }
        return (layout, form)
    }()
    #endif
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
