import Foundation
import MusicMateCore
import Observation

/// 主界面的标签。名称固定（用户文档按这些名称写）：首页、搜索、资料库、主题、设置。
enum AppTab: String, CaseIterable, Hashable {
    case home
    case search
    case library
    case themes
    case settings

    /// 标签名称（标签栏、侧边栏、VoiceOver）。
    var title: String {
        switch self {
        case .home: String(localized: "首页")
        case .search: String(localized: "搜索")
        case .library: String(localized: "资料库")
        case .themes: String(localized: "主题")
        case .settings: String(localized: "设置")
        }
    }

    var systemImage: String {
        switch self {
        case .home: "house"
        case .search: "magnifyingglass"
        case .library: "square.stack"
        case .themes: "paintpalette"
        case .settings: "gearshape"
        }
    }
}

/// 导航状态的唯一来源：根界面（引导页 / 主界面）、选中的标签、完整播放器、Apple Music 订阅页、全局提示。
/// `AppEnvironment` 持有唯一实例（`env.router`），视图用 `@Environment(AppRouter.self)`。
/// 只管界面状态：不发播放命令，不读 Pro 状态。
@MainActor
@Observable
final class AppRouter {
    enum RootScreen: Hashable {
        case onboarding
        case main
    }

    /// 打开 Apple Music 订阅页的请求（由 `.appFeedbackHost()` 用 `.musicSubscriptionOffer` 展示）。
    struct SubscriptionOfferRequest: Hashable, Identifiable {
        /// 订阅页上的说明（对应 `MusicSubscriptionOffer.MessageIdentifier`）。
        enum Message: Hashable {
            /// 一般介绍（“了解 Apple Music”）。
            case join
            /// 播放需要订阅。
            case playMusic
            /// 添加到资料库需要订阅。
            case addMusic
        }

        let id = UUID()
        var message: Message
        /// Apple Music 曲库 ID（如 `TrackRef.catalogId`），订阅页会展示这个条目；不知道时为 nil。
        var itemID: String?
    }

    /// 全局提示条（顶部；3 秒后自动消失，轻点关闭）。
    struct Notice: Hashable, Identifiable {
        let id = UUID()
        let message: String
        var systemImage: String?
    }

    /// 当前选中的标签。
    var selectedTab: AppTab = .home
    /// 是否展示完整播放器（用 `presentNowPlaying()` / `dismissNowPlaying()`；可写是为了绑定 fullScreenCover）。
    var isNowPlayingPresented = false
    /// 待展示的订阅页；nil 表示不展示。
    private(set) var subscriptionOffer: SubscriptionOfferRequest?
    /// 当前的全局提示。
    private(set) var notice: Notice?
    /// 是否完成过首启引导（`AppPreferences.hasCompletedOnboarding`）。
    private(set) var hasCompletedOnboarding: Bool
    /// 待搜索词：别处（自然语言选曲的“搜索 Apple Music”）用 `requestSearch(_:)` 设好并切到搜索标签，
    /// 搜索页出现或观察到变化时用 `takePendingSearchQuery()` 取走（取走即清空），在曲库中立即搜索。
    private(set) var pendingSearchQuery: String?

    @ObservationIgnored private let store: JSONFileStore
    @ObservationIgnored private let log: AppLog

    init(store: JSONFileStore, log: AppLog) {
        self.store = store
        self.log = log
        hasCompletedOnboarding = store.load(AppPreferences.self, forKey: .preferences)?.hasCompletedOnboarding ?? false
    }

    // MARK: 根界面

    /// 根界面：未完成首启时是引导页，之后是主界面。
    var rootScreen: RootScreen {
        #if DEBUG_PANEL
        if let forcedRootScreen { return forcedRootScreen }
        #endif
        return hasCompletedOnboarding ? .main : .onboarding
    }

    /// 首启完成（已授权，或用户选择暂不授权）：写入 `AppPreferences.hasCompletedOnboarding`（保留其他偏好），进入主界面。
    func completeOnboarding() {
        #if DEBUG_PANEL
        forcedRootScreen = nil
        #endif
        guard !hasCompletedOnboarding else { return }
        hasCompletedOnboarding = true
        var preferences = store.load(AppPreferences.self, forKey: .preferences) ?? .default
        preferences.hasCompletedOnboarding = true
        do {
            try store.save(preferences, forKey: .preferences)
            log.info(.app, "onboarding completed")
        } catch {
            // 保存失败只影响下次启动（会再显示一次引导页），本次照常进入主界面。
            log.error(.store, "save preferences failed: \(AppLog.code(of: error))")
        }
    }

    // MARK: 完整播放器

    func presentNowPlaying() {
        isNowPlayingPresented = true
    }

    func dismissNowPlaying() {
        isNowPlayingPresented = false
    }

    // MARK: 搜索

    /// 切到搜索标签并请求在 Apple Music 曲库中搜索 `term`（去掉首尾空白后为空时不动）。
    func requestSearch(_ term: String) {
        let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        pendingSearchQuery = trimmed
        selectedTab = .search
    }

    /// 取走待搜索词并清空；没有时为 nil。
    func takePendingSearchQuery() -> String? {
        guard let term = pendingSearchQuery else { return nil }
        pendingSearchQuery = nil
        return term
    }

    // MARK: 订阅页

    /// 打开 Apple Music 订阅页。`itemID` 是曲库 ID（可空），订阅页会展示该条目。
    func presentSubscriptionOffer(itemID: String? = nil, message: SubscriptionOfferRequest.Message = .playMusic) {
        subscriptionOffer = SubscriptionOfferRequest(message: message, itemID: itemID)
    }

    func dismissSubscriptionOffer() {
        subscriptionOffer = nil
    }

    /// 订阅页加载失败（未登录、地区不支持、网络等）：关闭并给出提示。
    func subscriptionOfferDidFailToLoad() {
        subscriptionOffer = nil
        log.error(.app, "subscription offer failed to load")
        showNotice(String(localized: "暂时无法打开 Apple Music 订阅页，请稍后再试。"), systemImage: "exclamationmark.triangle")
    }

    // MARK: 全局提示

    func showNotice(_ message: String, systemImage: String? = nil) {
        notice = Notice(message: message, systemImage: systemImage)
    }

    /// 关闭提示。给出 id 时只关闭这一条（前一条的自动消失计时不会关掉后来的提示）。
    func dismissNotice(id: Notice.ID? = nil) {
        guard let notice, id == nil || notice.id == id else { return }
        self.notice = nil
    }

    // MARK: 弹出层

    /// 收起本对象管理的弹出层（完整播放器、订阅页）。别的面板要在最上层弹出时调用（例如导入主题包）：
    /// SwiftUI 同一时间只弹一个 sheet，后来的要等前一个关闭才弹出。
    func dismissPresentations() {
        isNowPlayingPresented = false
        subscriptionOffer = nil
    }

    // MARK: 调试

    #if DEBUG_PANEL
    @ObservationIgnored private var storedForcedRootScreen: RootScreen?

    /// 截图钩子用：强制根界面（不写入偏好）；nil 时按首启状态。手写观察，`#if` 里的存储属性不经 @Observable 展开。
    var forcedRootScreen: RootScreen? {
        get {
            access(keyPath: \.forcedRootScreen)
            return storedForcedRootScreen
        }
        set {
            withMutation(keyPath: \.forcedRootScreen) {
                storedForcedRootScreen = newValue
            }
        }
    }

    /// 调试面板“重置首启引导”：写回 `hasCompletedOnboarding = false`（保留其他偏好），立即回到引导页。
    func resetOnboarding() {
        forcedRootScreen = nil
        hasCompletedOnboarding = false
        var preferences = store.load(AppPreferences.self, forKey: .preferences) ?? .default
        preferences.hasCompletedOnboarding = false
        do {
            try store.save(preferences, forKey: .preferences)
            log.info(.debug, "onboarding reset")
        } catch {
            log.error(.store, "save preferences failed: \(AppLog.code(of: error))")
        }
    }
    #endif
}
