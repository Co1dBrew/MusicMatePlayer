import Foundation
import MusicKit
import Observation
import Synchronization
import Testing
@testable import MusicMate

/// 只用固定的初始状态与 DEBUG_PANEL 模拟，不读取真实授权、不弹授权框。
@MainActor
struct MusicAuthServiceTests {
    private let log = AppLog(capacity: 50, subsystem: "MusicMateTests")

    @Test func statusMappings() {
        #expect(MusicAuthService.authorization(from: .notDetermined) == .notDetermined)
        #expect(MusicAuthService.authorization(from: .denied) == .denied)
        #expect(MusicAuthService.authorization(from: .restricted) == .restricted)
        #expect(MusicAuthService.authorization(from: .authorized) == .authorized)

        #expect(MusicAuthService.subscription(canPlayCatalogContent: true, canBecomeSubscriber: false, hasCloudLibraryEnabled: true)
            == .active(hasCloudLibraryEnabled: true))
        #expect(MusicAuthService.subscription(canPlayCatalogContent: true, canBecomeSubscriber: true, hasCloudLibraryEnabled: false)
            == .active(hasCloudLibraryEnabled: false))
        #expect(MusicAuthService.subscription(canPlayCatalogContent: false, canBecomeSubscriber: true, hasCloudLibraryEnabled: true)
            == .notSubscribed(canBecomeSubscriber: true))
        #expect(MusicAuthService.subscription(canPlayCatalogContent: false, canBecomeSubscriber: false, hasCloudLibraryEnabled: false)
            == .notSubscribed(canBecomeSubscriber: false))
    }

    @Test func initialStatusStartsWithUnknownSubscription() {
        let auth = MusicAuthService(log: log, initialStatus: .denied)
        #expect(auth.authorization == .denied)
        #expect(auth.subscription == .unknown)
        #expect(!auth.isAuthorized)
        #expect(!auth.canPlayCatalogContent)
        #expect(!auth.canBecomeSubscriber)
    }

    #if DEBUG_PANEL
    @Test func simulationDrivesDerivedState() async {
        let auth = MusicAuthService(log: log, initialStatus: .notDetermined)
        #expect(auth.simulatedState == nil)

        auth.simulate(.authorizedNotSubscribed)
        #expect(auth.authorization == .authorized)
        #expect(auth.subscription == .notSubscribed(canBecomeSubscriber: true))
        #expect(auth.canBecomeSubscriber && !auth.canPlayCatalogContent)
        #expect(auth.isConfirmedNotSubscribed)

        // 订阅读取失败（如离线）：已授权但订阅未确定，不算“没有订阅”。
        auth.simulate(.authorizedSubscriptionUnavailable)
        #expect(auth.authorization == .authorized && auth.subscription == .unavailable)
        #expect(!auth.canPlayCatalogContent && !auth.canBecomeSubscriber && !auth.isConfirmedNotSubscribed)

        auth.simulate(.denied)
        #expect(auth.authorization == .denied && auth.subscription == .unknown)
        #expect(!auth.isAuthorized && !auth.canBecomeSubscriber)
        // 模拟期间请求授权不访问系统：已拒绝时直接返回。
        #expect(await auth.request() == .denied)

        auth.simulate(.authorizedSubscribed)
        #expect(auth.subscription == .active(hasCloudLibraryEnabled: true))
        #expect(auth.canPlayCatalogContent && !auth.canBecomeSubscriber)

        // 模拟"未决定"时请求授权：视为用户允许，进入"已授权、已订阅"。
        auth.simulate(.notDetermined)
        #expect(auth.authorization == .notDetermined)
        #expect(await auth.request() == .authorized)
        #expect(auth.simulatedState == .authorizedSubscribed)
        #expect(auth.canPlayCatalogContent)

        // 模拟期间刷新是空操作。
        auth.simulate(.denied)
        await auth.refresh()
        #expect(auth.authorization == .denied)
        #expect(auth.simulatedState == .denied)

        // 日志只记状态名。
        #expect(log.entries().map(\.message).contains("auth simulation: denied"))
    }

    @Test func simulationIsObservable() {
        let auth = MusicAuthService(log: log, initialStatus: .notDetermined)
        let stateChanged = ChangeFlag()
        let subscriptionChanged = ChangeFlag()
        withObservationTracking {
            _ = auth.simulatedState
        } onChange: {
            stateChanged.set()
        }
        withObservationTracking {
            _ = auth.canPlayCatalogContent
        } onChange: {
            subscriptionChanged.set()
        }
        auth.simulate(.authorizedSubscribed)
        #expect(stateChanged.isSet)
        #expect(subscriptionChanged.isSet)
    }
    #endif
}

#if DEBUG_PANEL
@MainActor
struct AppEnvironmentTests {
    @Test func previewUsesMockDataAndSimulatedAuth() async {
        #expect(AppEnvironment.isRunningUnitTests)
        let environment = AppEnvironment.preview()
        #expect(environment.useMockData)
        #expect(environment.repository is MockMusicRepository)
        #expect(environment.itemResolver is MusicKitRepository)
        #expect(environment.auth.simulatedState == .authorizedSubscribed)
        #expect(environment.auth.canPlayCatalogContent)

        // 重复打开是空操作，仓库实例不变。
        let mock = environment.repository as? MockMusicRepository
        environment.useMockData = true
        #expect((environment.repository as? MockMusicRepository) === mock)

        // 单元测试下 start 不做任何事（不请求授权、不刷新）。
        await environment.start()
        await environment.sceneDidBecomeActive()
        #expect(!environment.log.entries().map(\.message).contains("start"))
    }

    @Test func liveEnvironmentFollowsDefaultMockSetting() {
        let environment = AppEnvironment.live()
        #expect(environment.useMockData == AppEnvironment.defaultUseMockData)
        #expect(environment.itemResolver is MusicKitRepository)
        #expect(environment.log.entries().map(\.message).contains("environment ready"))
    }
}
#endif

/// 供 `withObservationTracking` 的 `@Sendable` 回调记录"已变化"。
private final class ChangeFlag: Sendable {
    private let value = Mutex(false)

    func set() { value.withLock { $0 = true } }
    var isSet: Bool { value.withLock { $0 } }
}
