import Foundation
import MusicMateCore
import Testing
import UserNotifications
@testable import MusicMate

/// 天气提醒排程（FR-WX-08）：假通知中心 + 固定时间（UTC，2026-11-16 12:00，手选上海）。
@MainActor
struct WeatherReminderSchedulerTests {
    private let fileStore = JSONFileStore(
        directory: URL.temporaryDirectory.appending(path: "WeatherReminderSchedulerTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    )
    private let provider = FakeWeatherProvider()
    private let center = FakeWeatherNotificationCenter()
    private let background = FakeWeatherBackgroundRefresh()
    private let clock = WeatherTestClock(WeatherTestDates.date(2026, 11, 16, 12))
    private let shanghai = WeatherLocation(displayName: "上海", latitude: 31.2304, longitude: 121.4737)

    private static let precipitationOnly = WeatherReminderSettings(precipitationEnabled: true)

    private func makeWeather(coordinateSource: (any WeatherCoordinateSource)? = nil) -> WeatherStore {
        let clock = clock
        return WeatherStore(
            provider: provider,
            store: fileStore,
            log: AppLog(),
            coordinateSource: coordinateSource,
            calendar: WeatherTestDates.calendar,
            now: { clock.now }
        )
    }

    private func makeScheduler(reminders: WeatherReminderSettings, weather: WeatherStore? = nil) -> WeatherReminderScheduler {
        let weather = weather ?? makeWeather()
        if weather.settings.location == .none { weather.setLocation(.manual(shanghai)) }
        weather.setReminderSettings(reminders)
        let clock = clock
        return WeatherReminderScheduler(
            weather: weather,
            center: center,
            backgroundRefresh: background,
            store: fileStore,
            log: AppLog(),
            calendar: WeatherTestDates.calendar,
            now: { clock.now }
        )
    }

    /// 从此刻起 60 分钟的逐分钟预报，第 `start` 分钟起有雨。
    private func minutes(wetFrom start: Int) -> [WeatherMinuteForecast] {
        (0..<60).map { offset in
            WeatherMinuteForecast(
                date: clock.now.addingTimeInterval(TimeInterval(offset) * 60),
                precipitationIntensity: offset >= start ? 1.0 : 0,
                precipitationChance: offset >= start ? 0.9 : 0
            )
        }
    }

    private var savedLedger: WeatherReminderLedger? {
        fileStore.load(WeatherReminderLedger.self, forKey: .weatherReminderLedger)
    }

    private func seed(_ ledger: WeatherReminderLedger) throws {
        try fileStore.save(ledger, forKey: .weatherReminderLedger, excludedFromBackup: true)
    }

    private static func request(_ id: String) -> UNNotificationRequest {
        UNNotificationRequest(identifier: id, content: UNMutableNotificationContent(), trigger: nil)
    }

    /// 已经排过的首雪提醒（Core 的提醒没有公开的成员初始化器，从 JSON 解出）。
    private static func firstSnowReminder(at date: Date) throws -> PlannedWeatherReminder {
        let json = #"{"id":"weather.weatherChange.202611161130","trigger":"firstSnow","fireDate":0,"scene":"snowy","title":"t","body":"b","snowSeasonKey":"N2026"}"#
        var reminder = try JSONDecoder().decode(PlannedWeatherReminder.self, from: Data(json.utf8))
        reminder.fireDate = date
        return reminder
    }

    @Test func allOffRemovesEveryPendingWeatherReminder() async {
        center.pending = [Self.request("weather.sunset.202611161715"), Self.request("other.reminder")]
        let scheduler = makeScheduler(reminders: WeatherReminderSettings())
        await scheduler.reschedule(now: clock.now)
        #expect(center.events == [.remove(["weather.sunset.202611161715"])])
        #expect(center.pending.map(\.identifier) == ["other.reminder"])
        #expect(provider.snapshotCalls == 0)
        #expect(scheduler.scheduled.isEmpty)
    }

    @Test func withoutPermissionNothingIsAdded() async {
        center.status = .denied
        center.pending = [Self.request("weather.precipitation.202611161230")]
        provider.minutes = minutes(wetFrom: 30)
        let scheduler = makeScheduler(reminders: Self.precipitationOnly)
        await scheduler.reschedule(now: clock.now)
        #expect(center.added.isEmpty)
        #expect(center.pending.isEmpty)
        // 排程时不弹授权框（由设置页在用户确认后申请）。
        #expect(center.authorizationRequests == 0)
        #expect(scheduler.authorizationStatus == .denied)
        #expect(provider.snapshotCalls == 0)
    }

    @Test func rainInThirtyMinutesAddsOneCalendarReminder() async throws {
        provider.minutes = minutes(wetFrom: 30)
        let scheduler = makeScheduler(reminders: Self.precipitationOnly)
        await scheduler.reschedule(now: clock.now)
        #expect(center.added.count == 1)
        let request = try #require(center.added.first)
        let planned = try #require(scheduler.scheduled.first)
        // 正好 30 分钟后开始：理想时刻就是此刻，改为“立刻”（此刻 + 1 分钟）。
        #expect(planned.fireDate == WeatherTestDates.date(2026, 11, 16, 12, 1))
        #expect(planned.kind == .precipitation)
        #expect(request.identifier == planned.id)
        #expect(request.identifier.hasPrefix("weather.precipitation."))
        let trigger = try #require(request.trigger as? UNCalendarNotificationTrigger)
        #expect(!trigger.repeats)
        let parts = trigger.dateComponents
        #expect([parts.year, parts.month, parts.day, parts.hour, parts.minute] == [2026, 11, 16, 12, 1])
        let content = request.content
        #expect(content.title == planned.title)
        #expect(content.categoryIdentifier == "WEATHER_REMINDER")
        #expect(content.threadIdentifier == "weather")
        #expect(content.interruptionLevel == .active)
        #expect(content.userInfo["scene"] as? String == planned.scene.rawValue)
        #expect(content.userInfo["kind"] as? String == "precipitation")
        #expect(savedLedger?.scheduled == [planned])
    }

    @Test func rescheduleRemovesBeforeAddingWithStableIDs() async {
        provider.minutes = minutes(wetFrom: 40)
        let scheduler = makeScheduler(reminders: Self.precipitationOnly)
        await scheduler.reschedule(now: clock.now)
        let ids = center.added.map(\.identifier)
        await scheduler.reschedule(now: clock.now)
        #expect(ids.count == 1)
        #expect(center.events == [.add(ids[0]), .remove(ids), .add(ids[0])])
        #expect(center.pending.map(\.identifier) == ids)
        // 同一份快照只取一次逐分钟降水。
        #expect(provider.minuteCalls == 1)
    }

    @Test func firedReminderIsRecordedAndNotRepeated() async throws {
        provider.minutes = minutes(wetFrom: 40)
        let scheduler = makeScheduler(reminders: Self.precipitationOnly)
        await scheduler.reschedule(now: clock.now)
        let fired = try #require(scheduler.scheduled.first)
        #expect(fired.fireDate == WeatherTestDates.date(2026, 11, 16, 12, 10))
        clock.now = WeatherTestDates.date(2026, 11, 16, 12, 15)
        await scheduler.reschedule(now: clock.now)
        #expect(savedLedger?.history == [WeatherReminderRecord(kind: .precipitation, sentAt: fired.fireDate)])
        // 雨仍在 12:40 开始（本可以“立刻”提醒），但同一类 6 小时内不重复。
        #expect(center.added.count == 1)
        #expect(scheduler.scheduled.isEmpty)
        #expect(savedLedger?.scheduled.isEmpty == true)
    }

    @Test func deliveredFirstSnowStoresSeasonKey() async throws {
        var seeded = WeatherReminderLedger()
        seeded.scheduled = [try Self.firstSnowReminder(at: WeatherTestDates.date(2026, 11, 16, 11, 30))]
        try seed(seeded)
        let scheduler = makeScheduler(reminders: WeatherReminderSettings(weatherChangeEnabled: true))
        await scheduler.reschedule(now: clock.now)
        let ledger = try #require(savedLedger)
        #expect(ledger.lastSnowSeasonKey == "N2026")
        #expect(ledger.history == [WeatherReminderRecord(kind: .weatherChange, sentAt: WeatherTestDates.date(2026, 11, 16, 11, 30))])
        #expect(ledger.scheduled.isEmpty)
    }

    @Test func yesterdayHighComesFromStore() async throws {
        var seeded = WeatherReminderLedger()
        seeded.dailyHighs = ["2026-11-14": 31, "2026-11-15": 30]
        try seed(seeded)
        // 今天最高 15°C（体感 10 + 5），比昨天低 15°C。
        provider.apparentTemperature = 10
        let scheduler = makeScheduler(reminders: WeatherReminderSettings(weatherChangeEnabled: true))
        await scheduler.reschedule(now: clock.now)
        #expect(scheduler.scheduled.map(\.trigger) == [.temperatureDrop])
        #expect(savedLedger?.dailyHighs == ["2026-11-14": 31, "2026-11-15": 30, "2026-11-16": 15])
    }

    @Test func dailyHighsKeepThreeDays() async throws {
        var seeded = WeatherReminderLedger()
        seeded.dailyHighs = ["2026-11-13": 20, "2026-11-14": 21, "2026-11-15": 22]
        try seed(seeded)
        let scheduler = makeScheduler(reminders: WeatherReminderSettings(sunsetEnabled: true))
        await scheduler.reschedule(now: clock.now)
        #expect(savedLedger?.dailyHighs == ["2026-11-14": 21, "2026-11-15": 22, "2026-11-16": 25])
    }

    @Test func playActionStartsSceneStreamAndTapOpensHome() {
        let scheduler = makeScheduler(reminders: WeatherReminderSettings())
        let router = AppRouter(store: fileStore, log: AppLog())
        var played: [WeatherScene] = []
        scheduler.onPlay = { played.append($0) }
        scheduler.onOpen = { router.showHomeRoot() }
        router.selectedTab = .search
        scheduler.handleNotificationResponse(actionIdentifier: "PLAY", sceneRawValue: WeatherScene.rainy.rawValue)
        #expect(played == [.rainy])
        #expect(router.selectedTab == .search)

        let resets = router.homeRootResetCount
        router.isNowPlayingPresented = true
        scheduler.handleNotificationResponse(actionIdentifier: UNNotificationDefaultActionIdentifier, sceneRawValue: WeatherScene.rainy.rawValue)
        #expect(router.selectedTab == .home)
        #expect(router.homeRootResetCount == resets + 1)
        #expect(!router.isNowPlayingPresented)
        #expect(played == [.rainy])
    }

    @Test func settingsChangeSchedulesOrCancelsBackgroundRefresh() async {
        let weather = makeWeather()
        let scheduler = makeScheduler(reminders: WeatherReminderSettings(), weather: weather)
        await scheduler.updateSettings { $0.setEnabled(true, for: .morningGreeting) }
        #expect(weather.settings.reminders.morningGreetingEnabled)
        #expect(background.submitted == [clock.now.addingTimeInterval(3600)])
        #expect(center.added.map(\.identifier).allSatisfy { $0.hasPrefix("weather.morningGreeting.") })
        await scheduler.updateSettings { $0.setEnabled(false, for: .morningGreeting) }
        #expect(background.cancelCount == 1)
        #expect(center.pending.isEmpty)
    }

    @Test func refreshWithoutLocatingUsesLastForegroundLocation() async {
        let source = ReminderTestCoordinateSource()
        let weather = makeWeather(coordinateSource: source)
        weather.setLocation(.currentLocation)
        // 还没在前台定位过：不定位、不请求、状态不变。
        await weather.refresh(locating: false)
        #expect(source.calls == 0)
        #expect(provider.snapshotCalls == 0)
        #expect(weather.state == .idle)
        await weather.refresh()
        #expect(source.calls == 1)
        // 新进程（后台启动）：用存下来的前台坐标取天气，不定位。
        clock.now = clock.now.addingTimeInterval(3600)
        let relaunched = makeWeather(coordinateSource: source)
        await relaunched.refresh(locating: false)
        #expect(source.calls == 1)
        #expect(provider.snapshotCalls == 2)
        #expect(relaunched.snapshot != nil)
        #expect(relaunched.locationLatitude == 31.2304)
    }

    #if DEBUG_PANEL
    @Test func debugTestNotificationIgnoresLimitsAndQuietHours() async throws {
        var seeded = WeatherReminderLedger()
        seeded.history = [WeatherReminderRecord(kind: .precipitation, sentAt: WeatherTestDates.date(2026, 11, 16, 11, 50))]
        try seed(seeded)
        center.status = .notDetermined
        let scheduler = makeScheduler(reminders: WeatherReminderSettings(
            precipitationEnabled: true,
            dailyLimit: 1,
            quietHoursStart: WeatherReminderTimeOfDay(hour: 0, minute: 0),
            quietHoursEnd: WeatherReminderTimeOfDay(hour: 23, minute: 59)
        ))
        #expect(await scheduler.sendTestNotification())
        #expect(center.authorizationRequests == 1)
        let request = try #require(center.added.first)
        let trigger = try #require(request.trigger as? UNTimeIntervalNotificationTrigger)
        #expect(trigger.timeInterval == 5)
        #expect(!request.identifier.hasPrefix("weather."))
        #expect(request.content.title.contains("测试"))
        #expect(request.content.categoryIdentifier == "WEATHER_REMINDER")
        #expect(request.content.interruptionLevel == .active)
    }
    #endif
}

/// 假通知中心：记下加入 / 撤销的顺序。
@MainActor
final class FakeWeatherNotificationCenter: WeatherNotificationCenter {
    enum Event: Equatable {
        case add(String)
        case remove([String])
    }

    var status: UNAuthorizationStatus = .authorized
    var grantsAuthorization = true
    var pending: [UNNotificationRequest] = []
    private(set) var added: [UNNotificationRequest] = []
    private(set) var events: [Event] = []
    private(set) var authorizationRequests = 0

    func add(_ request: UNNotificationRequest) async throws {
        events.append(.add(request.identifier))
        added.append(request)
        pending.removeAll { $0.identifier == request.identifier }
        pending.append(request)
    }

    func removePendingRequests(withIdentifiers identifiers: [String]) {
        events.append(.remove(identifiers))
        pending.removeAll { identifiers.contains($0.identifier) }
    }

    func pendingRequests() async -> [UNNotificationRequest] {
        pending
    }

    func authorizationStatus() async -> UNAuthorizationStatus {
        status
    }

    func requestAuthorization() async throws -> Bool {
        authorizationRequests += 1
        status = grantsAuthorization ? .authorized : .denied
        return grantsAuthorization
    }
}

@MainActor
final class FakeWeatherBackgroundRefresh: WeatherBackgroundRefreshScheduling {
    private(set) var submitted: [Date] = []
    private(set) var cancelCount = 0

    func submit(earliestBeginDate: Date) {
        submitted.append(earliestBeginDate)
    }

    func cancel() {
        cancelCount += 1
    }
}

/// 每次都定位到上海、记调用次数的坐标来源。
@MainActor
private final class ReminderTestCoordinateSource: WeatherCoordinateSource {
    var calls = 0
    var isAuthorized = true

    func currentCoordinate(requestingAuthorization: Bool) async -> WeatherCoordinateResult {
        calls += 1
        return .located(WeatherCoordinate(latitude: 31.2304, longitude: 121.4737))
    }
}
