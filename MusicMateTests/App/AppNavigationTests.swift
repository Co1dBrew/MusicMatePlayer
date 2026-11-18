#if DEBUG_PANEL
import Foundation
import MusicMateCore
import Testing
@testable import MusicMate

@MainActor
private func makeTemporaryStore() -> JSONFileStore {
    JSONFileStore(directory: URL.temporaryDirectory.appending(path: "AppNavigationTests/\(UUID().uuidString)", directoryHint: .isDirectory))
}

@MainActor
private func makeAuth(_ state: MusicAuthService.SimulatedState) -> MusicAuthService {
    let auth = MusicAuthService(log: AppLog(), initialStatus: .notDetermined)
    auth.simulate(state)
    return auth
}

// MARK: - AppRouter

@MainActor
struct AppRouterTests {
    @Test func tabNamesAreFixed() {
        // 用户文档列出的四个页面标签，按标签栏顺序；主题不是标签（从设置进）。
        #expect(AppTab.pages.map { $0.title } == ["首页", "搜索", "资料库", "设置"])
        #expect(AppTab.pages.allSatisfy { $0.isPage })
        // 识曲圆钮不是页面，排在最后（标签栏右侧）。
        #expect(AppTab.allCases == AppTab.pages + [.recognize])
        #expect(!AppTab.recognize.isPage)
        #expect(AppTab.recognize.title == "听歌识曲")
        #expect(AppTab.recognize.systemImage == "shazam.logo.fill")
        #expect(!AppTab.recognize.showsMusicDetails)
    }

    @Test func openingThemeCenterSwitchesToSettingsAndQueuesRoute() {
        let router = AppRouter(store: makeTemporaryStore(), log: AppLog())
        router.selectedTab = .library
        router.presentNowPlaying()
        router.openSettings(.themeCenter)

        #expect(router.selectedTab == .settings)
        #expect(!router.isNowPlayingPresented)
        #expect(router.takePendingSettingsRoute() == .themeCenter)
        // 取走即清空。
        #expect(router.takePendingSettingsRoute() == nil)
        #expect(router.pendingSettingsRoute == nil)
    }

    @Test func openingThemePreviewQueuesPreviewRoute() {
        let router = AppRouter(store: makeTemporaryStore(), log: AppLog())
        router.openSettings(.themePreview(themeID: "app.musicmate.noir"))

        #expect(router.selectedTab == .settings)
        #expect(router.takePendingSettingsRoute() == .themePreview(themeID: "app.musicmate.noir"))
        #expect(router.takePendingSettingsRoute() == nil)
    }

    @Test func repeatedSettingsRouteIsANewRequest() throws {
        let router = AppRouter(store: makeTemporaryStore(), log: AppLog())
        router.openSettings(.themeCenter)
        let first = try #require(router.pendingSettingsRoute)
        router.openSettings(.themeCenter)
        // 同一页再打开一次也算新请求（设置根视图的 onChange 能观察到）。
        #expect(router.pendingSettingsRoute?.id != first.id)
        #expect(router.takePendingSettingsRoute() == .themeCenter)
        #expect(router.takePendingSettingsRoute() == nil)
    }

    @Test func firstLaunchShowsOnboarding() {
        let router = AppRouter(store: makeTemporaryStore(), log: AppLog())
        #expect(router.rootScreen == .onboarding)
        #expect(router.selectedTab == .home)
        #expect(!router.isNowPlayingPresented)
        #expect(router.subscriptionOffer == nil)
        #expect(router.notice == nil)
    }

    @Test func completingOnboardingPersistsAndKeepsOtherPreferences() throws {
        let store = makeTemporaryStore()
        var preferences = AppPreferences.default
        preferences.listeningLogEnabled.toggle()
        try store.save(preferences, forKey: .preferences)

        let router = AppRouter(store: store, log: AppLog())
        #expect(router.rootScreen == .onboarding)
        router.completeOnboarding()
        #expect(router.rootScreen == .main)

        let saved = try #require(store.load(AppPreferences.self, forKey: .preferences))
        #expect(saved.hasCompletedOnboarding)
        #expect(saved.listeningLogEnabled == preferences.listeningLogEnabled)
        // 下次启动直接进主界面。
        #expect(AppRouter(store: store, log: AppLog()).rootScreen == .main)
    }

    @Test func forcedRootScreenIsNotPersisted() {
        let store = makeTemporaryStore()
        let router = AppRouter(store: store, log: AppLog())
        router.forcedRootScreen = .main
        #expect(router.rootScreen == .main)
        #expect(AppRouter(store: store, log: AppLog()).rootScreen == .onboarding)
        router.forcedRootScreen = nil
        #expect(router.rootScreen == .onboarding)
    }

    @Test func presentationsCanBeDismissedTogether() {
        let router = AppRouter(store: makeTemporaryStore(), log: AppLog())
        router.presentNowPlaying()
        #expect(router.isNowPlayingPresented)
        router.presentSubscriptionOffer(itemID: "1440857781")
        #expect(router.subscriptionOffer?.itemID == "1440857781")
        #expect(router.subscriptionOffer?.message == .playMusic)

        // 导入主题包开始时收起它们，让导入面板能弹出。
        router.dismissPresentations()
        #expect(!router.isNowPlayingPresented)
        #expect(router.subscriptionOffer == nil)
    }

    @Test func subscriptionOfferLoadFailureClosesAndShowsNotice() {
        let router = AppRouter(store: makeTemporaryStore(), log: AppLog())
        router.presentSubscriptionOffer(message: .join)
        #expect(router.subscriptionOffer?.itemID == nil)
        #expect(router.subscriptionOffer?.message == .join)
        router.subscriptionOfferDidFailToLoad()
        #expect(router.subscriptionOffer == nil)
        #expect(router.notice != nil)
    }

    @Test func dismissingNoticeOnlyClosesTheMatchingOne() throws {
        let router = AppRouter(store: makeTemporaryStore(), log: AppLog())
        router.showNotice("第一条")
        let first = try #require(router.notice)
        router.showNotice("第二条", systemImage: "checkmark")
        router.dismissNotice(id: first.id)
        #expect(router.notice?.message == "第二条")
        router.dismissNotice()
        #expect(router.notice == nil)
    }
}

// MARK: - 首启引导

@MainActor
struct OnboardingFlowTests {
    @Test func grantingAccessFinishes() async {
        let flow = OnboardingFlow()
        #expect(flow.step == .intro)
        // 模拟“未决定”时请求视为用户允许。
        await flow.requestAccess(using: makeAuth(.notDetermined))
        #expect(flow.isFinished)
    }

    @Test func alreadyAuthorizedFinishesImmediately() async {
        let flow = OnboardingFlow()
        await flow.requestAccess(using: makeAuth(.authorizedNotSubscribed))
        #expect(flow.isFinished)
    }

    @Test func denialShowsSettingsStepUntilAccessIsGranted() async {
        let flow = OnboardingFlow()
        await flow.requestAccess(using: makeAuth(.denied))
        #expect(flow.step == .denied)
        #expect(!flow.isFinished)
        flow.authorizationDidChange(.denied)
        #expect(!flow.isFinished)
        // 在系统设置里打开权限后回到前台。
        flow.authorizationDidChange(.authorized)
        #expect(flow.isFinished)
    }

    @Test func restrictionIsShownSeparately() async {
        let flow = OnboardingFlow()
        await flow.requestAccess(using: makeAuth(.denied))
        flow.authorizationDidChange(.restricted)
        #expect(flow.step == .restricted)
        #expect(!flow.isFinished)
    }

    @Test func introIgnoresAuthorizationChanges() {
        let flow = OnboardingFlow()
        flow.authorizationDidChange(.authorized)
        #expect(flow.step == .intro)
        #expect(!flow.isFinished)
    }

    @Test func skippingFinishesWithoutAccess() async {
        let flow = OnboardingFlow()
        await flow.requestAccess(using: makeAuth(.denied))
        flow.skip()
        #expect(flow.isFinished)
    }

    @Test func stepAfterAuthorization() {
        #expect(OnboardingFlow.step(after: .authorized) == nil)
        #expect(OnboardingFlow.step(after: .denied) == .denied)
        #expect(OnboardingFlow.step(after: .restricted) == .restricted)
        #expect(OnboardingFlow.step(after: .notDetermined) == .intro)
    }
}

// MARK: - 音乐权限空态

@MainActor
struct MusicAccessStatusTests {
    private func resolve(
        _ authorization: MusicAuthService.Authorization,
        _ subscription: MusicAuthService.Subscription,
        _ requirement: MusicAccessRequirement
    ) -> MusicAccessStatus {
        MusicAccessStatus.resolve(authorization: authorization, subscription: subscription, requirement: requirement)
    }

    @Test func missingAuthorizationBlocksContent() {
        for requirement in [MusicAccessRequirement.library, .catalog] {
            #expect(resolve(.notDetermined, .unknown, requirement) == .notDetermined)
            #expect(resolve(.denied, .unknown, requirement) == .denied)
            #expect(resolve(.restricted, .unknown, requirement) == .restricted)
        }
        #expect(MusicAccessStatus.notDetermined.blocksContent)
        #expect(MusicAccessStatus.denied.blocksContent)
        #expect(MusicAccessStatus.restricted.blocksContent)
        #expect(!MusicAccessStatus.ready.blocksContent)
        #expect(!MusicAccessStatus.subscriptionRequired(canSubscribe: true).blocksContent)
    }

    @Test func subscriptionOnlyMattersForCatalogContent() {
        #expect(resolve(.authorized, .notSubscribed(canBecomeSubscriber: true), .library) == .ready)
        #expect(resolve(.authorized, .notSubscribed(canBecomeSubscriber: true), .catalog) == .subscriptionRequired(canSubscribe: true))
        #expect(resolve(.authorized, .notSubscribed(canBecomeSubscriber: false), .catalog) == .subscriptionRequired(canSubscribe: false))
        #expect(resolve(.authorized, .active(hasCloudLibraryEnabled: true), .catalog) == .ready)
        // 订阅状态未知（刚启动）或读取失败时不打扰。
        #expect(resolve(.authorized, .unknown, .catalog) == .ready)
        #expect(resolve(.authorized, .unavailable, .catalog) == .ready)
    }

    @Test func revokedAuthorizationSwitchesToSettingsState() {
        // E2E-10：回到前台刷新后授权变为 denied → 空态给出“去设置”。
        let auth = makeAuth(.authorizedSubscribed)
        #expect(resolve(auth.authorization, auth.subscription, .library) == .ready)
        auth.simulate(.denied)
        #expect(resolve(auth.authorization, auth.subscription, .library) == .denied)
        #expect(resolve(auth.authorization, auth.subscription, .catalog) == .denied)
    }
}

// MARK: - 迷你播放条

@MainActor
struct MiniPlayerBarStateTests {
    private func sampleTracks(_ count: Int) -> [TrackItem] {
        Array(MockMusicRepository(latency: .zero).data.librarySongs.filter { $0.isPlayable }.prefix(count))
    }

    @Test func hiddenWithoutCurrentTrack() {
        #expect(MiniPlayerBarState(nowPlaying: nil, status: .idle, queueCount: 0, currentIndex: nil, repeatMode: .off) == nil)
    }

    @Test func playPauseFollowsStatus() throws {
        let track = try #require(sampleTracks(1).first)
        func state(_ status: PlayerStatus) -> MiniPlayerBarState? {
            MiniPlayerBarState(nowPlaying: track, status: status, queueCount: 3, currentIndex: 0, repeatMode: .off)
        }
        let paused = try #require(state(.paused))
        #expect(!paused.isPlaying)
        #expect(paused.playPauseTitle == "播放")
        #expect(paused.playPauseSystemImage == "play.fill")
        let playing = try #require(state(.playing))
        #expect(playing.isPlaying)
        #expect(playing.playPauseTitle == "暂停")
        #expect(try #require(state(.loading)).isPlaying)
        #expect(try #require(state(.interrupted)).isPlaying == false)
        #expect(try #require(state(.failed(.network))).isPlaying == false)
    }

    @Test func nextFollowsQueuePositionAndRepeat() throws {
        let track = try #require(sampleTracks(1).first)
        func canSkip(index: Int, count: Int, repeatMode: RepeatMode) -> Bool? {
            MiniPlayerBarState(nowPlaying: track, status: .paused, queueCount: count, currentIndex: index, repeatMode: repeatMode)?.canSkipToNext
        }
        #expect(canSkip(index: 1, count: 3, repeatMode: .off) == true)
        #expect(canSkip(index: 2, count: 3, repeatMode: .off) == false)
        #expect(canSkip(index: 2, count: 3, repeatMode: .all) == true)
        #expect(canSkip(index: 0, count: 1, repeatMode: .off) == false)
    }

    @Test func queuedButNotStartedShowsPausedBar() async throws {
        // 有队列但没开播（冷启动恢复、加入队列）时显示当前曲目且为暂停，不会自动开播。
        let repository = MockMusicRepository(latency: .zero)
        let player = PlayerCoordinator(
            engine: MockPlaybackEngine(autoAdvance: false),
            repository: repository,
            auth: makeAuth(.authorizedSubscribed),
            store: makeTemporaryStore(),
            log: AppLog(),
            scheduler: ManualPlayerScheduler()
        )
        #expect(MiniPlayerBarState(player: player) == nil)

        let tracks = Array(repository.data.librarySongs.filter { $0.isPlayable }.prefix(3))
        await player.addToQueue(tracks)
        let state = try #require(MiniPlayerBarState(player: player))
        #expect(tracks.map { $0.id }.contains(state.track.id))
        #expect(!state.isPlaying)
        #expect(!player.status.isPlaying)
    }
}

// MARK: - 截图钩子

@MainActor
struct AppDemoScreenTests {
    @Test func parsesAppAndThemeValues() {
        #expect(AppDemoScreen.parse("main") == .main)
        #expect(AppDemoScreen.parse("onboarding") == .onboarding)
        #expect(AppDemoScreen.parse("listeningLog") == .listeningLog)
        #expect(AppDemoScreen.parse("listeningLogList") == .listeningLogList)
        #expect(AppDemoScreen.parse("icloudSync") == .iCloudSync(.off))
        #expect(AppDemoScreen.parse("icloudSync:on") == .iCloudSync(.on))
        #expect(AppDemoScreen.parse("icloudSync:unavailable") == .iCloudSync(.unavailable))
        #expect(AppDemoScreen.parse("stationNowPlaying") == .stationNowPlaying)
        #expect(AppDemoScreen.fromLaunchArguments(["MusicMate", "-MMDemoScreen", "stationNowPlaying"]) == .stationNowPlaying)
        #expect(AppDemoScreen.parse("stationNowPlaying:vinyl") == nil)
        #expect(AppDemoScreen.parse("themeCenter") == .theme(.themeCenter))
        #expect(AppDemoScreen.parse("themePreview:app.musicmate.noir") == .theme(.themePreview(themeID: "app.musicmate.noir")))
        #expect(AppDemoScreen.parse("iconPicker") == .theme(.iconPicker))
        #expect(AppDemoScreen.parse("importReview:/tmp/a.mtheme") == .theme(.importReview(path: "/tmp/a.mtheme")))
        #expect(AppDemoScreen.parse("unknown") == nil)
        #expect(AppDemoScreen.fromLaunchArguments(["MusicMate", "-MMDemoScreen", "main"]) == .main)
        #expect(AppDemoScreen.fromLaunchArguments(["MusicMate"]) == nil)
    }

    @Test func themeScreensOpenThroughSettings() {
        // 主题不是标签：截图钩子都经设置导航栈推入，与“设置 > 外观 > 主题 / App 图标”同一目的地。
        #expect(ThemeDemoScreen.themeCenter.settingsRoute == .themeCenter)
        #expect(ThemeDemoScreen.themePreview(themeID: "app.musicmate.noir").settingsRoute == .themePreview(themeID: "app.musicmate.noir"))
        #expect(ThemeDemoScreen.iconPicker.settingsRoute == .appIcon)
        #expect(ThemeDemoScreen.importReview(path: "/tmp/a.mtheme").settingsRoute == .themeCenter)
    }

    @Test func parsesDailyRecommendationsValues() {
        #expect(AppDemoScreen.parse("dailyRecommendations") == .dailyRecommendations(.normal))
        #expect(AppDemoScreen.parse("dailyRecommendations:offline") == .dailyRecommendations(.offline))
        #expect(AppDemoScreen.parse("dailyRecommendations:notSubscribed") == .dailyRecommendations(.notSubscribed))
        #expect(
            AppDemoScreen.parse("dailyRecommendations:weather:light-rain:cloudy")
                == .dailyRecommendations(.normal, weather: .init(category: .lightRain, afternoonCategory: .cloudy))
        )
        #expect(
            AppDemoScreen.parse("dailyRecommendations:weather:light-rain")
                == .dailyRecommendations(.normal, weather: .init(category: .lightRain, afternoonCategory: nil))
        )
        #expect(AppDemoScreen.parse("dailyRecommendations:weather:") == nil)
        #expect(AppDemoScreen.parse("dailyRecommendations:weather:rainy") == nil)
        #expect(AppDemoScreen.parse("dailyRecommendations:weather:light-rain:cloudy:clear") == nil)
        #expect(
            AppDemoScreen.fromLaunchArguments(["MusicMate", "-MMDemoScreen", "dailyRecommendations:offline"])
                == .dailyRecommendations(.offline)
        )
        #expect(AppDemoScreen.parse("dailyRecommendations:failed") == nil)
        #expect(AppDemoScreen.parse("dailyRecommendations:") == nil)
        #expect(AppDemoScreen.parse("dailyRecommendationsX") == nil)
    }

    @Test func dailyRecommendationsModesSetCatalogAndSubscriptionSimulation() {
        #expect(DailyRecommendationsDemoMode.normal.catalogMode == .normal)
        #expect(DailyRecommendationsDemoMode.offline.catalogMode == .failing(.network))
        #expect(DailyRecommendationsDemoMode.notSubscribed.catalogMode == .normal)
        #expect(DailyRecommendationsDemoMode.notSubscribed.simulatesNotSubscribed)
        #expect(!DailyRecommendationsDemoMode.offline.simulatesNotSubscribed)
    }
}
#endif
