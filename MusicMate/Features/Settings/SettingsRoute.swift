import SwiftUI

/// 别处可请求在设置标签导航栈里推入的页（`AppRouter.openSettings(_:)`）。主题不是单独的标签，主题中心一律从设置进。
enum SettingsRoute: Hashable {
    /// 主题中心（设置 > 外观 > 主题）。
    case themeCenter
    /// 主题中心，推入后再打开该主题的预览（sheet）。
    case themePreview(themeID: String)
    /// App 图标（设置 > 外观 > App 图标）。
    case appIcon
    /// 设置 > 天气与通知（1.4；设置页“天气与通知”行与“天气与音乐”页的“天气设置”都经这里推入）。
    case weather
    /// 设置 > iCloud 同步（FR-SYNC-01；设置页“iCloud 同步”行与截图钩子 `icloudSync` 经这里推入）。
    case iCloudSync
}

extension View {
    /// 设置标签的根视图（在 NavigationStack **里面**）用：取走 `AppRouter.pendingSettingsRoute`，在设置导航栈里推入。
    /// 设置页的“外观 > 主题”行也经这里推入（`router.openSettings(.themeCenter)`），所以栈里同一时间只有一份主题中心，
    /// 它自己注册的 `navigationDestination(for: ThemeCenterRoute.self)`（App 图标页）不会重复注册。
    /// 已推入时再来新请求：就地换成新的一页（同一个目的地，不叠第二份）。推入的页根视图都挂 `.extendsToDockedPlayer()`。
    func pendingSettingsRoute() -> some View {
        modifier(PendingSettingsRouteHost())
    }
}

private struct PendingSettingsRouteHost: ViewModifier {
    /// 推入的一页；`id` 让同一路由的新请求也算一次变化。
    struct Push: Hashable, Identifiable {
        let id = UUID()
        let route: SettingsRoute
    }

    @Environment(AppRouter.self) private var router
    @State private var push: Push?

    func body(content: Content) -> some View {
        content
            .navigationDestination(item: $push) { push in
                destination(for: push.route)
            }
            // 刚切到的设置标签第一次出现时取（标签内容按需加载），已加载时观察到新请求再取。
            .onAppear(perform: consume)
            .onChange(of: router.pendingSettingsRoute) { consume() }
    }

    @ViewBuilder
    private func destination(for route: SettingsRoute) -> some View {
        switch route {
        case .themeCenter:
            ThemeCenterView()
                .extendsToDockedPlayer()
        case .themePreview(let themeID):
            ThemeCenterView(initialPreviewThemeID: themeID)
                .extendsToDockedPlayer()
        case .appIcon:
            AppIconPickerView()
                .extendsToDockedPlayer()
        case .weather:
            WeatherSettingsView()
                .extendsToDockedPlayer()
        case .iCloudSync:
            ICloudSyncSettingsView()
                .extendsToDockedPlayer()
        }
    }

    private func consume() {
        guard let route = router.takePendingSettingsRoute() else { return }
        push = Push(route: route)
    }
}
