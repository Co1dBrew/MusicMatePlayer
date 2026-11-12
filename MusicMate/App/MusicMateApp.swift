import SwiftUI

@main
struct MusicMateApp: App {
    /// 依赖容器只创建一次。
    @State private var appEnvironment = AppEnvironment.live()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(appEnvironment)
                .environment(appEnvironment.auth)
                .environment(appEnvironment.player)
                .task { await appEnvironment.start() }
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                Task { await appEnvironment.sceneDidBecomeActive() }
            case .background:
                // 进入后台时立即保存播放队列快照（之后进程可能被系统结束）。
                appEnvironment.player.persistNow()
            default:
                break
            }
        }
    }
}
