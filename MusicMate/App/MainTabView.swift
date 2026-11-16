import SwiftUI

/// 主界面：五个标签（名称固定，见 `AppTab`），`.sidebarAdaptable`（宽度够时系统改为侧边栏），每个标签根是 `NavigationStack`；
/// 迷你播放条在 `.tabViewBottomAccessory`，完整播放器以 fullScreenCover 打开，全局反馈（播放错误、订阅页、提示条）挂在这里。
/// 宽布局（U5）：按标签内容区的**可用宽度**（`AdaptiveLayoutPolicy`，不按机型、不把 regular size class 当成 Duo 内屏）
/// 在内容右侧显示常驻“正在播放 / 队列”栏，此时不显示迷你播放条；宽度不够时回到迷你播放条 + 覆盖层。
/// 常驻栏放在**每个标签的内容里**（`TabContentContainer`），TabView 本身铺满到窗口右缘（UI2）：iOS 27.1 起标签栏是否摆成
/// 竖向栏由系统决定（`toolbarVerticalEdge` 只读，没有 API 能指定），Duo 内屏横持时系统会把它放进右侧状态栏下方的竖条，
/// 但前提是标签栏的容器贴着显示边缘——常驻栏若在 TabView 外面占住右缘，标签栏就只能留在左半边底部。
/// 开合、旋转、换主题都只是视图变化：PlayerCoordinator 在 AppEnvironment 里，不重建、不打断播放；TabView 位置不变，各标签状态保留。
/// 各标签页自身不带 NavigationStack，只设 `.navigationTitle`。
struct MainTabView: View {
    @Environment(AppRouter.self) private var router
    /// 标签内容区（安全区内，已扣掉竖向标签栏 / 侧栏）的可用宽度，由选中标签的容器量出；0 为尚未量到（先按窄布局）。
    @State private var contentWidth: CGFloat = 0
    /// 是否显示常驻栏：量到新宽度时按 `AdaptiveLayoutPolicy.showsDockedPlayer(availableWidth:isShown:)` 带滞回判定（SEEK3），
    /// 迷你播放条与各标签的容器共用这一个值。
    @State private var showsDockedPlayer = false

    var body: some View {
        @Bindable var router = router
        tabs
            // 有竖向标签栏（Duo 内屏横持等）时，听歌识曲按钮放在屏幕一侧的竖条里、标签栏上方。
            .musicRecognitionButton(scope: .window)
            .miniPlayerAccessory(isSuppressed: showsDockedPlayer)
            .fullScreenCover(isPresented: $router.isNowPlayingPresented) {
                // 正在播放页（覆盖层，compact 下即全屏）；它自带 `.appFeedbackHost()`。iOS 27.1+ 检测到折痕时进入 halfFold。
                NowPlayingView()
                    .halfFoldDetection()
                    .layoutDebugOverlay()
            }
            // 完整播放器打开时由播放器里的宿主负责提示（SwiftUI 不能在已弹出的界面下面再弹 Alert / 订阅页）。
            .appFeedbackHost(isActive: !router.isNowPlayingPresented)
            .hingeFeedback()
            #if DEBUG_PANEL
            .task { DebugLayoutSettings.shared.applyLaunchOrientation() }
            #endif
    }

    private var tabs: some View {
        @Bindable var router = router
        return TabView(selection: $router.selectedTab) {
            Tab(AppTab.home.title, systemImage: AppTab.home.systemImage, value: AppTab.home) {
                // TODO(U6): 首页内容在 Features/Home/HomeView.swift。
                tabContent(.home) { NavigationStack { HomeView().extendsToDockedPlayer() } }
            }
            Tab(AppTab.search.title, systemImage: AppTab.search.systemImage, value: AppTab.search) {
                // TODO(U2): 搜索在 Features/Search/SearchView.swift。若改用 `role: .search`，
                // iOS 26 会把搜索标签单独放到标签栏末端（顺序变化），先确认用户文档。
                tabContent(.search) { NavigationStack { SearchView().extendsToDockedPlayer() } }
            }
            Tab(AppTab.library.title, systemImage: AppTab.library.systemImage, value: AppTab.library) {
                // TODO(U3): 资料库在 Features/Library/LibraryView.swift。
                tabContent(.library) { NavigationStack { LibraryView().extendsToDockedPlayer() } }
            }
            Tab(AppTab.themes.title, systemImage: AppTab.themes.systemImage, value: AppTab.themes) {
                tabContent(.themes) { NavigationStack { ThemeCenterView().extendsToDockedPlayer() } }
            }
            Tab(AppTab.settings.title, systemImage: AppTab.settings.systemImage, value: AppTab.settings) {
                // TODO(D1): 设置在 Features/Settings/SettingsView.swift。
                tabContent(.settings) { NavigationStack { SettingsView().extendsToDockedPlayer() } }
            }
        }
        .tabViewStyle(.sidebarAdaptable)
        .modifier(TabBarMinimizeBehaviorModifier())
    }

    private func tabContent(_ tab: AppTab, @ViewBuilder content: () -> some View) -> some View {
        TabContentContainer(
            isSelected: router.selectedTab == tab,
            contentWidth: $contentWidth,
            showsDockedPlayer: $showsDockedPlayer,
            content: content
        )
    }
}

/// 标签栏向下滚动时是否收起（UI7）：平时 `.onScrollDown`；竖向栏（iOS 27.1+ `toolbarVerticalEdge` 非 nil）时 `.never`。
/// 原因：TabView 铺满全宽（UI2），收起后的小条由系统放在整个 TabView 底部正中——Duo 内屏横持时落在两块屏幕正中间、
/// 不在右侧竖条里（真机反馈）；不收起则标签栏始终竖排在竖条里。读的是 TabView 所在层（本视图）的环境：
/// 竖向栏由系统按窗口场景给出，TabView 外层、标签内容与全屏播放页读到同一值（模拟器 Duo 内屏横持实测 `trailing`）。
/// 只换参数、不换视图结构，切换时 TabView 不重建。
private struct TabBarMinimizeBehaviorModifier: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 27.1, *) {
            content.modifier(VerticalBarAware())
        } else {
            content.tabBarMinimizeBehavior(.onScrollDown)
        }
    }

    @available(iOS 27.1, *)
    private struct VerticalBarAware: ViewModifier {
        @Environment(\.toolbarVerticalEdge) private var verticalEdge

        func body(content: Content) -> some View {
            content.tabBarMinimizeBehavior(verticalEdge == nil ? .onScrollDown : .never)
        }
    }
}

/// 标签根内容外的一层：宽布局（`AdaptiveLayoutPolicy`）时在内容右侧放常驻“正在播放 / 队列”栏，折痕穿过本栏时按
/// `DockedPlayerLayout` 分区。
/// - 常驻栏只在**选中的标签**里渲染，其余标签在同一位置放等宽的空白，免得五份常驻栏同时观察播放器，切换标签时内容宽度也不跳。
///   代价：切换标签时常驻栏重建——播放与队列在 PlayerCoordinator 里不受影响，栏内的视图状态（队列滚动位置等）回到初始。
/// - 只有选中的标签回报宽度：各标签内容区同宽，未选中的标签可能尚未加载或不在窗口里；显隐带滞回（860 显示、840 收起，SEEK3）。
/// - 常驻栏显示时让内容列里的页面铺到常驻栏旁（GAP1）：内容列不贴右缘（SwiftUI 给它的 trailing 安全区本来就是 0），
///   但 NavigationStack 仍把竖向栏的 trailing 安全区（Duo 内屏横持 84 pt）加给里面的每个页面——页面内容与滚动指示条停在
///   常驻栏左侧约 84 pt 处（真机截图；模拟器同样，页面根视图量到 trailing 84）。这份 inset 是导航栈在里面加的，在这里对
///   `content`（导航栈外层）`ignoresSafeArea` 无效（模拟器实测），所以本容器只经环境值 `isDockedPlayerShown` 告诉里面的页面，
///   由页面根视图 `.extendsToDockedPlayer()` 自己忽略。只换参数、不换视图结构，常驻栏显隐时导航栈不重建。
private struct TabContentContainer<Content: View>: View {
    let isSelected: Bool
    @Binding var contentWidth: CGFloat
    @Binding var showsDockedPlayer: Bool
    @ViewBuilder let content: Content

    var body: some View {
        HStack(spacing: 0) {
            content
                .environment(\.isDockedPlayerShown, showsDockedPlayer)
                // 听歌识曲：贴在内容区右缘（可拖到左缘）半藏的侧边气泡（不放进底部标签栏）。
                .musicRecognitionButton(scope: .content, isShown: isSelected)
            if showsDockedPlayer {
                Group {
                    if isSelected {
                        DockedNowPlayingPanel()
                            .halfFoldDetection()
                    } else {
                        Color.clear
                    }
                }
                .frame(width: AdaptiveLayoutPolicy.dockedPlayerWidth(availableWidth: contentWidth))
                .transition(.move(edge: .trailing))
            }
        }
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { width in
            guard isSelected else { return }
            if contentWidth != width { contentWidth = width }
            let shows = AdaptiveLayoutPolicy.showsDockedPlayer(availableWidth: width, isShown: showsDockedPlayer)
            if showsDockedPlayer != shows { showsDockedPlayer = shows }
        }
        .layoutDebugOverlay()
    }
}

extension EnvironmentValues {
    /// 所在标签的内容列右侧是否显示着常驻栏（`TabContentContainer` 注入；标签外——全屏播放页、sheet 等——为 false）。
    @Entry var isDockedPlayerShown = false
}

extension View {
    /// 标签导航栈里的页面根视图用（GAP1）：常驻栏显示时忽略 trailing 一侧的容器安全区，页面铺到常驻栏旁（页面自己的边距
    /// 留作间距），滚动指示条紧挨常驻栏；只改页面、不动 TabView，标签栏仍竖排在右侧竖条里。常驻栏不显示（iPhone、iPad 窄宽度、
    /// Duo 外屏）或不在标签里时边集合为空、不起作用。必须挂在导航栈**里面**的页面上（原因见 `TabContentContainer`）。
    /// 已挂：五个标签的根页面（`MainTabView`）、`musicDetailDestinations()`（专辑 / 歌单 / 艺人）、为你推荐、猜你喜欢、资料库的
    /// 智能规则 / 重复歌曲、主题中心的 App 图标页，以及设置、收听日志（含记录列表）、调试面板里推入的各页。新增推入页同样要挂。
    func extendsToDockedPlayer() -> some View {
        modifier(DockedPlayerTrailingInset())
    }
}

/// `extendsToDockedPlayer()` 的实现：只换 `ignoresSafeArea` 的边集合，不换视图结构。
private struct DockedPlayerTrailingInset: ViewModifier {
    @Environment(\.isDockedPlayerShown) private var isDockedPlayerShown

    func body(content: Content) -> some View {
        content.ignoresSafeArea(.container, edges: isDockedPlayerShown ? .trailing : [])
    }
}
