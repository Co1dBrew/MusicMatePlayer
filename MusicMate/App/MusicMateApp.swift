import SwiftUI

@main
struct MusicMateApp: App {
    /// 依赖容器只创建一次。
    @State private var appEnvironment = AppEnvironment.live()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                // 主题：配色方案、Theme 环境值、tint（DesignSystem/ThemeRoot.swift）。
                .themeRoot(appEnvironment.themes)
                .environment(appEnvironment)
                .environment(appEnvironment.auth)
                .environment(appEnvironment.player)
                .environment(appEnvironment.themes)
                .environment(appEnvironment.entitlements)
                .environment(appEnvironment.icons)
                .environment(appEnvironment.themeImport)
                .environment(appEnvironment.router)
                .environment(appEnvironment.localPlaylists)
                .environment(appEnvironment.recognition)
                .environment(appEnvironment.recognitionBubble)
                .environment(appEnvironment.personalization)
                .environment(appEnvironment.searchHistory)
                .environment(appEnvironment.recognitionHistory)
                .environment(appEnvironment.weather)
                .task { await appEnvironment.start() }
                // 从文件 App / 分享菜单 / AirDrop 打开的 .mtheme（系统拷进收件箱的副本）；其他 URL 忽略。
                .onOpenURL { url in
                    Task { await appEnvironment.themeImport.handleIncomingURL(url) }
                }
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                Task { await appEnvironment.sceneDidBecomeActive() }
            case .background:
                // 进入后台时立即保存播放队列快照（之后进程可能被系统结束）。
                appEnvironment.player.persistNow()
                // 收听日志：正在播放时会话继续（后台音频），否则结束当前会话。
                appEnvironment.listening.sceneDidEnterBackground(isPlaying: appEnvironment.player.status.isPlaying)
            default:
                break
            }
        }
    }
}
