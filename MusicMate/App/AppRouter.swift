import Foundation
import MusicMateCore
import Observation

/// 主界面的标签，按标签栏顺序：四个页面标签（`pages`，名称固定，用户文档按这些名称写：首页、搜索、资料库、设置），
/// 加上听歌识曲（`recognize`：iOS 27+ 的 iPhone 式底部标签栏右侧单独的圆钮，不是页面，见 `MusicRecognitionEntryPolicy`）。
/// 主题不是标签：主题中心一律从“设置 > 外观 > 主题”推入（`AppRouter.openSettings(_:)`）。
enum AppTab: String, CaseIterable, Hashable {
    case home
    case search
    case library
    case settings
    /// 听歌识曲圆钮：选中它只开始识别，`selectedTab` 不变（`AppRouter.selectTab(_:recognition:)`）。
    case recognize

    /// 四个页面标签，按标签栏顺序（iPad 侧边栏 / 顶部标签、Duo 竖向栏里也只有这四个）。
    static let pages: [AppTab] = [.home, .search, .library, .settings]

    /// 是否页面标签（`recognize` 不是）。
    var isPage: Bool { self != .recognize }

    /// 标签名称（标签栏、侧边栏、VoiceOver）。
    var title: String {
        switch self {
        case .home: String(localized: "首页")
        case .search: String(localized: "搜索")
        case .library: String(localized: "资料库")
        case .settings: String(localized: "设置")
        case .recognize: String(localized: "听歌识曲")
        }
    }

    /// 导航栈能否推入音乐详情（专辑 / 歌单 / 艺人）：首页、搜索、资料库的根视图注册了 `musicDetailDestinations()`
    /// （详情页里的“艺人 → 专辑”等链接靠它）；设置没有，正在播放页要打开详情时改去资料库（`AppRouter.openDetail(_:)`）。
    var showsMusicDetails: Bool {
        switch self {
        case .home, .search, .library: true
        case .settings, .recognize: false
        }
    }

    var systemImage: String {
        switch self {
        case .home: "house"
        case .search: "magnifyingglass"
        case .library: "square.stack"
        case .settings: "gearshape"
        // 与竖条按钮、侧边气泡同一图标（`MusicRecognitionButton`）。
        case .recognize: "shazam.logo.fill"
        }
    }
}

/// 导航状态的唯一来源：根界面（引导页 / 主界面）、选中的标签、完整播放器、听歌识曲面板、Apple Music 订阅页、全局提示。
/// `AppEnvironment` 持有唯一实例（`env.router`），视图用 `@Environment(AppRouter.self)`。
/// 只管界面状态：不发播放命令，不读 Pro 状态（打开识曲面板时顺带让传进来的识别服务开始听，见 `startRecognition(with:)`）。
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

    /// 当前选中的页面标签（`AppTab.pages` 之一；标签栏的选中改动经 `selectTab(_:recognition:)`，不会停在 `.recognize`）。
    var selectedTab: AppTab = .home
    /// 是否展示完整播放器（用 `presentNowPlaying()` / `dismissNowPlaying()`；可写是为了绑定 fullScreenCover）。
    var isNowPlayingPresented = false
    /// 听歌识曲面板是否开着：全局只有这一个面板（主界面外层 `.musicRecognitionSheetHost()` 弹出，关闭时停止识别）。
    /// 用 `startRecognition(with:)` 打开；可写是为了绑定 sheet。
    var isRecognitionPresented = false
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

    // MARK: 标签

    /// 标签栏改选中项（`MainTabView` 的 TabView 选中绑定）。页面标签照常切换；听歌识曲（`AppTab.recognize`，
    /// iOS 27+ 标签栏右侧的圆钮）不是页面：开始识别并弹出面板（`startRecognition(with:)`），`selectedTab` 不变。
    /// 没有识别服务时（只有预览 / 测试环境会这样）什么都不做。
    func selectTab(_ tab: AppTab, recognition: MusicRecognitionService?) {
        guard tab.isPage else {
            if let recognition { startRecognition(with: recognition) }
            return
        }
        selectedTab = tab
    }

    /// 首页导航栈的重建标记：每次 ``showHomeRoot()`` 加 1，`MainTabView` 用它作首页 NavigationStack 的 id（退回根）。
    private(set) var homeRootResetCount = 0

    /// 打开首页并回到根（点天气通知本身，让首页天气卡片可见）：收起完整播放器等弹出层、选中首页标签、首页导航栈退回根。
    func showHomeRoot() {
        dismissPresentations()
        selectedTab = .home
        homeRootResetCount += 1
    }

    // MARK: 完整播放器

    func presentNowPlaying() {
        isNowPlayingPresented = true
    }

    func dismissNowPlaying() {
        isNowPlayingPresented = false
    }

    // MARK: 听歌识曲

    /// 开始识别并弹出识别面板。竖条里的圆按钮、侧边气泡都走这里，全局只有一个面板
    /// （按钮所在层随折叠 / 旋转切换时面板不跟着收掉）。面板已开着时什么都不做：不重复开始，也不叠第二个面板。
    /// 关闭面板（含 `dismissPresentations()`）时由面板宿主停止识别（`MusicRecognitionService.reset()`）。
    func startRecognition(with recognition: MusicRecognitionService) {
        guard !isRecognitionPresented else { return }
        recognition.start()
        isRecognitionPresented = true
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

    // MARK: 详情页（正在播放页点歌名 / 艺人名）

    /// 待打开的详情页：落在哪个标签的导航栈（`tab`）、打开什么（`route`）。`id` 让连续两次打开同一页也算一次新请求。
    struct DetailRequest: Hashable, Identifiable {
        let id = UUID()
        let tab: AppTab
        let route: MusicDetailRoute
    }

    /// 待打开的详情页（`openDetail(_:)` 设好，目标标签根视图的 `.pendingMusicDetail(for:)` 用 `takePendingDetail(for:)` 取走推入）。
    private(set) var pendingDetail: DetailRequest?

    /// 在当前标签的导航栈里推入详情页：完整播放器开着（从它点的）就先收起；常驻栏里点的不用关任何东西。
    /// 当前标签不能推入音乐详情（设置，见 `AppTab.showsMusicDetails`）时切到资料库再推入。
    func openDetail(_ route: MusicDetailRoute) {
        let tab = selectedTab.showsMusicDetails ? selectedTab : .library
        isNowPlayingPresented = false
        selectedTab = tab
        pendingDetail = DetailRequest(tab: tab, route: route)
    }

    /// 取走给 `tab` 的待打开详情页并清空；没有、或是给别的标签的，返回 nil（不清空）。
    func takePendingDetail(for tab: AppTab) -> MusicDetailRoute? {
        guard let pendingDetail, pendingDetail.tab == tab else { return nil }
        self.pendingDetail = nil
        return pendingDetail.route
    }

    // MARK: 设置里的页（主题中心等）

    /// 待在设置导航栈里推入的页（`route`）。`id` 让连续两次打开同一页也算一次新请求。
    struct SettingsRequest: Hashable, Identifiable {
        let id = UUID()
        let route: SettingsRoute
    }

    /// 待在设置导航栈里推入的页（`openSettings(_:)` 设好，设置根视图的 `.pendingSettingsRoute()` 用
    /// `takePendingSettingsRoute()` 取走推入）。
    private(set) var pendingSettingsRoute: SettingsRequest?

    /// 切到设置标签，并在设置导航栈里推入 `route`。主题不是单独的标签：打开主题中心 / 主题预览一律走这里
    /// （设置“外观 > 主题”行、截图钩子）。完整播放器开着时先收起。
    func openSettings(_ route: SettingsRoute) {
        isNowPlayingPresented = false
        selectedTab = .settings
        pendingSettingsRoute = SettingsRequest(route: route)
    }

    /// 取走待推入的设置页并清空；没有时为 nil。
    func takePendingSettingsRoute() -> SettingsRoute? {
        guard let pendingSettingsRoute else { return nil }
        self.pendingSettingsRoute = nil
        return pendingSettingsRoute.route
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

    /// 收起本对象管理的弹出层（完整播放器、听歌识曲面板、订阅页）。别的面板要在最上层弹出时调用（例如导入主题包）：
    /// SwiftUI 同一时间只弹一个 sheet，后来的要等前一个关闭才弹出。
    func dismissPresentations() {
        isNowPlayingPresented = false
        isRecognitionPresented = false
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
