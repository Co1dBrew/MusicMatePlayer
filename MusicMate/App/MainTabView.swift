import SwiftUI

/// 主界面：五个标签（名称固定，见 `AppTab`），`.sidebarAdaptable`（宽度够时系统改为侧边栏），每个标签根是 `NavigationStack`；
/// 迷你播放条在 `.tabViewBottomAccessory`，完整播放器以 fullScreenCover 打开，全局反馈（播放错误、订阅页、提示条）挂在这里。
/// 宽布局（U5）：按主界面安全区内的**可用宽度**（`AdaptiveLayoutPolicy`，不按机型、不把 regular size class 当成 Duo 内屏）
/// 在内容区右侧显示常驻“正在播放 / 队列”栏，此时不显示迷你播放条；宽度不够时回到迷你播放条 + 覆盖层。
/// 开合、旋转、换主题都只是视图变化：PlayerCoordinator 在 AppEnvironment 里，不重建、不打断播放；TabView 位置不变，各标签状态保留。
/// 各标签页自身不带 NavigationStack，只设 `.navigationTitle`。
struct MainTabView: View {
    @Environment(AppRouter.self) private var router
    /// 主界面安全区内的可用宽度；0 为尚未量到（先按窄布局）。
    @State private var availableWidth: CGFloat = 0

    var body: some View {
        @Bindable var router = router
        let showsDockedPlayer = AdaptiveLayoutPolicy.showsDockedPlayer(availableWidth: availableWidth)
        HStack(spacing: 0) {
            tabs
                .miniPlayerAccessory(isSuppressed: showsDockedPlayer)
            if showsDockedPlayer {
                // 常驻栏：正在播放 + 控制 + 内嵌队列；折痕穿过本栏时按 `DockedPlayerLayout` 分区。
                DockedNowPlayingPanel()
                    .halfFoldDetection()
                    .frame(width: AdaptiveLayoutPolicy.dockedPlayerWidth(availableWidth: availableWidth))
                    .transition(.move(edge: .trailing))
            }
        }
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { width in
            availableWidth = width
        }
        .fullScreenCover(isPresented: $router.isNowPlayingPresented) {
            // 正在播放页（覆盖层，compact 下即全屏）；它自带 `.appFeedbackHost()`。iOS 27.1+ 检测到折痕时进入 halfFold。
            NowPlayingView()
                .halfFoldDetection()
                .layoutDebugOverlay()
        }
        // 完整播放器打开时由播放器里的宿主负责提示（SwiftUI 不能在已弹出的界面下面再弹 Alert / 订阅页）。
        .appFeedbackHost(isActive: !router.isNowPlayingPresented)
        .hingeFeedback()
        .layoutDebugOverlay()
        #if DEBUG_PANEL
        .task { DebugLayoutSettings.shared.applyLaunchOrientation() }
        #endif
    }

    private var tabs: some View {
        @Bindable var router = router
        return TabView(selection: $router.selectedTab) {
            Tab(AppTab.home.title, systemImage: AppTab.home.systemImage, value: AppTab.home) {
                // TODO(U6): 首页内容在 Features/Home/HomeView.swift。
                NavigationStack { HomeView() }
            }
            Tab(AppTab.search.title, systemImage: AppTab.search.systemImage, value: AppTab.search) {
                // TODO(U2): 搜索在 Features/Search/SearchView.swift。若改用 `role: .search`，
                // iOS 26 会把搜索标签单独放到标签栏末端（顺序变化），先确认用户文档。
                NavigationStack { SearchView() }
            }
            Tab(AppTab.library.title, systemImage: AppTab.library.systemImage, value: AppTab.library) {
                // TODO(U3): 资料库在 Features/Library/LibraryView.swift。
                NavigationStack { LibraryView() }
            }
            Tab(AppTab.themes.title, systemImage: AppTab.themes.systemImage, value: AppTab.themes) {
                NavigationStack { ThemeCenterView() }
            }
            Tab(AppTab.settings.title, systemImage: AppTab.settings.systemImage, value: AppTab.settings) {
                // TODO(D1): 设置在 Features/Settings/SettingsView.swift。
                NavigationStack { SettingsView() }
            }
        }
        .tabViewStyle(.sidebarAdaptable)
        .tabBarMinimizeBehavior(.onScrollDown)
    }
}
