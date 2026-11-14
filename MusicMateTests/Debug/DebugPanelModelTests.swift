#if DEBUG_PANEL
import Foundation
import MusicMateCore
import Testing
@testable import MusicMate

/// 真实的 AppEnvironment（临时目录、真实 ThemeStore / PlayerCoordinator），调试面板经它改状态。
@MainActor
func makeDebugTestEnvironment() -> AppEnvironment {
    let directory = URL.temporaryDirectory.appending(path: "DebugPanelTests/\(UUID().uuidString)", directoryHint: .isDirectory)
    let log = AppLog()
    return AppEnvironment(
        store: JSONFileStore(directory: directory),
        log: log,
        auth: MusicAuthService(log: log, initialStatus: .notDetermined),
        liveRepository: MusicKitRepository(log: log)
    )
}

@MainActor
struct DebugPanelModelTests {
    private func engineReplacements(_ log: AppLog) -> Int {
        log.entries().filter { $0.message == "player engine replaced" }.count
    }

    @Test func mockSwitchReplacesEngineButKeepsPlayer() {
        let environment = makeDebugTestEnvironment()
        let model = DebugPanelModel(environment: environment)
        let player = environment.player
        let replacements = engineReplacements(environment.log)
        #expect(!model.useMockData)

        model.useMockData = true
        #expect(model.useMockData)
        #expect(environment.repository is MockMusicRepository)
        #expect(environment.player === player)
        #expect(environment.auth.simulatedState == .authorizedSubscribed)
        #expect(engineReplacements(environment.log) == replacements + 1)

        // 已是 Mock：不重复换引擎。
        model.useMockData = true
        #expect(engineReplacements(environment.log) == replacements + 1)

        model.useMockData = false
        #expect(!model.useMockData)
        #expect(environment.repository is MusicKitRepository)
        #expect(environment.player === player)
        #expect(environment.auth.simulatedState == nil)
        #expect(engineReplacements(environment.log) == replacements + 2)
    }

    @Test func proAndAuthSimulationMapToServices() {
        let environment = makeDebugTestEnvironment()
        let model = DebugPanelModel(environment: environment)
        #expect(model.proSimulation == .off)
        model.proSimulation = .pro
        #expect(environment.entitlements.simulatedPro == true)
        #expect(environment.entitlements.isPro)
        model.proSimulation = .notPro
        #expect(environment.entitlements.simulatedPro == false)
        #expect(!environment.entitlements.isPro)
        model.proSimulation = .off
        #expect(environment.entitlements.simulatedPro == nil)

        model.authSimulation = .denied
        #expect(environment.auth.simulatedState == .denied)
        #expect(environment.auth.authorization == .denied)
        #expect(model.authSimulation == .denied)
    }

    @Test func resetLocalStorageClearsEveryKey() throws {
        let environment = makeDebugTestEnvironment()
        let store = environment.store
        var preferences = AppPreferences.default
        preferences.hasCompletedOnboarding = true
        try store.save(preferences, forKey: .preferences)
        try store.save(ProEntitlement(isPro: true, lastVerifiedAt: Date()), forKey: .proEntitlement)
        let custom = StoreKey(rawValue: "debugPanelTestKey")
        try store.save("value", forKey: custom)

        let outcome = DebugPanelModel(environment: environment).resetLocalStorage(deleteImportedThemes: false)
        #expect(outcome.clearedStore)
        #expect(outcome.failures.isEmpty)
        #expect(outcome.deletedThemeIDs.isEmpty)
        for key in [StoreKey.preferences, .proEntitlement, custom] {
            #expect(!store.exists(forKey: key))
        }
        // 重启后从空存储开始：回到首启引导。
        #expect(AppRouter(store: store, log: AppLog()).rootScreen == .onboarding)
    }

    @Test func resetDeletesThemesBeforeClearingStore() throws {
        let store = JSONFileStore(directory: URL.temporaryDirectory.appending(
            path: "DebugPanelTests/\(UUID().uuidString)", directoryHint: .isDirectory
        ))
        try store.save(AppPreferences.default, forKey: .preferences)
        var deleted: [String] = []
        let outcome = DebugStorageReset.run(store: store, importedThemeIDs: ["a", "b", "c"]) { id in
            if id == "b" { throw FakeProbeFailure() }
            deleted.append(id)
            // 删除主题时外观设置可能写回存储：清空必须排在最后。
            try store.save("written", forKey: .activeAppearance)
        }
        #expect(deleted == ["a", "c"])
        #expect(outcome.deletedThemeIDs == ["a", "c"])
        #expect(outcome.failures.count == 1)
        #expect(outcome.clearedStore)
        #expect(!store.exists(forKey: .preferences))
        #expect(!store.exists(forKey: .activeAppearance))
    }

    @Test func resetOnboardingReturnsToOnboardingAndKeepsPreferences() throws {
        let environment = makeDebugTestEnvironment()
        let store = environment.store
        var preferences = AppPreferences.default
        preferences.listeningLogEnabled.toggle()
        try store.save(preferences, forKey: .preferences)
        environment.router.completeOnboarding()
        #expect(environment.router.rootScreen == .main)

        DebugPanelModel(environment: environment).resetOnboarding()
        #expect(environment.router.rootScreen == .onboarding)
        let saved = try #require(store.load(AppPreferences.self, forKey: .preferences))
        #expect(!saved.hasCompletedOnboarding)
        #expect(saved.listeningLogEnabled == preferences.listeningLogEnabled)

        // 再走一遍引导会重新写入完成状态。
        environment.router.completeOnboarding()
        #expect(environment.router.rootScreen == .main)
        #expect(store.load(AppPreferences.self, forKey: .preferences)?.hasCompletedOnboarding == true)
    }

    @Test func logFilterKeepsNewestFirstAndFilters() {
        let log = AppLog()
        log.debug(.player, "p1")
        log.info(.theme, "t1")
        log.error(.player, "p2")
        let entries = log.entries()
        let all = DebugLogFilter.apply(entries, minimumLevel: nil, category: nil)
        #expect(all.map(\.message) == ["p2", "t1", "p1"])
        #expect(DebugLogFilter.apply(entries, minimumLevel: .info, category: nil).map(\.message) == ["p2", "t1"])
        #expect(DebugLogFilter.apply(entries, minimumLevel: nil, category: .player).map(\.message) == ["p2", "p1"])
        #expect(DebugLogFilter.apply(entries, minimumLevel: .error, category: .theme).isEmpty)
        #expect(DebugLogFilter.apply(entries, minimumLevel: nil, category: nil, limit: 1).map(\.message) == ["p2"])
        let text = DebugLogFilter.exportText(all)
        #expect(text.hasSuffix("[error] [player] p2"))
        #expect(text.components(separatedBy: "\n").count == 3)
    }

    @Test func demoScreenOpensDebugPanel() {
        #expect(AppDemoScreen.parse("debugPanel") == .debugPanel)
        #expect(AppDemoScreen.fromLaunchArguments(["MusicMate", "-MMDemoScreen", "debugPanel"]) == .debugPanel)
    }
}
#endif
