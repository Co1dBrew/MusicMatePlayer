import Foundation
import MusicMateCore
import Observation

/// 何时弹出“开启个性化推荐”邀请（纯函数，可单测）。
///
/// - 正常启动：已完成首启引导、还没询问过（`AppPreferences.hasShownPersonalizationInvite == false`）、不在单元测试宿主里
///   （`AppEnvironment.isRunningUnitTests`）。新装：引导完成、进入主界面就弹（同一次运行）；
///   老用户（已完成引导、没询问过）：下次启动进入主界面后弹一次。
/// - 截图钩子（启动参数 `-MMDemoScreen <值>`，只在 DEBUG_PANEL 下由调用方读取）：值为 `personalizationInvite` 时强制弹出
///   （不看引导与测试宿主；本次运行选过就不再弹），其他值一律不弹，免得挡住别的钩子的界面。
/// - 弹出的时机另看 `canPresentNow(...)`。
nonisolated enum PersonalizationInvitePolicy {
    /// 启动参数里截图钩子的影响。
    nonisolated enum LaunchOverride: Equatable, Sendable {
        /// 没有截图钩子：按正常条件。
        case none
        /// 其他截图钩子：不弹。
        case suppressed
        /// `-MMDemoScreen personalizationInvite`：强制弹出。
        case forced

        /// 截图钩子的启动参数名（同 `ThemeDemoScreen.argument`）。
        static let demoScreenArgument = "-MMDemoScreen"
        /// 强制弹出邀请的钩子值（同 `AppDemoScreen.personalizationInvite`）。
        static let demoScreenValue = "personalizationInvite"

        /// 从启动参数读取；`-MMDemoScreen` 后面没有值时当作没有钩子（同 `AppDemoScreen.fromLaunchArguments`）。
        init(arguments: [String]) {
            guard let index = arguments.firstIndex(of: Self.demoScreenArgument), arguments.indices.contains(index + 1) else {
                self = .none
                return
            }
            self = arguments[index + 1] == Self.demoScreenValue ? .forced : .suppressed
        }
    }

    /// 是否需要弹出邀请。`hasShownInvite`：已经询问过（偏好里的标记，或本次运行已选过）。
    static func shouldPresent(
        hasCompletedOnboarding: Bool,
        hasShownInvite: Bool,
        isRunningUnitTests: Bool,
        launchOverride: LaunchOverride
    ) -> Bool {
        switch launchOverride {
        case .forced: !hasShownInvite
        case .suppressed: false
        case .none: hasCompletedOnboarding && !hasShownInvite && !isRunningUnitTests
        }
    }

    /// 现在能否弹出：完整播放器、订阅页或主题导入面板正在显示时不弹（SwiftUI 同一时间只弹一个），等它们都关掉再弹。
    static func canPresentNow(
        isNowPlayingPresented: Bool,
        isSubscriptionOfferPresented: Bool,
        isThemeImportActive: Bool
    ) -> Bool {
        !isNowPlayingPresented && !isSubscriptionOfferPresented && !isThemeImportActive
    }
}

/// “开启个性化推荐”邀请的状态与两个选择（何时弹见 `PersonalizationInvitePolicy`，界面见 `PersonalizationInviteView`）。
///
/// - “开启”：打开收听日志（经 `ListeningLogInvite.accept()`，收听日志邀请卡随之不再显示）和“记录搜索与识曲记录”
///   （`PersonalizationSettings.setRecommendationSignalsEnabled(true)`）。收听日志目录不可用（`recorder.isAvailable == false`）
///   时只打开后者，邀请卡同样记为已邀请，不报错。
/// - “暂不开启”：不动两项开关（新装时两项都是关闭），收听日志邀请卡照 `ListeningLogInvite.decline()` 记为已邀请，不再反复打扰。
/// - 两个选择都把 `AppPreferences.hasShownPersonalizationInvite` 记为 true：先重新读取偏好、只改这一项再保存
///   （同 `PersonalizationSettings` / `ListeningRecorder`），不覆盖 AppRouter、收听日志写入的其他偏好。
///   保存失败只记错误码，本次运行仍不再弹。
@MainActor
@Observable
final class PersonalizationInvite {
    /// 是否已经询问过（偏好 `hasShownPersonalizationInvite`；点了任一按钮后为 true）。
    private(set) var hasShown: Bool

    @ObservationIgnored private let recorder: ListeningRecorder
    @ObservationIgnored private let personalization: PersonalizationSettings
    @ObservationIgnored private let listeningLogInvite: ListeningLogInvite
    @ObservationIgnored private let store: JSONFileStore
    @ObservationIgnored private let log: AppLog

    /// - Parameter ignoresStoredFlag: 截图钩子强制弹出时为 true：不看偏好里的标记（启动时不改偏好；选过之后照常写入）。
    init(
        recorder: ListeningRecorder,
        personalization: PersonalizationSettings,
        store: JSONFileStore,
        log: AppLog,
        ignoresStoredFlag: Bool = false
    ) {
        self.recorder = recorder
        self.personalization = personalization
        self.store = store
        self.log = log
        listeningLogInvite = ListeningLogInvite(recorder: recorder, store: store, log: log)
        let stored = store.load(AppPreferences.self, forKey: .preferences)?.hasShownPersonalizationInvite ?? false
        hasShown = ignoresStoredFlag ? false : stored
    }

    convenience init(environment: AppEnvironment, ignoresStoredFlag: Bool = false) {
        self.init(
            recorder: environment.listening,
            personalization: environment.personalization,
            store: environment.store,
            log: environment.log,
            ignoresStoredFlag: ignoresStoredFlag
        )
    }

    /// 收听日志能否开启（日志目录可用）；不能时“开启”只打开搜索与识曲记录。
    var canEnableListeningLog: Bool { recorder.isAvailable }

    /// “开启”。
    func accept() {
        if recorder.isAvailable {
            listeningLogInvite.accept()
        } else {
            listeningLogInvite.markHandled()
        }
        personalization.setRecommendationSignalsEnabled(true)
        markShown()
        log.info(.app, "personalization invite accepted")
    }

    /// “暂不开启”。
    func decline() {
        listeningLogInvite.decline()
        markShown()
        log.info(.app, "personalization invite declined")
    }

    private func markShown() {
        hasShown = true
        var preferences = store.load(AppPreferences.self, forKey: .preferences) ?? .default
        preferences.hasShownPersonalizationInvite = true
        do {
            try store.save(preferences, forKey: .preferences)
        } catch {
            log.error(.store, "save preferences failed: \(AppLog.code(of: error))")
        }
    }
}
