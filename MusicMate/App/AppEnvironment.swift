import Foundation
import MusicMateCore
import Observation

/// App 级依赖容器：在 `MusicMateApp` 里创建一次，用 `.environment(_:)` 注入视图树（各服务也单独注入）。
///
/// 单元测试下（`isRunningUnitTests`）不请求授权、不刷新订阅、不恢复播放、不访问 StoreKit。
@MainActor
@Observable
final class AppEnvironment {
    let store: JSONFileStore
    let log: AppLog
    let auth: MusicAuthService
    /// 视图层取数据的唯一入口。DEBUG_PANEL 下可切换为假数据（`useMockData`）。
    private(set) var repository: any MusicRepository
    /// 把 `TrackItem` 解析成可播放的 MusicKit `Song`（播放器用）。始终是实时实现：假数据没有可播放的 Song。
    let itemResolver: any MusicKitItemResolving
    /// 唯一的播放状态源。整个进程只有这一个，切换假数据时只换它内部的引擎（`replaceEngine`）。
    let player: PlayerCoordinator
    /// 收听日志采集（默认关闭）：接收 `player.onPlaybackActivity`，开启后把会话写入本机的 `ListeningLogStore`。
    /// 日志目录不可用时 `isAvailable == false`（不记录）。整个进程只有这一个。
    let listening: ListeningRecorder
    /// 外观（主题、外观策略、图标设置）。整个进程只有这一个；它不碰播放器，切换主题不会影响播放。
    let themes: ThemeStore

    /// Pro 权益（StoreKit 2）。整个进程只有这一个；只供自有增值功能的门控使用，播放链路不得引用。
    let entitlements: EntitlementStore
    /// App 图标（预置图标切换、图标跟随主题）。整个进程只有这一个；创建时接管 `themes.onThemeApplied`。
    let icons: AppIconManager
    /// 已导入主题的本地库（Core，Application Support 下的默认目录）。目录不可用时为 nil：内置主题照常可用，导入入口显示不可用。
    let themeLibrary: ThemeLibrary?
    /// 主题包导入流程与已导入主题的管理（重命名、删除），也处理从其他 App 打开的 `.mtheme`。整个进程只有这一个。
    let themeImport: ThemeImportCoordinator
    /// 导航状态（根界面、选中标签、完整播放器、订阅页、全局提示）。整个进程只有这一个。
    let router: AppRouter
    /// 资料库写入的唯一入口（1.1）：授权检查、串行、分批、节流、网络重试，只写本 App 创建的歌单。整个进程只有这一个。
    let playlistGateway: PlaylistWriteGateway
    /// 规则歌单同步（准备 → 二次确认 → 执行），经 `playlistGateway` 写入；同步分支见 `smartSync.branchPolicy`。整个进程只有这一个。
    let smartSync: SmartPlaylistSyncService
    /// 智能歌单规则（Core `SmartRuleStore`，存本机，开启 iCloud 同步时同步；规则界面在 `Features/SmartRules/`）。
    let smartRules: SmartRuleStore
    /// 规则求值用的资料库快照（分页拉取全部歌曲、内存缓存）。整个进程只有这一个。
    let librarySnapshot: LibrarySnapshotProvider
    /// 自然语言选曲（1.2 FR-REC-04，服务层）：端上模型把描述转成可审核的条件与搜索词，搜索与播放由用户触发。
    /// 流派候选只取 `librarySnapshot` 已有的缓存。DEBUG_PANEL 下可换模拟模型（`useMockNaturalSelection`）。整个进程只有这一个。
    let naturalSelection: NaturalSelectionService
    /// 天气（1.4 FR-WX-01，`Services/Weather/`）：位置设置、取天气（缓存与请求计数）、当前情境、来源标识。
    /// DEBUG_PANEL 下可换模拟实现（`useMockWeather`）。整个进程只有这一个。
    let weather: WeatherStore
    /// 情境播放的实时活动（1.4 FR-WX-15，`Services/Weather/WeatherSceneLiveActivityController.swift`）：情境流播放时在锁屏与
    /// 灵动岛显示情境名、温度与正在播放的歌（设置开关默认关）。`start()` 之后才跟踪、才碰 ActivityKit（单测宿主里不跑）。
    @ObservationIgnored private(set) lazy var weatherLiveActivity: WeatherSceneLiveActivityController =
        WeatherSceneLiveActivityController(client: ActivityKitWeatherSceneActivityClient(), log: log) {
            [player = self.player, weather = self.weather] in
            WeatherSceneLiveActivityController.Source(
                isEnabled: weather.settings.sceneLiveActivityEnabled,
                scene: player.currentStream?.scene,
                songTitle: player.nowPlaying?.title,
                artistName: player.nowPlaying?.artistName,
                temperatureCelsius: weather.current?.temperature
            )
        }
    /// 本地天气提醒（1.4 FR-WX-08，`Services/Weather/WeatherReminderScheduler.swift`）：通知权限、按预报排本地通知、已发记录、
    /// 后台刷新、通知上的“播放”。整个进程只有这一个。
    let weatherReminders: WeatherReminderScheduler
    /// 打开天气提醒前的同意流程与首页天气卡片的一次性邀请（`WeatherReminderConsentModel`；说明 sheet 由根视图显示）。
    let weatherReminderConsent: WeatherReminderConsentModel
    /// 把天气发布给小组件（1.4 FR-WX-13，`Services/Weather/WeatherWidgetPublisher.swift`）：天气变了写 App Group 容器、
    /// 内容变了刷新小组件。单测宿主里不取容器，什么都不写。
    @ObservationIgnored private(set) lazy var weatherWidgets: WeatherWidgetPublisher = WeatherWidgetPublisher(
        containerURL: Self.isRunningUnitTests ? nil : AppGroup.current?.containerURL(),
        log: log
    )
    /// musicmate:// 深链（小组件点按，`App/DeepLinkHandler.swift`）：`start()` 读完授权后才处理，之前收到的先存着。
    let deepLinks = DeepLinkHandler()
    /// 本机歌单与快速收藏（存本机，开启 iCloud 同步时同步；不写入 Apple Music 资料库）。整个进程只有这一个。
    let localPlaylists: LocalPlaylistStore
    /// 听歌识曲（ShazamKit，用麦克风识别周围在放的音乐）。整个进程只有这一个。
    let recognition: MusicRecognitionService
    /// “猜你喜欢 / 每日推荐”的本机信号设置（“记录搜索与识曲记录”，默认关闭）。整个进程只有这一个。
    let personalization: PersonalizationSettings
    /// 搜索记录（只在 `personalization.recommendationSignalsEnabled` 开启时写入，存本机，开启 iCloud 同步时同步）。整个进程只有这一个。
    let searchHistory: SearchHistoryStore
    /// 识曲记录（同上）。整个进程只有这一个。
    let recognitionHistory: RecognitionHistoryStore
    /// 听歌识曲侧边气泡的位置（贴哪一边 + 竖直比例，只存本机 JSON）。整个进程只有这一个。
    let recognitionBubble: MusicRecognitionBubbleSettings
    /// iCloud 同步（FR-SYNC-01，默认关闭）。各 store 的适配器在这里登记；传输在真机上是 CloudKit（`CloudKitSyncTransport`），
    /// 模拟器调试包是内存里的 Mock，其余模拟器构建是“不可用”的占位（模拟器构建不签名，没有 iCloud entitlement）。
    let sync: SyncCoordinator
    #if DEBUG_PANEL
    /// 模拟器调试包里的假同步传输（调试面板“模拟 iCloud 账户”、截图钩子 `icloudSync` 改它的账户状态）；真机构建为 nil。
    @ObservationIgnored private(set) var mockSyncTransport: MockSyncTransport?
    #endif
    /// 汇总收听日志、本机歌单、搜索 / 识曲记录与资料库快照（`collect()`；变化看 `changeToken`），按两个开关取舍。
    /// 第一次用到时创建：资料库来源要读当时的授权与数据仓库（切换假数据后跟着换）。整个进程只有这一个。
    @ObservationIgnored private(set) lazy var signalsCollector: PreferenceSignalsCollector = PreferenceSignalsCollector(
        listening: self.listening,
        personalization: self.personalization,
        searchHistory: self.searchHistory,
        recognitionHistory: self.recognitionHistory,
        localPlaylists: self.localPlaylists,
        library: { [weak self] in
            guard let self, self.auth.isAuthorized else { return [] }
            return await self.librarySnapshot.load(from: self.repository)?.ruleTracks ?? []
        }
    )

    @ObservationIgnored private let liveRepository: MusicKitRepository
    @ObservationIgnored private let liveSelectionGenerator: FoundationModelsSelectionGenerator
    @ObservationIgnored private let liveWeatherProvider: WeatherKitWeatherProvider
    @ObservationIgnored private let liveWriteClient: LiveLibraryWriteClient
    @ObservationIgnored private var hasStarted = false

    /// 是否在单元测试宿主里运行。
    nonisolated static let isRunningUnitTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil

    init(
        store: JSONFileStore,
        log: AppLog,
        auth: MusicAuthService,
        liveRepository: MusicKitRepository,
        storeClient: any StoreClient = StoreKitClient(),
        iconSetter: any IconSetter = LiveIconSetter(),
        themeLibrary: ThemeLibrary? = nil,
        listeningLog: ListeningLogStore? = nil
    ) {
        self.store = store
        self.log = log
        self.auth = auth
        self.router = AppRouter(store: store, log: log)
        self.liveRepository = liveRepository
        self.repository = liveRepository
        self.itemResolver = liveRepository
        let liveWriteClient = LiveLibraryWriteClient(resolver: liveRepository)
        let syncBranch = SyncBranchPolicy(store: store, log: log)
        let playlistGateway = PlaylistWriteGateway(
            client: liveWriteClient,
            playlists: AppCreatedPlaylistStore(fileStore: store),
            branchPolicy: syncBranch,
            log: log,
            isAuthorized: { [weak auth] in auth?.isAuthorized ?? false }
        )
        self.liveWriteClient = liveWriteClient
        self.playlistGateway = playlistGateway
        let syncRecords = PlaylistSyncRecordStore(fileStore: store)
        let smartSync = SmartPlaylistSyncService(
            gateway: playlistGateway,
            records: syncRecords,
            branchPolicy: syncBranch,
            log: log
        )
        self.smartSync = smartSync
        let smartRules = SmartRuleStore(fileStore: store)
        self.smartRules = smartRules
        let localPlaylists = LocalPlaylistStore(store: store, log: log)
        self.localPlaylists = localPlaylists
        // FR-SYNC-01 的传输：模拟器构建不签名、没有 iCloud entitlement（一创建 CKContainer 就崩），调试包用内存里的 Mock；
        // 真机 Info.plist 配了容器标识（MMCloudKitContainerIdentifier）就用 CloudKit。
        #if targetEnvironment(simulator)
        #if DEBUG_PANEL
        let mockSyncTransport = MockSyncTransport(cloud: MockCloud())
        self.mockSyncTransport = mockSyncTransport
        let syncTransport: any SyncTransport = mockSyncTransport
        #else
        let syncTransport: any SyncTransport = UnavailableSyncTransport()
        #endif
        #else
        let syncTransport: any SyncTransport = CloudKitSyncTransport.isConfigured
            ? CloudKitSyncTransport(store: store, log: log)
            : UnavailableSyncTransport()
        #endif
        let sync = SyncCoordinator(store: store, transport: syncTransport, log: log)
        self.sync = sync
        let personalization = PersonalizationSettings(store: store, log: log)
        self.personalization = personalization
        let recordsSignals: @MainActor () -> Bool = { [weak personalization] in
            personalization?.recommendationSignalsEnabled ?? false
        }
        let searchHistory = SearchHistoryStore(store: store, log: log, isEnabled: recordsSignals)
        self.searchHistory = searchHistory
        let recognitionHistory = RecognitionHistoryStore(store: store, log: log, isEnabled: recordsSignals)
        self.recognitionHistory = recognitionHistory
        self.recognitionBubble = MusicRecognitionBubbleSettings(store: store, log: log)
        // 识别成功写进识曲记录（开关关闭时 `record` 什么也不做）。
        self.recognition = MusicRecognitionService(recognizer: ShazamMusicRecognizer(), log: log) { [weak recognitionHistory] song in
            recognitionHistory?.record(song)
        }
        let librarySnapshot = LibrarySnapshotProvider()
        self.librarySnapshot = librarySnapshot
        // 本机歌单接入 iCloud 同步：别的设备来的条目按本机资料库快照对应（R16），只用已有的缓存；
        // 还没读过资料库或读得不全（超过上限被截断）时先当作都能播放。
        sync.register(LocalPlaylistSyncAdapter(store: localPlaylists, libraryRefs: { [weak librarySnapshot] in
            guard let snapshot = librarySnapshot?.snapshot, !snapshot.isTruncated else { return nil }
            return snapshot.items.map(\.ref)
        }))
        // 智能歌单规则与“同步到 Apple Music 的记录”：规则在别的设备上删除时，照本机删除规则的做法清掉它的同步记录。
        sync.register(SmartRuleSyncAdapter(store: smartRules, removeSyncRecords: { [weak smartSync] ruleID in
            _ = smartSync?.removeSyncRecords(forRule: ruleID)
        }))
        sync.register(PlaylistSyncRecordSyncAdapter(store: syncRecords))
        // 搜索与识曲记录：只追加、按记录去重，清除在所有设备生效；写回不看“记录搜索与识曲记录”开关。
        sync.register(HistorySyncAdapter(store: searchHistory, recordID: .searchHistory))
        sync.register(HistorySyncAdapter(store: recognitionHistory, recordID: .recognitionHistory))
        let liveSelectionGenerator = FoundationModelsSelectionGenerator()
        self.liveSelectionGenerator = liveSelectionGenerator
        let liveWeatherProvider = WeatherKitWeatherProvider()
        self.liveWeatherProvider = liveWeatherProvider
        // 单测宿主里不发天气请求（状态只来自本地缓存），也就不会定位或弹定位授权框（CLLocationManager 第一次定位时才创建）。
        let weather = WeatherStore(
            provider: liveWeatherProvider,
            store: store,
            log: log,
            coordinateSource: CurrentLocationCoordinateSource(client: CoreLocationClient(), log: log),
            allowsRequests: !Self.isRunningUnitTests
        )
        self.weather = weather
        // 流派候选只用已有的缓存快照（按出现次数从多到少），不为此触发拉取。
        // 描述里有天气说法时才读当前天气（FR-WX-06）：是用户自己提到的，不看“推荐参考天气”开关。
        self.naturalSelection = NaturalSelectionService(
            generator: liveSelectionGenerator,
            log: log,
            genreSource: { [weak librarySnapshot] in librarySnapshot?.snapshot?.genresByCount ?? [] },
            weatherSource: { [weak weather] in
                guard let weather else { return .unavailable }
                return NaturalSelectionWeatherStatus(weather)
            }
        )
        // 单测宿主里不碰通知中心与后台任务。
        let weatherReminders = WeatherReminderScheduler(
            weather: weather,
            center: LiveWeatherNotificationCenter(),
            backgroundRefresh: LiveWeatherBackgroundRefresh(log: log),
            store: store,
            log: log,
            allowsSystemRequests: !Self.isRunningUnitTests
        )
        self.weatherReminders = weatherReminders
        // 单测宿主里不显示首页邀请。
        self.weatherReminderConsent = WeatherReminderConsentModel(
            weather: weather,
            scheduler: weatherReminders,
            store: store,
            log: log,
            suppressesHomeInvite: Self.isRunningUnitTests
        )
        self.player = PlayerCoordinator(
            engine: Self.makePlaybackEngine(useMockData: false, resolver: liveRepository, log: log),
            repository: liveRepository,
            auth: auth,
            store: store,
            log: log
        )
        // 收听日志的每条记录附加开始时刻的天气（FR-WX-10）：只取情境、昼夜、温度带，没有天气时不带。
        let listening = ListeningRecorder(
            logStore: listeningLog, store: store, log: log,
            weatherAt: { [weak weather] date in weather?.listeningWeather(at: date) }
        )
        self.listening = listening
        // 收听日志（含天气字段）：每月一条记录 + 全局清除时间；清除在所有设备生效，本机修剪不算删除。
        sync.register(ListeningSyncAdapter(recorder: listening, fileStore: store))
        // “猜你喜欢”与天气情境连续播放的跨会话记忆：每个作用域一条记录，整条以最后写入为准；清除收听日志写墓碑。
        sync.register(GuessYouLikeMemorySyncAdapter(store: store, log: log))
        let themes = ThemeStore(store: store, log: log)
        // 紧接着同步已导入主题：启动时选中的导入主题靠它恢复（在此之前按默认主题渲染）。
        // 主题库不可用时不同步，保留用户的选择。
        if let themeLibrary {
            ThemeImportCoordinator.registerInstalledThemes(from: themeLibrary, into: themes, log: log)
        }
        let entitlements = EntitlementStore(client: storeClient, store: store, log: log)
        // 备用图标的门控与界面一致（`ProFeature.alternateIcons`）。
        let icons = AppIconManager(themes: themes, setter: iconSetter, log: log) { [weak entitlements] in
            entitlements?.isUnlocked(.alternateIcons) ?? false
        }
        self.themes = themes
        self.entitlements = entitlements
        self.icons = icons
        // 设置（一条记录，按字段 LWW）：个性化两个开关、外观、快速收藏歌单、天气（位置、推荐参考天气、提醒）。首次开启时云端已有的设置胜出；
        // 写回走设置页的同一路径，本机没有或锁定的主题保持原主题。
        sync.register(SettingsSyncAdapter(
            fields: SettingsSyncField.personalization(listening: listening, personalization: personalization)
                + SettingsSyncField.appearance(themes: themes, icons: icons) { [weak entitlements] in entitlements?.isPro ?? false }
                + [SettingsSyncField.favoritesPlaylist(localPlaylists)]
                + SettingsSyncField.weather(weather, reminders: weatherReminders),
            store: store,
            log: log
        ))
        self.themeLibrary = themeLibrary
        self.themeImport = ThemeImportCoordinator(library: themeLibrary, themes: themes, log: log) { [weak entitlements] in
            entitlements?.isUnlocked(.importThemes) ?? false
        }
        // 权益经 StoreKit 核对确定后（首次确定及之后每次变化）：失去 Pro（退款 / 撤销）时把需要 Pro 的当前主题
        // 切回默认并给出提示，当前是备用图标则换回默认图标。启动时显示用的缓存不算确定，不据此回退。
        entitlements.onDeterminedChange = { [weak icons] isPro in
            themes.enforceEntitlement(isPro: isPro)
            icons?.enforceEntitlement(isPro: isPro)
        }
        // 播放活动 → 收听日志（未开启时记录器直接忽略）。
        player.onPlaybackActivity = { [weak listening] activity in
            listening?.handle(activity)
        }
        // 天气通知：“播放” → 该情境的连续播放；点通知本身 → 首页（天气卡片）。
        weatherReminders.onPlay = { [weak self] scene in
            _ = self?.startWeatherSceneStream(scene)
        }
        weatherReminders.onOpen = { [weak router = self.router] in
            router?.showHomeRoot()
        }
        // 天气变了（新天气、变成不可用、位置清空、来源标识）→ 发布给小组件（FR-WX-13）。
        weather.onWeatherChange = { [weak self] in
            self?.weatherDidChange()
        }
    }

    /// 正式运行用的环境。DEBUG_PANEL 且在模拟器上时默认使用假数据。
    static func live() -> AppEnvironment {
        let log = AppLog()
        let environment = AppEnvironment(
            store: makeStore(log: log),
            log: log,
            auth: MusicAuthService(log: log, initialStatus: isRunningUnitTests ? .notDetermined : nil),
            liveRepository: MusicKitRepository(log: log),
            themeLibrary: makeThemeLibrary(log: log),
            listeningLog: makeListeningLogStore(log: log)
        )
        #if DEBUG_PANEL
        if defaultUseMockData {
            environment.useMockData = true
        }
        if defaultUseMockNaturalSelection {
            environment.useMockNaturalSelection = true
        }
        if defaultUseMockWeather {
            environment.useMockWeather = true
        }
        #endif
        log.info(.app, "environment ready")
        return environment
    }

    // MARK: 生命周期

    /// 启动后调用一次（根视图的 `.task`）：恢复上次的播放队列（保持暂停）、读取授权与订阅状态，
    /// 同时开始监听交易更新并核对 Pro 权益、刷新天气（互不等待；天气缓存新鲜时不请求）。
    /// 不会弹授权框，请求授权由引导页等界面调用 `auth.request()`。
    func start() async {
        guard !hasStarted, !Self.isRunningUnitTests else { return }
        hasStarted = true
        log.info(.app, "start")
        player.restoreFromSnapshot()
        icons.syncWithSystem()
        // 情境播放的实时活动（FR-WX-15）：结束上次运行留下的活动，开始跟踪开关、播放与天气。
        weatherLiveActivity.start()
        let entitlements = self.entitlements
        async let entitlementCheck: Void = entitlements.start()
        let weather = self.weather
        async let weatherRefresh: Void = weather.refresh()
        // iCloud 同步（FR-SYNC-01）：开过同步的设备继续（查账户、拉取并推送）；没开时什么也不做。不等它。
        let sync = self.sync
        async let syncResume: Void = sync.resume()
        await auth.refresh()
        // 冷启动时点了天气通知：恢复队列、读完授权之后再处理（开始情境播放 / 打开首页）。
        AppNotificationDelegate.shared.attach(weatherReminders)
        // 冷启动时点了小组件（musicmate:// 深链）：同上，读完授权之后再处理（开始情境播放 / 回首页 / 法律说明）。
        deepLinks.attach(deepLinkActions)
        await weatherRefresh
        // 天气刷新后重排天气提醒（拿到新预报时撤掉不再成立的）。
        await weatherReminders.reschedule()
        // 小组件：天气没变也发布一次，补齐 App Group 里的文件（内容没变时不刷新小组件）。
        weatherDidChange()
        await entitlementCheck
        await syncResume
    }

    /// 回到前台时调用：同步播放器状态（期间锁屏、控制中心可能改过），重新读取授权与订阅状态（用户可能在系统设置里改了授权），
    /// 并刷新天气（与读取授权并行；缓存新鲜时不请求）；开着 iCloud 同步时同时拉取并推送。
    func sceneDidBecomeActive() async {
        // 先清后台标记，同步引擎状态时发出的活动按前台处理。
        listening.sceneDidBecomeActive()
        // 实时活动：记下回到前台（ActivityKit 只能在前台开始活动；start() 之后才重新判断）。
        weatherLiveActivity.sceneDidBecomeActive()
        guard hasStarted, !Self.isRunningUnitTests else { return }
        player.syncWithEngine()
        let weather = self.weather
        async let weatherRefresh: Void = weather.refresh()
        async let syncRefresh: Void = syncOnForeground()
        await auth.refresh()
        await weatherRefresh
        await weatherReminders.reschedule()
        await syncRefresh
    }

    /// 回到前台的 iCloud 同步：开着时拉取并推送（没开时 `syncNow` 什么也不做）；启动时的恢复或别的同步还在进行就不重复。
    private func syncOnForeground() async {
        guard sync.status != .syncing else { return }
        await sync.syncNow()
    }

    /// 天气提醒的后台刷新任务（`MusicMateApp` 的 `.backgroundTask(.appRefresh)`）：不定位刷新天气、重排，再约下一次；之后发布给小组件。
    /// 后台启动时没有界面、不跑 `start()`，这里不依赖它；单测宿主里不做事。
    func handleWeatherBackgroundRefresh() async {
        await weatherReminders.handleBackgroundRefresh()
        // 小组件（FR-WX-13）：有天气时先补取来源标识（法律链接、标识图），发布后等写完再结束后台任务。
        if case .available = weather.state, !Self.isRunningUnitTests {
            await weather.loadAttribution()
        }
        weatherDidChange()
        await weatherWidgets.waitUntilIdle()
    }

    // MARK: 播放

    /// 播放引擎工厂。正式运行用 MusicKit；DEBUG_PANEL 下使用假数据时用假引擎（假数据没有可播放的 MusicKit 条目）。
    /// 引擎持有底层播放器的观察，不要重复创建：创建环境时为 `player` 建一个，切换假数据时换一个。
    func makePlaybackEngine() -> any PlaybackEngine {
        #if DEBUG_PANEL
        let mock = useMockData
        #else
        let mock = false
        #endif
        return Self.makePlaybackEngine(useMockData: mock, resolver: itemResolver, log: log)
    }

    private static func makePlaybackEngine(
        useMockData: Bool,
        resolver: any MusicKitItemResolving,
        log: AppLog
    ) -> any PlaybackEngine {
        #if DEBUG_PANEL
        if useMockData { return MockPlaybackEngine() }
        #endif
        return MusicKitPlaybackEngine(resolver: resolver, log: log)
    }

    // MARK: 内部

    /// 默认目录不可用时退回临时目录（数据可能被系统清理），并记一条错误日志。
    private static func makeStore(log: AppLog) -> JSONFileStore {
        do {
            return JSONFileStore(directory: try JSONFileStore.defaultDirectory())
        } catch {
            log.error(.store, "default store directory unavailable: \(AppLog.code(of: error)); using temporary directory")
            return JSONFileStore(directory: URL.temporaryDirectory.appending(path: "MusicMate/Store", directoryHint: .isDirectory))
        }
    }

    /// 已导入主题库（默认目录）。目录不可用时返回 nil 并记日志：导入功能显示不可用。
    private static func makeThemeLibrary(log: AppLog) -> ThemeLibrary? {
        do {
            return ThemeLibrary(rootDirectory: try ThemeLibrary.defaultRootDirectory(), appVersion: appVersion)
        } catch {
            log.error(.theme, "theme library directory unavailable: \(AppLog.code(of: error))")
            return nil
        }
    }

    /// 收听日志存储（默认目录，首次写入时才创建）。目录不可用时返回 nil 并记错误码：收听日志不可用，不崩溃。
    private static func makeListeningLogStore(log: AppLog) -> ListeningLogStore? {
        do {
            return ListeningLogStore(directory: try ListeningLogStore.defaultDirectory())
        } catch {
            log.error(.listening, "listening log directory unavailable: \(AppLog.code(of: error))")
            return nil
        }
    }

    /// App 版本（主题包的 minAppVersion 与它比较）；读不到时按 1.0.0。
    nonisolated static var appVersion: SemanticVersion {
        let text = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        return text.flatMap { SemanticVersion($0) } ?? SemanticVersion(major: 1, minor: 0, patch: 0)
    }

    // MARK: 调试

    #if DEBUG_PANEL
    @ObservationIgnored private var mockRepository: MockMusicRepository?
    @ObservationIgnored private var mockWriteClient: MockLibraryWriteClient?

    /// 模拟器上默认使用假数据（模拟器没有 Apple Music 账户）。
    static var defaultUseMockData: Bool {
        #if targetEnvironment(simulator)
        true
        #else
        false
        #endif
    }

    /// 是否使用假数据：切换数据仓库，让授权服务模拟"已授权、已订阅"（关闭时恢复真实状态），
    /// 并给播放器换上对应的引擎（停止旧引擎、清空队列），给资料库写入网关换上对应的写入客户端（假数据用内存歌单）。
    var useMockData: Bool {
        get { repository is MockMusicRepository }
        set {
            guard newValue != useMockData else { return }
            if newValue {
                let mock = mockRepository ?? MockMusicRepository()
                mockRepository = mock
                repository = mock
                auth.simulate(.authorizedSubscribed)
                let mockWrites = mockWriteClient ?? MockLibraryWriteClient(writeDelay: .milliseconds(150))
                mockWriteClient = mockWrites
                playlistGateway.replaceClient(mockWrites)
                // 假数据下听歌识曲不用麦克风：等一小会儿后“识别出”假数据里的第一首歌。
                recognition.replaceRecognizer(MockMusicRecognizer { [mock] in
                    let first = try? await mock.librarySongs(LibraryQuery(limit: 1)).items.first
                    return first.map(RecognizedSong.init(track:))
                })
            } else {
                recognition.replaceRecognizer(ShazamMusicRecognizer())
                repository = liveRepository
                auth.simulate(nil)
                playlistGateway.replaceClient(liveWriteClient)
            }
            player.replaceEngine(makePlaybackEngine(), repository: repository)
            log.debug(.debug, "mock data: \(newValue)")
        }
    }

    @ObservationIgnored private var mockSelectionGenerator: MockSelectionGenerator?

    /// 模拟器上自然语言选曲默认用模拟模型（模拟器上的端上模型取决于宿主 Mac 的 Apple 智能，不可靠）。
    static var defaultUseMockNaturalSelection: Bool {
        #if targetEnvironment(simulator)
        true
        #else
        false
        #endif
    }

    /// 自然语言选曲是否使用模拟模型（调试开关“自然语言选曲使用模拟模型”）：只换 `naturalSelection` 的生成器，
    /// 关闭时换回端上模型。与 `useMockData` 互不影响。
    var useMockNaturalSelection: Bool {
        get { naturalSelection.generator is MockSelectionGenerator }
        set {
            guard newValue != useMockNaturalSelection else { return }
            if newValue {
                let mock = mockSelectionGenerator ?? MockSelectionGenerator()
                mockSelectionGenerator = mock
                naturalSelection.replaceGenerator(mock)
            } else {
                naturalSelection.replaceGenerator(liveSelectionGenerator)
            }
            log.debug(.debug, "mock natural selection: \(newValue)")
        }
    }

    /// 模拟模型（打开过模拟开关后才有），调试面板用它模拟不可用。
    var mockNaturalSelectionGenerator: MockSelectionGenerator? { mockSelectionGenerator }

    /// 真实端上模型的可用性（调试面板显示，不受模拟开关影响）。
    var liveNaturalSelectionAvailability: NaturalSelectionAvailability { liveSelectionGenerator.availability }

    @ObservationIgnored private var mockWeatherProvider: MockWeatherProvider?

    /// 模拟器上天气默认用模拟实现（模拟器上的 WeatherKit 取决于签名与网络，结果也不能按需覆盖）。
    static var defaultUseMockWeather: Bool {
        #if targetEnvironment(simulator)
        true
        #else
        false
        #endif
    }

    /// 天气是否使用模拟实现（调试面板 > 天气覆盖）：只换 `weather` 的数据来源（store 实例不变），
    /// 清掉缓存的快照与来源标识；已启动时立即强制刷新。与 `useMockData` 互不影响，不持久化。
    var useMockWeather: Bool {
        get { weather.provider is MockWeatherProvider }
        set {
            guard newValue != useMockWeather else { return }
            if newValue {
                let mock = mockWeatherProvider ?? MockWeatherProvider()
                mockWeatherProvider = mock
                weather.replaceProvider(mock)
            } else {
                weather.replaceProvider(liveWeatherProvider)
            }
            log.debug(.debug, "mock weather: \(newValue)")
            if hasStarted {
                let weather = self.weather
                Task { await weather.refresh(force: true) }
            }
        }
    }

    /// 模拟天气（打开过模拟开关后才有），调试面板用它设置覆盖。
    var mockWeather: MockWeatherProvider? { mockWeatherProvider }

    /// 预览用：假数据、临时目录、不读取真实授权状态。
    static func preview() -> AppEnvironment {
        let log = AppLog()
        let directory = URL.temporaryDirectory.appending(path: "MusicMatePreview/\(UUID().uuidString)", directoryHint: .isDirectory)
        let environment = AppEnvironment(
            store: JSONFileStore(directory: directory),
            log: log,
            auth: MusicAuthService(log: log, initialStatus: .notDetermined),
            liveRepository: MusicKitRepository(log: log),
            themeLibrary: ThemeLibrary(rootDirectory: directory.appending(path: "Themes", directoryHint: .isDirectory), appVersion: appVersion),
            listeningLog: ListeningLogStore(directory: directory.appending(path: "ListeningLog", directoryHint: .isDirectory))
        )
        environment.useMockData = true
        environment.useMockNaturalSelection = true
        environment.useMockWeather = true
        return environment
    }
    #endif
}
