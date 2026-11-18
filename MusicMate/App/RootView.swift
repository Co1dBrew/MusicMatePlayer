import SwiftUI

/// 根视图：未完成首启显示引导页（`OnboardingView`），之后是主界面（`MainTabView`），由 `router.rootScreen` 决定。
/// 导入面板（`.themeImportPresenter()`）挂在最外层：从其他 App 打开 `.mtheme` 时任何界面都能弹出。
struct RootView: View {
    @Environment(AppRouter.self) private var router
    @Environment(ThemeImportCoordinator.self) private var themeImport
    @Environment(\.theme) private var theme
    #if DEBUG_PANEL
    @Environment(AppEnvironment.self) private var environment
    /// 截图钩子：`-MMDemoScreen <值>`（见 `AppDemoScreen`）。
    private let demoScreen = AppDemoScreen.fromLaunchArguments()
    /// `widgetPreview`：模拟天气准备好之后盖上小组件预览页。
    @State private var showsWidgetPreview = false
    /// `liveActivityPreview`：模拟天气准备好之后盖上实时活动预览页。
    @State private var showsLiveActivityPreview = false
    #endif

    var body: some View {
        content
            .themeImportPresenter()
            // 导入开始（含从其他 App 打开 .mtheme）时先收起完整播放器、订阅页（主题中心自己收起预览 sheet）：
            // SwiftUI 同一时间只弹一个 sheet，后来的排队到前一个关闭，不收起的话导入面板要等用户自己关掉它们。
            .onChange(of: themeImport.phase == .idle) { _, isIdle in
                if !isIdle { router.dismissPresentations() }
            }
    }

    @ViewBuilder
    private var content: some View {
        #if DEBUG_PANEL
        appContent
            .task { await applyDemoScreen() }
            .fullScreenCover(isPresented: $showsWidgetPreview) { WeatherWidgetPreviewScreen() }
            .fullScreenCover(isPresented: $showsLiveActivityPreview) {
                if case let .liveActivityPreview(scene)? = demoScreen {
                    WeatherSceneLiveActivityPreviewScreen(scene: scene)
                }
            }
        #else
        appContent
        #endif
    }

    private var appContent: some View {
        Group {
            switch router.rootScreen {
            case .onboarding:
                OnboardingView()
                    .transition(.opacity)
            case .main:
                MainTabView()
                    // 首次进入主界面时邀请开启个性化推荐（新装：引导完成后立即；老用户：下次启动），见 `PersonalizationInvitePolicy`。
                    .personalizationInvitePresenter()
                    // 天气提醒打开前的说明 sheet 与“去系统设置”提示（设置页开关、首页邀请共用），见 `WeatherReminderConsentModel`。
                    .weatherReminderConsentPresenter()
                    .transition(.opacity)
            }
        }
        .animation(theme.motion.animation, value: router.rootScreen)
    }

    #if DEBUG_PANEL
    private func applyDemoScreen() async {
        switch demoScreen {
        case .main?:
            router.forcedRootScreen = .main
            await environment.loadDemoQueue()
        case .home?:
            // 暂停的示例队列让首页显示“继续播放”卡片（只准备、不播放）；最近播放来自假数据。
            router.forcedRootScreen = .main
            router.selectedTab = .home
            await environment.loadDemoQueue()
        case .onboarding?:
            router.forcedRootScreen = .onboarding
        case .search?:
            // 关键词由 SearchView 读取启动参数预填。
            router.forcedRootScreen = .main
            environment.useMockData = true
            router.selectedTab = .search
        case .searchRecents?:
            // 打开记录开关、清空后写入示例搜索词（倒序写，最先的显示在最前），停在搜索页空查询状态（“最近搜索”）。
            router.forcedRootScreen = .main
            environment.useMockData = true
            environment.personalization.setRecommendationSignalsEnabled(true)
            try? environment.searchHistory.clearAll()
            for query in AppDemoScreen.sampleSearchQueries.reversed() {
                environment.searchHistory.record(query: query)
            }
            router.selectedTab = .search
        case .library?, .smartRules?, .smartRuleEditor?, .librarySelect?, .addToPlaylist?, .duplicates?:
            // 内容种类、智能歌单、选择模式、加入歌单面板与重复歌曲页由 LibraryView 读取启动参数切换。
            router.forcedRootScreen = .main
            environment.useMockData = true
            router.selectedTab = .library
        case .nowPlaying?:
            // 模板与形态由 NowPlayingView 读取启动参数决定（halfFold 时注入模拟折痕）。
            router.forcedRootScreen = .main
            await environment.loadDemoQueue()
            router.presentNowPlaying()
        case .stationNowPlaying?:
            // 假数据的直播电台（Mock 引擎，不出声）+ 正在播放页：电台标签、队列页说明、禁用的随机 / 重复。
            router.forcedRootScreen = .main
            await environment.playDemoStation()
            router.presentNowPlaying()
        case .settings?, .diagnostics?, .debugPanel?, .listeningLog?:
            // 诊断信息 / 调试面板 / 收听日志页由 SettingsView 读取启动参数推入。
            router.forcedRootScreen = .main
            router.selectedTab = .settings
        case .listeningLogList?, .listeningLogListWeather?:
            // 假数据：清空 → 写入示例收听日志（开启记录）→ 再切到设置，收听日志页与记录列表由
            // SettingsView / ListeningLogSettingsView 读取启动参数推入（切标签放在写完之后，列表读到的就是示例）；
            // `listeningLogList:weather` 时示例记录按天带上天气（日期标题旁的天气图标）。
            router.forcedRootScreen = .main
            environment.useMockData = true
            try? await environment.listening.clearAll()
            _ = try? await environment.writeSampleListeningLog(
                seed: ListeningLogSampleGenerator.defaultSeed, withWeather: demoScreen == .listeningLogListWeather
            )
            router.selectedTab = .settings
        case let .recommendations(mode)?:
            // 假数据与推荐的模拟结果在这里和 HomeView 里各设一次（都不改变已有结果，谁先执行都行）；整页由 HomeView 读取启动参数推入。
            router.forcedRootScreen = .main
            environment.prepareRecommendationsDemo(mode)
            // 除 local / weather（`writesSampleListeningLog`）外先关掉收听日志并清空：截图不受模拟器上残留的示例记录影响（local 由 HomeView 写入示例记录后推入“猜你喜欢”页）。
            if !mode.writesSampleListeningLog {
                environment.listening.setEnabled(false)
                try? await environment.listening.clearAll()
            }
            router.selectedTab = .home
        case .guessYouLike?, .guessYouLikeStream?:
            // 假数据；写入示例信号后开播“猜你喜欢”无限流（Mock 引擎，不出声），开播完成再打开正在播放页
            // （`guessYouLikeStream:queue` 时队列由 NowPlayingView 读取启动参数一打开就显示）。
            router.forcedRootScreen = .main
            await environment.prepareGuessYouLikeDemo()
            await environment.startGuessYouLikeStream().value
            router.presentNowPlaying()
        case let .weatherScene(scene, _)?:
            // 假数据 + 模拟天气；写入示例信号后开播该情境的连续播放（Mock 引擎，不出声），开播完成再打开正在播放页
            // （`weatherScene:<情境>:queue` 时队列由 NowPlayingView 读取启动参数一打开就显示）。
            router.forcedRootScreen = .main
            await environment.prepareWeatherSceneDemo()
            await environment.startWeatherSceneStream(scene).value
            router.presentNowPlaying()
        case let .weatherHome(condition)?:
            // 假数据（暂停的示例队列让首页显示“继续播放”卡片，只准备、不播放）+ 模拟天气：类别与昼夜按参数、位置设为测试城市；
            // `noLocation` 清掉位置（卡片显示“看看今天的天气适合听什么”）。
            router.forcedRootScreen = .main
            router.selectedTab = .home
            if condition?.forcesReminderInvite == true {
                // `:invite`：不看“出现过”的记录，直接显示首页天气卡片下方的提醒邀请（出现即照常记下）。
                environment.weatherReminderConsent.forceHomeInviteForDemo()
            }
            await environment.loadDemoQueue()
            await environment.prepareWeatherDemo(condition)
        case let .weatherEffect(condition)?:
            // 同 `weatherHome:<类别>[:night]`，再打开（并保存）天气背景效果开关，停在首页看背景上的效果（FR-WX-09）。
            router.forcedRootScreen = .main
            router.selectedTab = .home
            environment.themes.weatherBackgroundEffectsEnabled = true
            await environment.loadDemoQueue()
            await environment.prepareWeatherDemo(condition)
        case let .widgetPreview(condition)?:
            // 模拟天气（类别与昼夜按参数、位置设为测试城市；`noLocation` 清掉位置），App 照常把天气发布给小组件（写 App Group），
            // 再盖上小组件预览页（`Features/Debug/WeatherWidgetPreviewScreen.swift`，读刚写的文件）。
            router.forcedRootScreen = .main
            await environment.prepareWeatherDemo(condition)
            showsWidgetPreview = true
        case .liveActivityPreview?:
            // 模拟天气（白天小雨、测试城市；App 照常把 Apple 天气标识写进 App Group），再盖上实时活动预览页
            // （`Features/Debug/WeatherSceneLiveActivityPreviewScreen.swift`：锁屏横幅与灵动岛，界面与小组件扩展同一份）。
            router.forcedRootScreen = .main
            await environment.prepareWeatherDemo(.demoDefault)
            showsLiveActivityPreview = true
        case .weatherMusic?:
            // 同 `weatherHome:light-rain`；“天气与音乐”页由 HomeView 读取启动参数推入。
            router.forcedRootScreen = .main
            router.selectedTab = .home
            await environment.loadDemoQueue()
            await environment.prepareWeatherDemo(.demoDefault)
        case let .weatherRecap(insufficient)?:
            // 假数据 + 模拟天气（同 `weatherMusic`，不准备队列），清空后写入天气回顾的示例记录（会开启记录）。“天气与音乐”页由
            // HomeView 推入、“天气回顾”再由该页推入（都读取启动参数）；先推入也不要紧，记录写完后回顾页随记录器的 changeToken 重新统计。
            router.forcedRootScreen = .main
            router.selectedTab = .home
            await environment.prepareWeatherRecapDemo(insufficient: insufficient)
        case .weatherSettings?:
            // 模拟天气（白天小雨、测试城市），切到设置标签并推入“天气与通知”（设置根视图的 `.pendingSettingsRoute()` 推入）。
            router.forcedRootScreen = .main
            await environment.prepareWeatherDemo(.demoDefault)
            router.openSettings(.weather)
        case .weatherReminderConsent?:
            // 同 `weatherSettings`，推入后再弹出打开降水提醒前的说明（不读通知权限；sheet 由根视图的 presenter 显示）。
            router.forcedRootScreen = .main
            await environment.prepareWeatherDemo(.demoDefault)
            router.openSettings(.weather)
            try? await Task.sleep(for: .milliseconds(800))
            environment.weatherReminderConsent.presentExplanationForDemo(.precipitation)
        case .iCloudSync(let state)?:
            // 设好假同步传输的状态，切到设置标签并推入“iCloud 同步”（页面出现时关着的会查一次账户）。
            router.forcedRootScreen = .main
            await environment.prepareICloudSyncDemo(state)
            router.openSettings(.iCloudSync)
        case .dailyRecommendations?:
            // 假数据；示例信号、曲库取歌 / 订阅状态的模拟与删缓存由 HomeView 做完（`prepareDailyRecommendationsDemo(_:)`）
            // 再推入每日推荐页，页面第一次 `load()` 就按它们生成。
            router.forcedRootScreen = .main
            environment.useMockData = true
            router.selectedTab = .home
        case .personalizationInvite?:
            // 跳过首启（不写偏好）、假数据，停在首页；邀请由主界面的 `personalizationInvitePresenter()` 按启动参数强制弹出
            // （不看、也不改偏好里的 `hasShownPersonalizationInvite`；点了按钮才照常写入）。
            router.forcedRootScreen = .main
            environment.useMockData = true
            router.selectedTab = .home
        case let .naturalSelection(_, weather)?:
            // 假数据 + 模拟模型；面板由 SearchView 在切到搜索标签后读取启动参数打开（review 时自动生成）。
            // `weather`：先换成模拟天气（白天小雨，体感 13° 即气温 14°，测试城市）并刷新完再切标签，生成时读到的就是这份天气。
            router.forcedRootScreen = .main
            environment.useMockData = true
            environment.useMockNaturalSelection = true
            if weather { await environment.prepareWeatherDemo(.demoDefault, apparentTemperature: 13) }
            router.selectedTab = .search
        case let .theme(screen)?:
            // 主题不是标签：切到设置标签，主题中心（及预览 / App 图标页）由设置根视图的 `.pendingSettingsRoute()` 推入。
            router.forcedRootScreen = .main
            router.openSettings(screen.settingsRoute)
            if case let .importReview(path) = screen {
                // 为了看到检查结果，模拟 Pro；导入面板是根视图的全局 sheet。
                environment.entitlements.simulatedPro = true
                await themeImport.beginImport(from: URL(filePath: path))
            }
        case nil:
            break
        }
    }
    #endif
}
