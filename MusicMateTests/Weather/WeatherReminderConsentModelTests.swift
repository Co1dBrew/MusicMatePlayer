import Foundation
import MusicMateCore
import Testing
import UserNotifications
@testable import MusicMate

/// 天气提醒的同意流程、首页一次性邀请与设置写入（FR-WX-08，`WeatherReminderConsentModel`）：假通知中心 + 临时目录。
@MainActor
struct WeatherReminderConsentModelTests {
    private let fileStore = JSONFileStore(
        directory: URL.temporaryDirectory.appending(path: "WeatherReminderConsentModelTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    )
    private let provider = FakeWeatherProvider()
    private let center = FakeWeatherNotificationCenter()
    private let background = FakeWeatherBackgroundRefresh()
    private let fixedNow = WeatherTestDates.date(2026, 11, 16, 12)

    private func makeWeather() -> WeatherStore {
        let fixedNow = fixedNow
        return WeatherStore(
            provider: provider,
            store: fileStore,
            log: AppLog(),
            coordinateSource: nil,
            calendar: WeatherTestDates.calendar,
            now: { fixedNow }
        )
    }

    /// 每次调用相当于一次启动：新的 store / scheduler / 模型，读同一个目录里的记录。
    private func makeModel(
        status: UNAuthorizationStatus = .notDetermined,
        grants: Bool = true,
        record: WeatherReminderConsentRecord? = nil,
        reminders: WeatherReminderSettings = WeatherReminderSettings(),
        suppressesHomeInvite: Bool = false
    ) throws -> (model: WeatherReminderConsentModel, weather: WeatherStore) {
        center.status = status
        center.grantsAuthorization = grants
        if let record { try fileStore.save(record, forKey: .weatherReminderConsent) }
        let weather = makeWeather()
        weather.setReminderSettings(reminders)
        let fixedNow = fixedNow
        let scheduler = WeatherReminderScheduler(
            weather: weather,
            center: center,
            backgroundRefresh: background,
            store: fileStore,
            log: AppLog(),
            calendar: WeatherTestDates.calendar,
            now: { fixedNow }
        )
        let model = WeatherReminderConsentModel(
            weather: weather,
            scheduler: scheduler,
            store: fileStore,
            log: AppLog(),
            suppressesHomeInvite: suppressesHomeInvite,
            calendar: WeatherTestDates.calendar
        )
        return (model, weather)
    }

    private var storedRecord: WeatherReminderConsentRecord? {
        fileStore.load(WeatherReminderConsentRecord.self, forKey: .weatherReminderConsent)
    }

    // MARK: 同意流程

    @Test func notDeterminedExplainsFirstThenGrantedTurnsOn() async throws {
        let (model, weather) = try makeModel(status: .notDetermined, grants: true)
        await model.requestEnable(.precipitation)
        #expect(model.isExplanationPresented)
        #expect(model.isOn(.precipitation))  // 开关先显示为开
        #expect(!weather.settings.reminders.precipitationEnabled)
        #expect(center.authorizationRequests == 0)  // 看过说明之前不申请权限

        await model.confirmExplanation()
        #expect(!model.isExplanationPresented)
        #expect(center.authorizationRequests == 1)
        #expect(weather.settings.reminders.precipitationEnabled)
        #expect(model.isOn(.precipitation))
        #expect(model.pendingKind == nil)
        #expect(!model.isDeniedNoticePresented)
        #expect(storedRecord?.hasAcknowledgedExplanation == true)
    }

    @Test func deniedInSystemPromptTurnsSwitchBackOffAndSuggestsSettings() async throws {
        let (model, weather) = try makeModel(status: .notDetermined, grants: false)
        await model.requestEnable(.precipitation)
        await model.confirmExplanation()
        #expect(center.authorizationRequests == 1)
        #expect(!model.isOn(.precipitation))
        #expect(!weather.settings.reminders.precipitationEnabled)
        #expect(model.isDeniedNoticePresented)
        #expect(model.pendingKind == nil)
    }

    @Test func notNowTurnsSwitchBackOffWithoutAskingForPermission() async throws {
        let (model, weather) = try makeModel(status: .notDetermined)
        await model.requestEnable(.sunset)
        model.declineExplanation()
        #expect(!model.isExplanationPresented)
        #expect(!model.isOn(.sunset))
        #expect(!weather.settings.reminders.sunsetEnabled)
        #expect(center.authorizationRequests == 0)
        #expect(!model.hasAcknowledgedExplanation)
        #expect(!model.isDeniedNoticePresented)
    }

    @Test func authorizedAndAcknowledgedTurnsOnDirectly() async throws {
        let (model, weather) = try makeModel(
            status: .authorized,
            record: WeatherReminderConsentRecord(hasAcknowledgedExplanation: true)
        )
        await model.requestEnable(.morningGreeting)
        #expect(!model.isExplanationPresented)
        #expect(weather.settings.reminders.morningGreetingEnabled)
        #expect(model.pendingKind == nil)
        #expect(center.authorizationRequests == 0)
    }

    @Test func authorizedButNeverAcknowledgedStillExplains() async throws {
        let (model, weather) = try makeModel(status: .authorized)
        await model.requestEnable(.weatherChange)
        #expect(model.isExplanationPresented)
        await model.confirmExplanation()
        #expect(weather.settings.reminders.weatherChangeEnabled)
        #expect(model.hasAcknowledgedExplanation)
    }

    @Test func previouslyDeniedSkipsExplanationAndSuggestsSettings() async throws {
        let (model, weather) = try makeModel(
            status: .denied,
            record: WeatherReminderConsentRecord(hasAcknowledgedExplanation: true)
        )
        await model.requestEnable(.precipitation)
        #expect(!model.isExplanationPresented)
        #expect(model.isDeniedNoticePresented)
        #expect(!model.isOn(.precipitation))
        #expect(!weather.settings.reminders.precipitationEnabled)
        #expect(center.authorizationRequests == 0)
    }

    @Test func turningOffNeedsNoConsent() throws {
        let (model, weather) = try makeModel(status: .authorized, reminders: WeatherReminderSettings(precipitationEnabled: true))
        #expect(model.isOn(.precipitation))
        model.setEnabled(false, for: .precipitation)
        #expect(!weather.settings.reminders.precipitationEnabled)  // 立即写入
        #expect(!model.isOn(.precipitation))
        #expect(!model.isExplanationPresented)
    }

    // MARK: 首页邀请

    @Test func homeInviteIsRecordedOnFirstAppearanceAndAskedOnlyOnce() throws {
        let (model, _) = try makeModel()
        #expect(!model.showsHomeInvite)
        model.showHomeInviteIfEligible()
        #expect(model.showsHomeInvite)
        #expect(storedRecord?.hasShownHomeInvite == true)  // 出现就记下，不等点选
        model.showHomeInviteIfEligible()  // 卡片重新出现：本次运行照样显示
        #expect(model.showsHomeInvite)

        let (relaunched, _) = try makeModel()  // 第二次启动
        relaunched.showHomeInviteIfEligible()
        #expect(!relaunched.showsHomeInvite)
    }

    @Test func homeInviteHidesAfterNotNow() throws {
        let (model, _) = try makeModel()
        model.showHomeInviteIfEligible()
        model.dismissHomeInvite()
        #expect(!model.showsHomeInvite)
        model.showHomeInviteIfEligible()
        #expect(!model.showsHomeInvite)
        #expect(!model.isExplanationPresented)
    }

    @Test func homeInviteNotShownWhenAReminderIsOnOrInTestHost() throws {
        let (enabled, _) = try makeModel(reminders: WeatherReminderSettings(precipitationEnabled: true))
        enabled.showHomeInviteIfEligible()
        #expect(!enabled.showsHomeInvite)
        #expect(storedRecord?.hasShownHomeInvite != true)  // 没出现就不记

        let (testHost, _) = try makeModel(suppressesHomeInvite: true)
        testHost.showHomeInviteIfEligible()
        #expect(!testHost.showsHomeInvite)
        #expect(storedRecord?.hasShownHomeInvite != true)
    }

    @Test func homeInviteAcceptRunsTheSameConsentFlow() async throws {
        let (model, weather) = try makeModel(status: .notDetermined, grants: true)
        model.showHomeInviteIfEligible()
        await model.acceptHomeInvite()
        #expect(!model.showsHomeInvite)
        #expect(model.isExplanationPresented)
        #expect(model.pendingKind == .precipitation)
        #expect(center.authorizationRequests == 0)

        await model.confirmExplanation()
        #expect(weather.settings.reminders.precipitationEnabled)
        #expect(!model.showsHomeInvite)
    }

    // MARK: 设置值

    @Test func settingsWriteDailyLimitQuietHoursAndMorningTime() async throws {
        let (model, weather) = try makeModel(status: .authorized)
        await model.setDailyLimit(3).value
        await model.setMorningTime(WeatherTestDates.date(2026, 11, 16, 6, 45)).value
        await model.setQuietHoursStart(WeatherTestDates.date(2026, 11, 16, 23)).value
        await model.setQuietHoursEnd(WeatherTestDates.date(2026, 11, 17, 7, 15)).value

        let reminders = weather.settings.reminders
        #expect(reminders.dailyLimit == 3)
        #expect(reminders.morningTime == WeatherReminderTimeOfDay(hour: 6, minute: 45))
        #expect(reminders.quietHoursStart == WeatherReminderTimeOfDay(hour: 23, minute: 0))
        #expect(reminders.quietHoursEnd == WeatherReminderTimeOfDay(hour: 7, minute: 15))
        #expect(reminders.quietHoursText == "23:00 – 次日 7:15")
        #expect(!reminders.hasAnyEnabled)  // 改设置不打开任何提醒
        #expect(makeWeather().settings.reminders == reminders)  // 写进了天气设置，下次启动读得到
        // 时间选择器显示的就是存下的时刻。
        #expect(model.timeOfDay(from: model.pickerDate(for: reminders.morningTime)) == reminders.morningTime)
    }

    @Test func defaultsAndTexts() {
        let reminders = WeatherReminderSettings()
        #expect(!reminders.hasAnyEnabled)
        #expect(reminders.dailyLimit == 2)
        #expect(reminders.morningTime.displayText == "7:30")
        #expect(reminders.quietHoursText == "22:00 – 次日 8:00")

        var daytime = reminders
        daytime.quietHoursStart = WeatherReminderTimeOfDay(hour: 13, minute: 0)
        daytime.quietHoursEnd = WeatherReminderTimeOfDay(hour: 15, minute: 5)
        #expect(daytime.quietHoursText == "13:00 – 15:05")
        daytime.quietHoursEnd = daytime.quietHoursStart
        #expect(daytime.quietHoursText == nil)
    }

    #if DEBUG_PANEL
    @Test func demoHooksParse() {
        #expect(AppDemoScreen.parse("weatherReminderConsent") == .weatherReminderConsent)
        #expect(AppDemoScreen.parse("weatherHome:light-rain") == .weatherHome(.init(category: .lightRain, isNight: false)))
        #expect(
            AppDemoScreen.parse("weatherHome:light-rain:invite")
                == .weatherHome(.init(category: .lightRain, isNight: false, forcesReminderInvite: true))
        )
        #expect(
            AppDemoScreen.parse("weatherHome:light-rain:night:invite")
                == .weatherHome(.init(category: .lightRain, isNight: true, forcesReminderInvite: true))
        )
        #expect(AppDemoScreen.parse("weatherHome:light-rain:invite:night") == nil)
    }
    #endif
}
