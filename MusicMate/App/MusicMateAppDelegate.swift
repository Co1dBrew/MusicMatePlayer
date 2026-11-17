import UIKit
import UserNotifications

/// 最小的 App 代理（`MusicMateApp` 经 `@UIApplicationDelegateAdaptor` 挂上）：启动时设通知中心代理、注册天气通知的类别，
/// 保证冷启动时点通知也收得到。单测宿主里不碰通知中心。
final class MusicMateAppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        guard !AppEnvironment.isRunningUnitTests else { return true }
        let center = UNUserNotificationCenter.current()
        center.delegate = AppNotificationDelegate.shared
        center.setNotificationCategories(AppNotificationDelegate.categories)
        return true
    }
}

/// 通知中心代理：App 在前台时也显示横幅；点按转给天气提醒排程（`WeatherReminderScheduler.handleNotificationResponse`）。
///
/// `AppEnvironment.start()` 恢复播放队列、读完授权后才 ``attach(_:)``；在那之前收到的点按（冷启动）先存着，接上后再处理。
final class AppNotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
    static let shared = AppNotificationDelegate()

    /// 天气通知的类别：带“播放”按钮（`.foreground`：先打开 App 再播放）。
    static var categories: Set<UNNotificationCategory> {
        let play = UNNotificationAction(
            identifier: WeatherReminderScheduler.playActionIdentifier,
            title: String(localized: "播放"),
            options: [.foreground],
            icon: UNNotificationActionIcon(systemImageName: "play.fill")
        )
        return [
            UNNotificationCategory(
                identifier: WeatherReminderScheduler.categoryIdentifier,
                actions: [play],
                intentIdentifiers: [],
                options: []
            ),
        ]
    }

    private weak var handler: WeatherReminderScheduler?
    private var pending: [(action: String, scene: String?)] = []

    /// 接上处理点按的排程对象，并处理之前存着的点按。
    func attach(_ handler: WeatherReminderScheduler) {
        self.handler = handler
        let queued = pending
        pending = []
        for response in queued {
            handler.handleNotificationResponse(actionIdentifier: response.action, sceneRawValue: response.scene)
        }
    }

    private func receive(action: String, scene: String?) {
        guard let handler else {
            pending.append((action, scene))
            return
        }
        handler.handleNotificationResponse(actionIdentifier: action, sceneRawValue: scene)
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let action = response.actionIdentifier
        let scene = response.notification.request.content.userInfo[WeatherReminderScheduler.sceneUserInfoKey] as? String
        await receive(action: action, scene: scene)
    }
}
