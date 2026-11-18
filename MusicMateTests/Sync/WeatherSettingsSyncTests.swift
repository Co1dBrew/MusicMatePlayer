import Foundation
import MusicMateCore
import Testing
import UserNotifications
@testable import MusicMate

/// 测试用的定位来源：权限可调；有权限时定位成功，没有时按未决定失败。记下被要求申请权限的次数。
@MainActor
private final class WeatherSyncCoordinateSource: WeatherCoordinateSource {
    var isAuthorized: Bool
    private(set) var authorizationRequests = 0

    init(isAuthorized: Bool) {
        self.isAuthorized = isAuthorized
    }

    func currentCoordinate(requestingAuthorization: Bool) async -> WeatherCoordinateResult {
        if requestingAuthorization { authorizationRequests += 1 }
        return isAuthorized ? .located(WeatherCoordinate(latitude: 39.9042, longitude: 116.4074)) : .failed(.notDetermined)
    }
}

/// 一台装了真实天气设置字段的测试设备：真实的 `WeatherStore` 与 `WeatherReminderScheduler`（假数据来源、假通知中心、
/// 假后台刷新），与别的设备共用一个 `MockCloud`。
@MainActor
private final class WeatherSyncDevice {
    let provider: FakeWeatherProvider
    let center: FakeWeatherNotificationCenter
    let background: FakeWeatherBackgroundRefresh
    let locator: WeatherSyncCoordinateSource
    let weather: WeatherStore
    let reminders: WeatherReminderScheduler
    let transport: MockSyncTransport
    let coordinator: SyncCoordinator

    init(cloud: MockCloud, clock: SyncTestClock, origin: String, locationAuthorized: Bool = true) {
        let root = URL.temporaryDirectory.appending(path: "WeatherSettingsSyncTests/\(UUID().uuidString)", directoryHint: .isDirectory)
        let fileStore = JSONFileStore(directory: root)
        try? fileStore.save(SyncLocalState(origin: origin, isEnabled: false), forKey: .syncLocalState, excludedFromBackup: true)
        let log = AppLog(capacity: 50)
        let weatherClock = WeatherTestClock(WeatherTestDates.date(2026, 11, 16, 12))
        let provider = FakeWeatherProvider()
        let center = FakeWeatherNotificationCenter()
        let background = FakeWeatherBackgroundRefresh()
        let locator = WeatherSyncCoordinateSource(isAuthorized: locationAuthorized)
        let weather = WeatherStore(
            provider: provider, store: fileStore, log: log, coordinateSource: locator,
            calendar: WeatherTestDates.calendar, now: { weatherClock.now }
        )
        let reminders = WeatherReminderScheduler(
            weather: weather, center: center, backgroundRefresh: background, store: fileStore, log: log,
            calendar: WeatherTestDates.calendar, now: { weatherClock.now }
        )
        let sleeper = SyncTestSleeper()
        transport = MockSyncTransport(cloud: cloud)
        coordinator = SyncCoordinator(
            store: fileStore,
            transport: transport,
            log: log,
            now: { clock.tick() },
            pushDelay: .seconds(2),
            sleep: { await sleeper.sleep($0) }
        )
        coordinator.register(SettingsSyncAdapter(
            fields: SettingsSyncField.weather(weather, reminders: reminders), store: fileStore, log: log
        ))
        self.provider = provider
        self.center = center
        self.background = background
        self.locator = locator
        self.weather = weather
        self.reminders = reminders
    }
}

/// FR-SYNC-01 天气设置并进设置记录：位置、推荐参考天气、天气提醒；写回不弹授权框、不申请通知权限。
@MainActor
struct WeatherSettingsSyncTests {
    private typealias Key = SettingsSyncField.Key

    private let shanghai = WeatherLocation(displayName: "上海", latitude: 31.2304, longitude: 121.4737)
    private let beijing = WeatherLocation(displayName: "北京", latitude: 39.9042, longitude: 116.4074)

    private func cloudSettings(_ cloud: MockCloud) throws -> SyncSettingsState? {
        try cloud.state(SyncSettingsState.self, for: SettingsSyncAdapter.recordID)
    }

    /// 写回后的刷新、重排在另起的任务里：等到条件成立（最多约 1 秒）。
    private func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<200 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    private func sync(_ from: WeatherSyncDevice, to others: WeatherSyncDevice...) async {
        await from.coordinator.syncNow()
        for device in others { await device.coordinator.syncNow() }
    }

    @Test("A 选了城市：B 跟着换，并刷新天气、重排提醒，不推回")
    func manualCityFollows() async throws {
        let cloud = MockCloud()
        let clock = SyncTestClock()
        let a = WeatherSyncDevice(cloud: cloud, clock: clock, origin: "device-a")
        let b = WeatherSyncDevice(cloud: cloud, clock: clock, origin: "device-b")
        for device in [a, b] {
            device.weather.setLocation(.manual(shanghai))
            device.weather.setReminderSettings(WeatherReminderSettings(precipitationEnabled: true))
        }
        #expect(await a.coordinator.enable())
        #expect(await b.coordinator.enable())
        let requestsBefore = b.provider.snapshotCalls
        #expect(b.reminders.authorizationStatus == nil)

        a.weather.setLocation(.manual(beijing))
        await sync(a, to: b)
        await waitUntil { b.reminders.authorizationStatus != nil }

        #expect(b.weather.settings.location == .manual(beijing))
        #expect(b.provider.snapshotCalls > requestsBefore)
        #expect(b.reminders.authorizationStatus == .authorized)
        #expect(try cloudSettings(cloud)?[Key.weatherLocation] == SettingsSyncField.weatherLocationValue(.manual(beijing)))
        #expect(b.transport.pendingRecordIDs.isEmpty)
    }

    @Test("A 改用当前位置：没有定位权限的 B 保持原位置、不推回旧值、不申请权限；有权限的 C 切换")
    func currentLocationNeedsAuthorization() async throws {
        let cloud = MockCloud()
        let clock = SyncTestClock()
        let a = WeatherSyncDevice(cloud: cloud, clock: clock, origin: "device-a")
        let b = WeatherSyncDevice(cloud: cloud, clock: clock, origin: "device-b", locationAuthorized: false)
        let c = WeatherSyncDevice(cloud: cloud, clock: clock, origin: "device-c")
        a.weather.setLocation(.manual(shanghai))
        for device in [a, b, c] { #expect(await device.coordinator.enable()) }
        #expect(b.weather.settings.location == .manual(shanghai))
        #expect(c.weather.settings.location == .manual(shanghai))

        a.weather.setLocation(.currentLocation)
        await sync(a, to: b, c)
        await b.coordinator.syncNow()
        await waitUntil { c.provider.snapshotCalls > 0 }

        let currentValue = SettingsSyncField.weatherLocationValue(.currentLocation)
        #expect(b.weather.settings.location == .manual(shanghai))
        #expect(b.locator.authorizationRequests == 0)
        #expect(b.transport.pendingRecordIDs.isEmpty)
        #expect(try cloudSettings(cloud)?[Key.weatherLocation] == currentValue)
        #expect(c.weather.settings.location == .currentLocation)
        #expect(c.locator.authorizationRequests == 0)
    }

    @Test("“推荐参考天气”开关同步")
    func recommendationToggleFollows() async throws {
        let cloud = MockCloud()
        let clock = SyncTestClock()
        let a = WeatherSyncDevice(cloud: cloud, clock: clock, origin: "device-a")
        let b = WeatherSyncDevice(cloud: cloud, clock: clock, origin: "device-b")
        #expect(await a.coordinator.enable())
        #expect(await b.coordinator.enable())
        let original = b.weather.settings.recommendationUsesWeather

        a.weather.setRecommendationUsesWeather(!original)
        await sync(a, to: b)

        #expect(b.weather.settings.recommendationUsesWeather == !original)
        #expect(try cloudSettings(cloud)?[Key.weatherRecommendation] == .bool(!original))
        #expect(b.transport.pendingRecordIDs.isEmpty)
    }

    @Test("A 打开降水提醒并改时间、上限、免打扰：B 跟着变、预约后台刷新并重排；B 不申请通知权限")
    func reminderSettingsFollow() async throws {
        let cloud = MockCloud()
        let clock = SyncTestClock()
        let a = WeatherSyncDevice(cloud: cloud, clock: clock, origin: "device-a")
        let b = WeatherSyncDevice(cloud: cloud, clock: clock, origin: "device-b")
        #expect(await a.coordinator.enable())
        #expect(await b.coordinator.enable())
        b.center.status = .notDetermined

        await a.reminders.updateSettings {
            $0.setEnabled(true, for: .precipitation)
            $0.morningTime = WeatherReminderTimeOfDay(hour: 6, minute: 45)
            $0.dailyLimit = 3
            $0.quietHoursStart = WeatherReminderTimeOfDay(hour: 23, minute: 0)
            $0.quietHoursEnd = WeatherReminderTimeOfDay(hour: 7, minute: 15)
        }
        await sync(a, to: b)
        await waitUntil { b.reminders.authorizationStatus != nil }

        #expect(b.weather.settings.reminders == a.weather.settings.reminders)
        #expect(b.weather.settings.reminders.precipitationEnabled)
        #expect(!b.background.submitted.isEmpty)
        #expect(b.reminders.authorizationStatus == .notDetermined)
        #expect(b.center.authorizationRequests == 0)
        #expect(b.transport.pendingRecordIDs.isEmpty)
        let settings = try #require(try cloudSettings(cloud))
        #expect(settings[Key.weatherReminder(.precipitation)] == .bool(true))
        #expect(settings[Key.weatherMorningTime] == .int(6 * 60 + 45))
        #expect(settings[Key.weatherDailyLimit] == .int(3))
        #expect(settings[Key.weatherQuietHours] == .string("\(23 * 60)-\(7 * 60 + 15)"))
    }

    @Test("位置的值能编回原样；认不出的值为 nil")
    func locationValueRoundTrip() {
        for location in [WeatherLocationSetting.none, .currentLocation, .manual(beijing)] {
            #expect(SettingsSyncField.weatherLocation(from: SettingsSyncField.weatherLocationValue(location)) == location)
        }
        #expect(SettingsSyncField.weatherLocationValue(.manual(beijing)) == SettingsSyncField.weatherLocationValue(.manual(beijing)))
        #expect(SettingsSyncField.weatherLocation(from: .string("manual")) == nil)
    }
}
