import Foundation
import MusicMateCore
import Testing
@testable import MusicMate

/// 测试用的图标设置：只记下最后一次设置的名字。
@MainActor
private final class SettingsSyncIconSetter: IconSetter {
    var supportsAlternateIcons = true
    var alternateIconName: String?

    func setAlternateIconName(_ name: String?) async throws {
        alternateIconName = name
    }
}

/// 一台装了真实设置字段的测试设备：收听日志、个性化、外观、本机歌单都是真实 store（临时目录），与别的设备共用一个 `MockCloud`。
@MainActor
private final class SettingsSyncDevice {
    let listening: ListeningRecorder
    let personalization: PersonalizationSettings
    let themes: ThemeStore
    let icons: AppIconManager
    let playlists: LocalPlaylistStore
    let transport: MockSyncTransport
    let coordinator: SyncCoordinator
    let adapter: SettingsSyncAdapter

    init(cloud: MockCloud, clock: SyncTestClock, origin: String, importedThemes: [ThemeDefinition] = []) {
        let root = URL.temporaryDirectory.appending(path: "SettingsSyncTests/\(UUID().uuidString)", directoryHint: .isDirectory)
        let fileStore = JSONFileStore(directory: root)
        try? fileStore.save(SyncLocalState(origin: origin, isEnabled: false), forKey: .syncLocalState, excludedFromBackup: true)
        let log = AppLog(capacity: 50)
        listening = ListeningRecorder(
            logStore: ListeningLogStore(directory: root.appending(path: "ListeningLog", directoryHint: .isDirectory)),
            store: fileStore,
            log: log
        )
        personalization = PersonalizationSettings(store: fileStore, log: log)
        themes = ThemeStore(store: fileStore, log: log)
        themes.register(installed: importedThemes)
        icons = AppIconManager(themes: themes, setter: SettingsSyncIconSetter(), log: log) { true }
        playlists = LocalPlaylistStore(store: fileStore, log: log)
        transport = MockSyncTransport(cloud: cloud)
        let sleeper = SyncTestSleeper()
        coordinator = SyncCoordinator(
            store: fileStore,
            transport: transport,
            log: log,
            now: { clock.tick() },
            pushDelay: .seconds(2),
            sleep: { await sleeper.sleep($0) }
        )
        adapter = SettingsSyncAdapter(
            fields: SettingsSyncField.personalization(listening: listening, personalization: personalization)
                + SettingsSyncField.appearance(themes: themes, icons: icons) { true }
                + [SettingsSyncField.favoritesPlaylist(playlists)],
            store: fileStore,
            log: log
        )
        coordinator.register(LocalPlaylistSyncAdapter(store: playlists))
        coordinator.register(adapter)
    }

    /// 元数据里的设置状态。
    func metadataSettings() throws -> SyncSettingsState? {
        try coordinator.metadata.payload(for: SettingsSyncAdapter.recordID)
            .map { try SyncCoding.makeDecoder().decode(SyncSettingsState.self, from: $0) }
    }
}

/// FR-SYNC-01 设置按字段同步：真实的偏好、外观、本机歌单 store，两台设备共用一个 `MockCloud`。
@MainActor
struct SettingsSyncTests {
    private typealias Key = SettingsSyncField.Key

    /// 两个默认主题以外的内置主题（测试里都按 Pro 处理，不受锁定影响）。
    private func themeIDs() throws -> [String] {
        let ids = BuiltInThemes.all.map(\.id).filter { $0 != BuiltInThemes.defaultID }
        try #require(ids.count >= 2)
        return ids
    }

    private func importedTheme(_ id: String) -> ThemeDefinition {
        ThemeDefinition(
            manifest: ThemeManifest(
                id: id, name: "Only Here", appearance: .dark, lightColors: nil, darkColors: PartialThemeColors(DefaultTheme.darkColors)
            ),
            origin: .imported(directory: URL.temporaryDirectory.appending(path: id, directoryHint: .isDirectory))
        )
    }

    private func cloudSettings(_ cloud: MockCloud) throws -> SyncSettingsState? {
        try cloud.state(SyncSettingsState.self, for: SettingsSyncAdapter.recordID)
    }

    /// 两台都开了同步的设备（默认设置）。
    private func enabledPair() async -> (cloud: MockCloud, a: SettingsSyncDevice, b: SettingsSyncDevice) {
        let cloud = MockCloud()
        let clock = SyncTestClock()
        let a = SettingsSyncDevice(cloud: cloud, clock: clock, origin: "device-a")
        let b = SettingsSyncDevice(cloud: cloud, clock: clock, origin: "device-b")
        _ = await a.coordinator.enable()
        _ = await b.coordinator.enable()
        return (cloud, a, b)
    }

    @Test("先开同步的设备的设置留在云端，后开的采用云端的值；与设备标识的大小无关", arguments: [false, true])
    func laterDeviceAdoptsCloudSettings(reversedOrigins: Bool) async throws {
        let ids = try themeIDs()
        let cloud = MockCloud()
        let clock = SyncTestClock()
        let a = SettingsSyncDevice(cloud: cloud, clock: clock, origin: reversedOrigins ? "device-z" : "device-a")
        let b = SettingsSyncDevice(cloud: cloud, clock: clock, origin: reversedOrigins ? "device-a" : "device-z")
        a.listening.setEnabled(true)
        a.personalization.setRecommendationSignalsEnabled(true)
        a.themes.apply(themeID: ids[0])
        a.themes.weatherBackgroundEffectsEnabled = true
        a.icons.iconFollowsTheme = true
        b.themes.apply(themeID: ids[1])

        #expect(await a.coordinator.enable())
        #expect(await b.coordinator.enable())
        await a.coordinator.syncNow()

        for device in [a, b] {
            #expect(device.listening.isEnabled)
            #expect(device.personalization.recommendationSignalsEnabled)
            #expect(device.themes.selectedThemeID == ids[0])
            #expect(device.themes.weatherBackgroundEffectsEnabled)
            #expect(device.themes.iconMode == .followTheme)
        }
        #expect(try cloudSettings(cloud)?[Key.themeID] == .string(ids[0]))
        #expect(try cloudSettings(cloud)?[Key.listeningLog] == .bool(true))
        #expect(b.transport.pendingRecordIDs.isEmpty)
    }

    @Test("云端还没有设置：本机当前值成为云端的值")
    func firstDeviceSeedsCloud() async throws {
        let ids = try themeIDs()
        let cloud = MockCloud()
        let device = SettingsSyncDevice(cloud: cloud, clock: SyncTestClock(), origin: "device-a")
        device.themes.apply(themeID: ids[1])
        device.personalization.setRecommendationSignalsEnabled(true)
        #expect(await device.coordinator.enable())

        let state = try #require(try cloudSettings(cloud))
        #expect(state[Key.themeID] == .string(ids[1]))
        #expect(state[Key.recommendationSignals] == .bool(true))
        #expect(state[Key.listeningLog] == .bool(false))
        #expect(state[Key.iconFollowsTheme] == .bool(false))
        #expect(state[Key.favoritesPlaylistID] == .string(""))
        #expect(device.themes.selectedThemeID == ids[1])
    }

    @Test("两边都开着：一边改一个字段，另一边跟着变，别的字段不受影响")
    func singleFieldChangeFollows() async throws {
        let ids = try themeIDs()
        let (_, a, b) = await enabledPair()
        a.personalization.setRecommendationSignalsEnabled(true)
        await a.coordinator.pushNow()
        await b.coordinator.syncNow()
        #expect(b.personalization.recommendationSignalsEnabled)
        #expect(!b.listening.isEnabled)
        #expect(b.themes.selectedThemeID == BuiltInThemes.defaultID)

        b.themes.apply(themeID: ids[0])
        await b.coordinator.pushNow()
        await a.coordinator.syncNow()
        #expect(a.themes.selectedThemeID == ids[0])
        #expect(a.personalization.recommendationSignalsEnabled)
        #expect(!a.themes.weatherBackgroundEffectsEnabled)
        #expect(!a.listening.isEnabled)
    }

    @Test("离线时各改不同字段，联网后两个改动都在；改同一个字段时较晚的胜出")
    func offlineEditsMergePerField() async throws {
        let ids = try themeIDs()
        let (_, a, b) = await enabledPair()
        a.transport.isOffline = true
        b.transport.isOffline = true
        a.listening.setEnabled(true)
        b.themes.weatherBackgroundEffectsEnabled = true
        a.themes.apply(themeID: ids[0])
        b.themes.apply(themeID: ids[1])

        a.transport.isOffline = false
        b.transport.isOffline = false
        await a.coordinator.syncNow()
        await b.coordinator.syncNow()
        await a.coordinator.syncNow()
        for device in [a, b] {
            #expect(device.listening.isEnabled)
            #expect(device.themes.weatherBackgroundEffectsEnabled)
            #expect(device.themes.selectedThemeID == ids[1])
        }
    }

    @Test("本机没有的主题：保持原主题，也不把本机的旧主题推回去；之后本机真的换了主题才推")
    func unavailableThemeKeepsLocalTheme() async throws {
        let ids = try themeIDs()
        let imported = importedTheme("com.example.theme.only-on-a")
        let cloud = MockCloud()
        let clock = SyncTestClock()
        let a = SettingsSyncDevice(cloud: cloud, clock: clock, origin: "device-a", importedThemes: [imported])
        let b = SettingsSyncDevice(cloud: cloud, clock: clock, origin: "device-b")
        #expect(await a.coordinator.enable())
        #expect(await b.coordinator.enable())
        b.themes.apply(themeID: ids[0])
        await b.coordinator.pushNow()
        await a.coordinator.syncNow()
        #expect(a.themes.selectedThemeID == ids[0])

        a.themes.apply(themeID: imported.id)
        await a.coordinator.pushNow()
        await b.coordinator.syncNow()
        #expect(b.themes.selectedThemeID == ids[0])
        #expect(b.transport.pendingRecordIDs.isEmpty)

        // B 改了别的字段：只推这一项，云端的主题仍是 A 选的。
        b.themes.weatherBackgroundEffectsEnabled = true
        await b.coordinator.pushNow()
        await a.coordinator.syncNow()
        #expect(a.themes.selectedThemeID == imported.id)
        #expect(a.themes.weatherBackgroundEffectsEnabled)
        #expect(try cloudSettings(cloud)?[Key.themeID] == .string(imported.id))

        // B 真的换了主题：推上去，A 跟着换。
        b.themes.apply(themeID: ids[1])
        await b.coordinator.pushNow()
        await a.coordinator.syncNow()
        #expect(a.themes.selectedThemeID == ids[1])
        #expect(b.themes.selectedThemeID == ids[1])
    }

    @Test("写回不回声：写回引起的通知不产生新的修改，也不再推送")
    func applyingDoesNotEcho() async throws {
        let ids = try themeIDs()
        let (cloud, a, b) = await enabledPair()
        a.themes.apply(themeID: ids[0])
        a.listening.setEnabled(true)
        a.icons.iconFollowsTheme = true
        await a.coordinator.pushNow()

        let saved = b.transport.savedRecordCount
        await b.coordinator.syncNow()
        #expect(b.themes.selectedThemeID == ids[0])
        #expect(b.listening.isEnabled)
        #expect(b.themes.iconMode == .followTheme)
        #expect(b.transport.pendingRecordIDs.isEmpty)
        #expect(try b.metadataSettings() == cloudSettings(cloud))
        await b.icons.waitUntilIdle()
        await b.coordinator.pushNow()
        #expect(b.transport.savedRecordCount == saved)
        #expect(try b.metadataSettings() == cloudSettings(cloud))
    }

    @Test("快速收藏的歌单比设置晚到：先记下，歌单到了再写回；选择不丢，也不把本机的旧选择推回去")
    func favoritesSelectionWaitsForPlaylist() async throws {
        let (cloud, a, b) = await enabledPair()
        let playlist = try a.playlists.createPlaylist(name: "收藏")
        try a.playlists.setFavoritesPlaylist(id: playlist.id)
        await a.coordinator.pushNow()
        let favorite = SyncValue.string(playlist.id.uuidString)
        #expect(try cloudSettings(cloud)?[Key.favoritesPlaylistID] == favorite)

        // 设置单独一批先到：本机还没有这个歌单，先不写。
        let playlistID = LocalPlaylistSyncAdapter.recordID(playlist.id)
        let settingsRecord = SyncRecord(id: SettingsSyncAdapter.recordID, payload: try #require(cloud.payload(for: SettingsSyncAdapter.recordID)))
        let playlistRecord = SyncRecord(id: playlistID, payload: try #require(cloud.payload(for: playlistID)))
        b.coordinator.syncTransport(didReceive: .fetched([settingsRecord]))
        #expect(b.playlists.favoritesPlaylistID == nil)
        #expect(b.adapter.snapshot.pending[Key.favoritesPlaylistID] == favorite)
        #expect(b.transport.pendingRecordIDs.isEmpty)

        // 歌单到了：写回选择。
        b.coordinator.syncTransport(didReceive: .fetched([playlistRecord]))
        #expect(b.playlists.favoritesPlaylistID == playlist.id)
        #expect(b.adapter.snapshot.pending.isEmpty)
        #expect(b.transport.pendingRecordIDs.isEmpty)
        await b.coordinator.syncNow()
        #expect(try cloudSettings(cloud)?[Key.favoritesPlaylistID] == favorite)
        #expect(b.playlists.favoritesPlaylistID == playlist.id)
    }
}
