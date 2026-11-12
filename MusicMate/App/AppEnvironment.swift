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

    // TODO(themes): let themes: ThemeStore
    // TODO(entitlements): let entitlements: EntitlementStore
    // TODO(icons): let icons: AppIconManager

    @ObservationIgnored private let liveRepository: MusicKitRepository
    @ObservationIgnored private var hasStarted = false

    /// 是否在单元测试宿主里运行。
    nonisolated static let isRunningUnitTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil

    init(store: JSONFileStore, log: AppLog, auth: MusicAuthService, liveRepository: MusicKitRepository) {
        self.store = store
        self.log = log
        self.auth = auth
        self.liveRepository = liveRepository
        self.repository = liveRepository
        self.itemResolver = liveRepository
        self.player = PlayerCoordinator(
            engine: Self.makePlaybackEngine(useMockData: false, resolver: liveRepository, log: log),
            repository: liveRepository,
            auth: auth,
            store: store,
            log: log
        )
    }

    /// 正式运行用的环境。DEBUG_PANEL 且在模拟器上时默认使用假数据。
    static func live() -> AppEnvironment {
        let log = AppLog()
        let environment = AppEnvironment(
            store: makeStore(log: log),
            log: log,
            auth: MusicAuthService(log: log, initialStatus: isRunningUnitTests ? .notDetermined : nil),
            liveRepository: MusicKitRepository(log: log)
        )
        #if DEBUG_PANEL
        if defaultUseMockData {
            environment.useMockData = true
        }
        #endif
        log.info(.app, "environment ready")
        return environment
    }

    // MARK: 生命周期

    /// 启动后调用一次（根视图的 `.task`）：恢复上次的播放队列（保持暂停）、读取授权与订阅状态。
    /// 不会弹授权框，请求授权由引导页等界面调用 `auth.request()`。
    func start() async {
        guard !hasStarted, !Self.isRunningUnitTests else { return }
        hasStarted = true
        log.info(.app, "start")
        player.restoreFromSnapshot()
        await auth.refresh()
    }

    /// 回到前台时调用：同步播放器状态（期间锁屏、控制中心可能改过），重新读取授权与订阅状态（用户可能在系统设置里改了授权）。
    func sceneDidBecomeActive() async {
        guard hasStarted, !Self.isRunningUnitTests else { return }
        player.syncWithEngine()
        await auth.refresh()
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

    // MARK: 调试

    #if DEBUG_PANEL
    @ObservationIgnored private var mockRepository: MockMusicRepository?

    /// 模拟器上默认使用假数据（模拟器没有 Apple Music 账户）。
    static var defaultUseMockData: Bool {
        #if targetEnvironment(simulator)
        true
        #else
        false
        #endif
    }

    /// 是否使用假数据：切换数据仓库，让授权服务模拟"已授权、已订阅"（关闭时恢复真实状态），
    /// 并给播放器换上对应的引擎（停止旧引擎、清空队列）。
    var useMockData: Bool {
        get { repository is MockMusicRepository }
        set {
            guard newValue != useMockData else { return }
            if newValue {
                let mock = mockRepository ?? MockMusicRepository()
                mockRepository = mock
                repository = mock
                auth.simulate(.authorizedSubscribed)
            } else {
                repository = liveRepository
                auth.simulate(nil)
            }
            player.replaceEngine(makePlaybackEngine(), repository: repository)
            log.debug(.debug, "mock data: \(newValue)")
        }
    }

    /// 预览用：假数据、临时目录、不读取真实授权状态。
    static func preview() -> AppEnvironment {
        let log = AppLog()
        let directory = URL.temporaryDirectory.appending(path: "MusicMatePreview/\(UUID().uuidString)", directoryHint: .isDirectory)
        let environment = AppEnvironment(
            store: JSONFileStore(directory: directory),
            log: log,
            auth: MusicAuthService(log: log, initialStatus: .notDetermined),
            liveRepository: MusicKitRepository(log: log)
        )
        environment.useMockData = true
        return environment
    }
    #endif
}
