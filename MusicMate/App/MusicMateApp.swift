import AppIntents
import SwiftUI

@main
struct MusicMateApp: App {
    /// 依赖容器只创建一次（`init` 里）。
    @State private var appEnvironment: AppEnvironment
    /// 启动时设通知中心代理、注册天气通知的类别（冷启动时点通知也收得到）。
    @UIApplicationDelegateAdaptor(MusicMateAppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var scenePhase

    init() {
        let environment = AppEnvironment.live()
        _appEnvironment = State(initialValue: environment)
        // Siri / 快捷指令的天气意图（FR-WX-14，Features/Weather/WeatherIntents.swift）经 `@Dependency` 取同一个容器。
        // 系统为意图启动 App（含不打开 App 的“现在的天气适合听什么”）时先跑这里，再执行意图。
        AppDependencyManager.shared.add(dependency: environment)
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                // 主题：配色方案、Theme 环境值、tint（DesignSystem/ThemeRoot.swift）。
                .themeRoot(appEnvironment.themes, weather: appEnvironment.weather)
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
                // musicmate:// 深链（小组件点按，FR-WX-13）先交给 deepLinks（start() 之前收到的先存着）；认不出的是从文件 App /
                // 分享菜单 / AirDrop 打开的 .mtheme（系统拷进收件箱的副本），交给主题导入；其他 URL 忽略。
                .onOpenURL { url in
                    guard !appEnvironment.deepLinks.handle(url) else { return }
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
                // 天气提醒：有开启的提醒时约一次后台刷新（全部关闭时取消）。
                appEnvironment.weatherReminders.updateBackgroundRefresh()
                // 情境播放的实时活动：在后台不开始新的（ActivityKit 要求前台），已有的照常更新、结束。
                appEnvironment.weatherLiveActivity.sceneDidEnterBackground()
            default:
                break
            }
        }
        // 天气提醒的后台刷新（FR-WX-08）：不定位，刷新天气后重排，再约下一次。任务 ID 登记在 Info.plist。
        .backgroundTask(.appRefresh(WeatherReminderScheduler.backgroundTaskIdentifier)) { [appEnvironment] in
            await appEnvironment.handleWeatherBackgroundRefresh()
        }
    }
}
