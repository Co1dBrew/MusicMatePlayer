import Foundation
import MusicMateCore
import UIKit

/// musicmate:// 深链（PRD FR-WX-13：小组件点按；链接格式见 Core 的 `MusicMateDeepLink`）的处理。
///
/// - `.playScene(情境)`：开始该情境的连续播放（同天气通知的“播放”）；没带情境时用此刻的情境；都没有（还没设位置、取不到天气）
///   回首页，天气卡片会引导选城市。
/// - `.weatherLegal`：用系统浏览器打开 Apple 天气的法律说明页；取不到链接时回首页。
/// - `.weatherHome`：回首页（天气卡片）。
///
/// `AppEnvironment.start()` 恢复播放队列、读完授权后才 ``attach(_:)``（同天气通知的点按，`AppNotificationDelegate`）；
/// 在那之前（冷启动）收到的链接先存着，只留最后一个，接上后再处理。
final class DeepLinkHandler {
    /// 处理链接要用的操作（`AppEnvironment.deepLinkActions`；单测换成记录调用的假操作）。
    struct Actions {
        /// 此刻的天气情境；没有天气时为 nil。
        var currentScene: @MainActor () -> WeatherScene?
        /// 开始该情境的连续播放。
        var playScene: @MainActor (WeatherScene) -> Void
        /// 回到首页根（天气卡片）。
        var showHome: @MainActor () -> Void
        /// Apple 天气的法律说明页：还没取到时先取一次，仍取不到为 nil。
        var legalPageURL: @MainActor () async -> URL?
        /// 用系统打开网页。
        var openURL: @MainActor (URL) -> Void
    }

    /// 还没接上时收到的链接（只留最后一个）。
    private(set) var pending: MusicMateDeepLink?
    private var actions: Actions?

    /// 认得的深链返回 true（处理，或还没接上时先存着）；认不出返回 false，调用方交给别的处理（主题导入）。
    @discardableResult
    func handle(_ url: URL) -> Bool {
        guard let link = MusicMateDeepLink(url: url) else { return false }
        handle(link)
        return true
    }

    /// 处理一个深链；还没接上时先存着（返回 nil）。返回处理中的任务（单测等它做完）。
    @discardableResult
    func handle(_ link: MusicMateDeepLink) -> Task<Void, Never>? {
        guard let actions else {
            pending = link
            return nil
        }
        return Task { await Self.perform(link, with: actions) }
    }

    /// 接上操作，并处理之前存着的链接（返回它的任务；没有时为 nil）。
    @discardableResult
    func attach(_ actions: Actions) -> Task<Void, Never>? {
        self.actions = actions
        guard let link = pending else { return nil }
        pending = nil
        return handle(link)
    }

    static func perform(_ link: MusicMateDeepLink, with actions: Actions) async {
        switch link {
        case let .playScene(scene):
            if let scene = scene ?? actions.currentScene() {
                actions.playScene(scene)
            } else {
                actions.showHome()
            }
        case .weatherLegal:
            if let url = await actions.legalPageURL() {
                actions.openURL(url)
            } else {
                actions.showHome()
            }
        case .weatherHome:
            actions.showHome()
        }
    }
}

extension AppEnvironment {
    /// 深链用的操作：情境播放同天气通知的“播放”（`startWeatherSceneStream`），回首页用 `router.showHomeRoot()`，
    /// 法律说明页用天气的来源标识（还没取到时取一次）、交给系统浏览器打开。
    var deepLinkActions: DeepLinkHandler.Actions {
        DeepLinkHandler.Actions(
            currentScene: { [weak weather = self.weather] in weather?.currentScene },
            playScene: { [weak self] scene in _ = self?.startWeatherSceneStream(scene) },
            showHome: { [weak router = self.router] in router?.showHomeRoot() },
            legalPageURL: { [weak weather = self.weather] in
                guard let weather else { return nil }
                await weather.loadAttribution()
                return weather.attribution?.legalPageURL
            },
            openURL: { url in UIApplication.shared.open(url) }
        )
    }
}
