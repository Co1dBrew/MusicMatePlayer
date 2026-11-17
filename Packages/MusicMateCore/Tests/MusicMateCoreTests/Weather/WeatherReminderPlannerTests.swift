import Foundation
import Testing
@testable import MusicMateCore

struct WeatherReminderPlannerTests {
    /// 固定时区（无夏令时）；日期都在 2026-11-16 至 11-19。
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return calendar
    }()

    private func at(_ hour: Int, _ minute: Int = 0, day: Int = 17, month: Int = 11, year: Int = 2026) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    private func hours(
        _ range: ClosedRange<Int>, day: Int = 17, _ condition: WeatherConditionCode
    ) -> [Date: WeatherConditionCode] {
        Dictionary(uniqueKeysWithValues: range.map { (at($0, day: day), condition) })
    }

    /// `wet(i)` 为 true 的第 i 分钟在下（强度 1.2 毫米 / 小时、概率 90%）。
    private func minuteForecast(from start: Date, count: Int = 60, wet: (Int) -> Bool) -> [WeatherMinuteForecast] {
        (0..<count).map { index in
            let isWet = wet(index)
            return WeatherMinuteForecast(
                date: start.addingTimeInterval(Double(index) * 60),
                precipitationIntensity: isWet ? 1.2 : 0, precipitationChance: isWet ? 0.9 : 0.05
            )
        }
    }

    /// 11-16 00:00 起 72 小时的逐小时预报（默认多云、不降水，7–16 点为白天）；11-16 至 11-19 的逐日预报
    /// （默认多云、最高 15°，日出 6:40、日落 17:05）。
    private func snapshot(
        now: Date,
        hourly conditions: [Date: WeatherConditionCode] = [:],
        chance: [Date: Double] = [:],
        highs: [Int: Double] = [:],
        dailyConditions: [Int: WeatherConditionCode] = [:],
        current: WeatherConditionCode = .cloudy,
        minutes: [WeatherMinuteForecast]? = nil,
        sunsets: Bool = true
    ) -> WeatherSnapshot {
        let start = at(0, day: 16)
        let hourly = (0..<72).map { offset in
            let date = start.addingTimeInterval(Double(offset) * 3600)
            return WeatherHourlyForecast(
                date: date, condition: conditions[date] ?? .cloudy,
                isDaylight: (7..<17).contains(calendar.component(.hour, from: date)),
                temperature: 12, apparentTemperature: 12, precipitationChance: chance[date] ?? 0, precipitationAmount: nil
            )
        }
        let daily = (16...19).map { day in
            WeatherDailyForecast(
                date: at(0, day: day), condition: dailyConditions[day] ?? .cloudy, highTemperature: highs[day] ?? 15,
                lowTemperature: 8, sunrise: sunsets ? at(6, 40, day: day) : nil,
                sunset: sunsets ? at(17, 5, day: day) : nil, precipitationChance: 0, snowfallAmount: nil
            )
        }
        return WeatherSnapshot(
            locationKey: "test", fetchedAt: now,
            current: WeatherCurrent(date: now, condition: current, isDaylight: true, temperature: 12, apparentTemperature: 12),
            hourly: hourly, daily: daily, minutes: minutes
        )
    }

    private func enabled(_ kinds: WeatherReminderKind..., limit: Int = 3) -> WeatherReminderSettings {
        var settings = WeatherReminderSettings(dailyLimit: limit)
        for kind in kinds { settings.setEnabled(true, for: kind) }
        return settings
    }

    private func plan(
        _ snapshot: WeatherSnapshot,
        _ settings: WeatherReminderSettings,
        now: Date,
        yesterdayHigh: Double? = nil,
        lastSnowSeasonKey: String? = nil,
        latitude: Double? = 39.9,
        history: [WeatherReminderRecord] = [],
        config: WeatherReminderConfig = WeatherReminderConfig()
    ) -> [PlannedWeatherReminder] {
        WeatherReminderPlanner.plan(
            snapshot: snapshot, yesterdayHigh: yesterdayHigh, lastSnowSeasonKey: lastSnowSeasonKey, latitude: latitude,
            settings: settings, history: history, now: now, calendar: calendar, config: config
        )
    }

    // MARK: 设置

    @Test func settingsDefaultToAllOffAndDecodeMissingFields() throws {
        let defaults = WeatherReminderSettings()
        #expect(WeatherReminderKind.allCases.allSatisfy { !defaults.isEnabled($0) })
        #expect(!defaults.hasAnyEnabled)
        #expect(defaults.morningTime == WeatherReminderTimeOfDay(hour: 7, minute: 30))
        #expect(defaults.dailyLimit == 2)
        #expect(defaults.quietHoursStart == WeatherReminderTimeOfDay(hour: 22, minute: 0))
        #expect(defaults.quietHoursEnd == WeatherReminderTimeOfDay(hour: 8, minute: 0))

        let decoder = JSONDecoder()
        #expect(try decoder.decode(WeatherReminderSettings.self, from: Data("{}".utf8)) == defaults)
        let json = #"{"precipitationEnabled":true,"sunsetEnabled":"yes","dailyLimit":7,"morningTime":{"hour":6,"minute":45}}"#
        let partial = try decoder.decode(WeatherReminderSettings.self, from: Data(json.utf8))
        #expect(partial.precipitationEnabled)
        #expect(!partial.sunsetEnabled)
        #expect(partial.dailyLimit == 3)
        #expect(partial.morningTime == WeatherReminderTimeOfDay(hour: 6, minute: 45))
        #expect(partial.quietHoursEnd == defaults.quietHoursEnd)

        var custom = WeatherReminderSettings(sunsetEnabled: true, dailyLimit: 1)
        custom.quietHoursStart = WeatherReminderTimeOfDay(hour: 23, minute: 15)
        #expect(try decoder.decode(WeatherReminderSettings.self, from: JSONEncoder().encode(custom)) == custom)
        custom.dailyLimit = 0
        #expect(custom.dailyLimit == 1)
        custom.setEnabled(true, for: .morningGreeting)
        #expect(custom.isEnabled(.morningGreeting) && custom.hasAnyEnabled)
    }

    @Test func quietHoursAreHalfOpenAndMayCrossMidnight() {
        let settings = WeatherReminderSettings()
        for (hour, minute, quiet) in [(21, 59, false), (22, 0, true), (23, 59, true), (0, 0, true), (7, 59, true),
                                      (8, 0, false), (12, 0, false)] {
            #expect(settings.isInQuietHours(at(hour, minute), calendar: calendar) == quiet, "\(hour):\(minute)")
        }
        var daytime = WeatherReminderSettings()
        daytime.quietHoursStart = WeatherReminderTimeOfDay(hour: 13, minute: 0)
        daytime.quietHoursEnd = WeatherReminderTimeOfDay(hour: 15, minute: 0)
        #expect(daytime.isInQuietHours(at(14), calendar: calendar))
        #expect(!daytime.isInQuietHours(at(23), calendar: calendar))
        var none = WeatherReminderSettings()
        none.quietHoursEnd = none.quietHoursStart
        #expect(!none.hasQuietHours)
        #expect(!none.isInQuietHours(at(23), calendar: calendar))
    }

    @Test func nothingWhenAllKindsOff() {
        let rich = snapshot(now: at(6), hourly: hours(10...12, .rain).merging(hours(13...17, .clear)) { $1 }, highs: [17: 15])
        #expect(plan(rich, WeatherReminderSettings(), now: at(6), yesterdayHigh: 25).isEmpty)
        let everything = enabled(.precipitation, .weatherChange, .sunset, .morningGreeting)
        #expect(!plan(rich, everything, now: at(6), yesterdayHigh: 25).isEmpty)
    }

    // MARK: 降水

    @Test func minutelyPrecipitationThirtyMinutesAhead() throws {
        let now = at(10)
        let result = plan(snapshot(now: now, minutes: minuteForecast(from: now) { $0 >= 45 }), enabled(.precipitation), now: now)
        #expect(result.count == 1)
        let reminder = try #require(result.first)
        #expect(reminder.trigger == .precipitationMinutely)
        #expect(reminder.kind == .precipitation)
        #expect(reminder.fireDate == at(10, 15))
        #expect(reminder.id == "weather.precipitation.202611171015")
        #expect(reminder.scene == .rainy)
        #expect(reminder.title == "要下雨了")
        #expect(reminder.body == "30 分钟后有雨，给你准备了雨天的歌")
        #expect(reminder.snowSeasonKey == nil)
    }

    @Test func minutelyPrecipitationImmediateUnderThirtyAndNoneUnderFifteen() {
        let now = at(10)
        func reminders(rainFromMinute start: Int, count: Int = 60) -> [PlannedWeatherReminder] {
            let minutes = minuteForecast(from: now, count: count) { $0 >= start }
            return plan(snapshot(now: now, minutes: minutes), enabled(.precipitation), now: now)
        }
        let soon = reminders(rainFromMinute: 20)
        #expect(soon.map(\.fireDate) == [at(10, 1)])
        #expect(soon.first?.body == "19 分钟后有雨，给你准备了雨天的歌")
        #expect(reminders(rainFromMinute: 15).map(\.fireDate) == [at(10, 1)])
        #expect(reminders(rainFromMinute: 14).isEmpty)
        // 已经在下：不是“开始”。
        #expect(reminders(rainFromMinute: 0).isEmpty)
        // 60 分钟以后才开始的不算（逐分钟有 90 分钟）。
        #expect(reminders(rainFromMinute: 70, count: 90).isEmpty)
    }

    @Test func minutelySnowUsesSnowWordingAndScene() throws {
        let now = at(10)
        let s = snapshot(now: now, hourly: [at(10): .snow], minutes: minuteForecast(from: now) { $0 >= 40 })
        let reminder = try #require(plan(s, enabled(.precipitation), now: now).first)
        #expect(reminder.fireDate == at(10, 10))
        #expect(reminder.title == "要下雪了")
        #expect(reminder.body == "30 分钟后有雪，给你准备了雪天的歌")
        #expect(reminder.scene == .snowy)
    }

    @Test func hourlyPrecipitationFifteenMinutesBeforeTheHour() {
        let now = at(10)
        let rain = plan(snapshot(now: now, hourly: hours(15...16, .heavyRain)), enabled(.precipitation), now: now)
        #expect(rain.map(\.fireDate) == [at(14, 45)])
        #expect(rain.first?.trigger == .precipitationHourly)
        #expect(rain.first?.body == "15 点前后可能下雨，给你准备了雨天的歌")
        let snow = plan(snapshot(now: now, hourly: [at(15): .snow]), enabled(.precipitation), now: now)
        #expect(snow.first?.body == "15 点前后可能下雪，给你准备了雪天的歌")
        #expect(snow.first?.scene == .snowy)

        // 多云但降水概率 ≥ 50% 也算；阈值可调。
        #expect(plan(snapshot(now: now, chance: [at(15): 0.6]), enabled(.precipitation), now: now).map(\.fireDate)
            == [at(14, 45)])
        #expect(plan(snapshot(now: now, chance: [at(15): 0.4]), enabled(.precipitation), now: now).isEmpty)
        var config = WeatherReminderConfig()
        config.hourlyPrecipitationChanceThreshold = 0.3
        #expect(plan(snapshot(now: now, chance: [at(15): 0.4]), enabled(.precipitation), now: now, config: config).count == 1)

        // 逐分钟这一小时都不下：之后的按逐小时。
        let dryMinutes = minuteForecast(from: now) { _ in false }
        let fallback = plan(snapshot(now: now, hourly: [at(15): .rain], minutes: dryMinutes), enabled(.precipitation), now: now)
        #expect(fallback.map(\.trigger) == [.precipitationHourly])

        // 第一场的提醒时刻已过（14:50 才排）：不补，只排下一场。
        let later = plan(
            snapshot(now: at(14, 50), hourly: [at(15): .rain, at(21): .rain]), enabled(.precipitation), now: at(14, 50)
        )
        #expect(later.map(\.fireDate) == [at(20, 45)])
    }

    // MARK: 天气变化

    @Test func temperatureChangeAtFirstAllowedMoment() throws {
        let s = snapshot(now: at(6), highs: [17: 15])
        let drop = plan(s, enabled(.weatherChange), now: at(6), yesterdayHigh: 25)
        #expect(drop.count == 1)
        let reminder = try #require(drop.first)
        #expect(reminder.trigger == .temperatureDrop)
        #expect(reminder.fireDate == at(8))  // 免打扰结束时
        #expect(reminder.title == "明显降温")
        #expect(reminder.body == "今天最高 15°，比昨天低 10°，给你准备了清晨的歌")
        #expect(plan(s, enabled(.weatherChange), now: at(6), yesterdayHigh: 7).map(\.trigger) == [.temperatureRise])
        #expect(plan(s, enabled(.weatherChange), now: at(6), yesterdayHigh: 23).map(\.trigger) == [.temperatureDrop])
        #expect(plan(s, enabled(.weatherChange), now: at(6), yesterdayHigh: 22.5).isEmpty)
        #expect(plan(s, enabled(.weatherChange), now: at(6), yesterdayHigh: nil).isEmpty)

        // 8:00 已过：now + 1 分钟。
        #expect(plan(s, enabled(.weatherChange), now: at(10), yesterdayHigh: 25).map(\.fireDate) == [at(10, 1)])
        // 当天已经发过（隔了 6 小时以上也不再发）。
        let sent = WeatherReminderRecord(reminder)
        #expect(plan(s, enabled(.weatherChange), now: at(15), yesterdayHigh: 25, history: [sent]).isEmpty)

        // 明天比今天低 10°：明早 8:00 那条在 24 小时内，先排上。
        let tomorrow = plan(snapshot(now: at(20), highs: [17: 15, 18: 5]), enabled(.weatherChange), now: at(20))
        #expect(tomorrow.map(\.fireDate) == [at(8, day: 18)])
        #expect(tomorrow.first?.body.hasPrefix("今天最高 5°，比昨天低 10°") == true)
    }

    @Test func firstSnowOfTheSeason() throws {
        let now = at(10)
        let s = snapshot(now: now, hourly: hours(15...16, .snow))
        let first = plan(s, enabled(.weatherChange), now: now)
        #expect(first.count == 1)
        let reminder = try #require(first.first)
        #expect(reminder.trigger == .firstSnow)
        #expect(reminder.fireDate == at(14, 30))
        #expect(reminder.scene == .snowy)
        #expect(reminder.snowSeasonKey == "N2026")
        #expect(reminder.title == "入冬后第一场雪")
        #expect(reminder.body == "15 点前后可能下雪，给你准备了雪天的歌")

        #expect(plan(s, enabled(.weatherChange), now: now, lastSnowSeasonKey: "N2026").isEmpty)
        #expect(plan(s, enabled(.weatherChange), now: now, lastSnowSeasonKey: "N2025").count == 1)
        // 南半球的 11 月不在雪季：不算入冬首雪。
        #expect(plan(s, enabled(.weatherChange), now: now, latitude: -33.9).isEmpty)
        // 已经在下雪。
        let snowing = snapshot(now: now, hourly: hours(10...16, .snow), current: .snow)
        #expect(plan(snowing, enabled(.weatherChange), now: now).isEmpty)
        // 首雪与同一场雪的降水提醒：只留首雪。
        #expect(plan(s, enabled(.precipitation, .weatherChange), now: now).map(\.trigger) == [.firstSnow])
    }

    @Test func snowSeasonKeyByHemisphere() {
        func key(_ year: Int, _ month: Int, _ day: Int, latitude: Double?) -> String? {
            WeatherReminderPlanner.snowSeasonKey(
                for: at(12, day: day, month: month, year: year), latitude: latitude, calendar: calendar
            )
        }
        #expect(key(2026, 10, 1, latitude: 40) == "N2026")
        #expect(key(2026, 12, 31, latitude: 40) == "N2026")
        #expect(key(2027, 1, 15, latitude: 40) == "N2026")
        #expect(key(2027, 4, 30, latitude: 40) == "N2026")
        #expect(key(2027, 5, 1, latitude: 40) == nil)
        #expect(key(2026, 9, 30, latitude: 40) == nil)
        #expect(key(2027, 2, 1, latitude: nil) == "N2026")  // 不知道纬度按北半球
        #expect(key(2026, 4, 1, latitude: -33.9) == "S2026")
        #expect(key(2026, 7, 15, latitude: -33.9) == "S2026")
        #expect(key(2026, 10, 31, latitude: -33.9) == "S2026")
        #expect(key(2026, 11, 1, latitude: -33.9) == nil)
        #expect(key(2027, 3, 31, latitude: -33.9) == nil)
    }

    @Test func clearingAfterThreeHoursOfPrecipitation() throws {
        let now = at(9)
        let s = snapshot(now: now, hourly: hours(11...13, .rain).merging(hours(14...14, .clear)) { $1 })
        let result = plan(s, enabled(.weatherChange), now: now)
        #expect(result.count == 1)
        let reminder = try #require(result.first)
        #expect(reminder.trigger == .clearing)
        #expect(reminder.fireDate == at(14))
        #expect(reminder.title == "雨后转晴")
        #expect(reminder.body == "下了 3 小时的雨，接下来转晴，给你准备了晴天的歌")
        #expect(reminder.scene == .sunny)

        // 只下了 2 小时；雨后转阴：都不算。
        let short = snapshot(now: now, hourly: hours(12...13, .rain).merging(hours(14...14, .clear)) { $1 })
        #expect(plan(short, enabled(.weatherChange), now: now).isEmpty)
        #expect(plan(snapshot(now: now, hourly: hours(11...13, .rain)), enabled(.weatherChange), now: now).isEmpty)
        // now 之前就开始下的也算进连续时长；少云也算转晴。
        let ongoing = snapshot(now: at(10, 30), hourly: hours(8...10, .rain).merging(hours(11...11, .partlyCloudy)) { $1 })
        #expect(plan(ongoing, enabled(.weatherChange), now: at(10, 30)).map(\.fireDate) == [at(11)])
    }

    // MARK: 日落、早晨问候

    @Test func sunsetOnlyWhenClearOrPartlyCloudy() throws {
        let now = at(12)
        let clear = plan(snapshot(now: now, hourly: hours(16...17, .clear)), enabled(.sunset), now: now)
        #expect(clear.count == 1)
        let reminder = try #require(clear.first)
        #expect(reminder.fireDate == at(16, 50))
        #expect(reminder.kind == .sunset)
        #expect(reminder.scene == .sunset)
        #expect(reminder.body == "17:05 日落，给你准备了日落时分的歌")
        #expect(plan(snapshot(now: now, hourly: hours(16...17, .partlyCloudy)), enabled(.sunset), now: now).count == 1)
        // 日落后那半小时转多云、全天多云、没有日落时间：都不发。
        #expect(plan(snapshot(now: now, hourly: hours(16...16, .clear)), enabled(.sunset), now: now).isEmpty)
        #expect(plan(snapshot(now: now), enabled(.sunset), now: now).isEmpty)
        #expect(plan(snapshot(now: now, hourly: hours(16...17, .clear), sunsets: false), enabled(.sunset), now: now).isEmpty)
    }

    @Test func morningGreetingAtChosenTimeDespiteQuietHours() throws {
        let early = plan(snapshot(now: at(6), highs: [17: 18.4]), enabled(.morningGreeting), now: at(6))
        #expect(early.count == 1)
        let reminder = try #require(early.first)
        #expect(reminder.fireDate == at(7, 30))  // 落在默认免打扰 22:00–8:00 里也照发
        #expect(reminder.title == "早上好")
        #expect(reminder.body == "今天多云 18° · 今日推荐已更新")
        #expect(reminder.scene == .earlyMorning)

        // 今天的已过：排明天的，用明天的预报。
        let late = plan(
            snapshot(now: at(9), highs: [18: 21], dailyConditions: [18: .clear]), enabled(.morningGreeting), now: at(9)
        )
        #expect(late.map(\.fireDate) == [at(7, 30, day: 18)])
        #expect(late.first?.body == "今天晴 21° · 今日推荐已更新")

        var custom = enabled(.morningGreeting)
        custom.morningTime = WeatherReminderTimeOfDay(hour: 6, minute: 45)
        #expect(plan(snapshot(now: at(6)), custom, now: at(6)).map(\.fireDate) == [at(6, 45)])
    }

    // MARK: 免打扰、去重、上限、窗口

    @Test func quietHoursDropWithoutPostponing() {
        // 23 点开始下雨，22:45 在免打扰里：丢弃，也不挪到 8:00。
        #expect(plan(snapshot(now: at(18), hourly: [at(23): .rain]), enabled(.precipitation), now: at(18)).isEmpty)

        var sunset = enabled(.sunset)
        sunset.quietHoursStart = WeatherReminderTimeOfDay(hour: 16, minute: 0)
        sunset.quietHoursEnd = WeatherReminderTimeOfDay(hour: 18, minute: 0)
        #expect(plan(snapshot(now: at(12), hourly: hours(16...17, .clear)), sunset, now: at(12)).isEmpty)

        // 早晨问候不受免打扰限制（自定义 6:00–9:00 也照发 7:30）。
        var morning = enabled(.morningGreeting)
        morning.quietHoursStart = WeatherReminderTimeOfDay(hour: 6, minute: 0)
        morning.quietHoursEnd = WeatherReminderTimeOfDay(hour: 9, minute: 0)
        #expect(plan(snapshot(now: at(5)), morning, now: at(5)).map(\.fireDate) == [at(7, 30)])
    }

    @Test func dailyLimitKeepsHigherPriorityAndCountsHistory() {
        // 今天：早晨问候 7:30、降温 8:00、降水 14:45（15 点有雨）、日落 16:50（16、17 点晴）。
        let now = at(6)
        let s = snapshot(now: now, hourly: hours(15...15, .rain).merging(hours(16...17, .clear)) { $1 }, highs: [17: 15])
        func triggers(limit: Int, history: [WeatherReminderRecord] = []) -> [WeatherReminderTrigger] {
            let settings = enabled(.precipitation, .weatherChange, .sunset, .morningGreeting, limit: limit)
            return plan(s, settings, now: now, yesterdayHigh: 25, history: history).map(\.trigger)
        }
        #expect(triggers(limit: 3) == [.morningGreeting, .temperatureDrop, .precipitationHourly])
        #expect(triggers(limit: 2) == [.temperatureDrop, .precipitationHourly])
        #expect(triggers(limit: 1) == [.precipitationHourly])
        // 今天已发的计入上限；昨天的不算。
        let today = WeatherReminderRecord(kind: .sunset, sentAt: at(0, 30))
        #expect(triggers(limit: 2, history: [today]) == [.precipitationHourly])
        let yesterday = WeatherReminderRecord(kind: .sunset, sentAt: at(18, day: 16))
        #expect(triggers(limit: 2, history: [yesterday]) == [.temperatureDrop, .precipitationHourly])
    }

    @Test func sameKindNotRepeatedWithinSixHours() {
        let now = at(11)
        let s = snapshot(now: now, hourly: [at(15): .rain])  // 14:45 发
        func count(after record: WeatherReminderRecord) -> Int {
            plan(s, enabled(.precipitation), now: now, history: [record]).count
        }
        #expect(count(after: WeatherReminderRecord(kind: .precipitation, sentAt: at(9))) == 0)  // 隔 5 小时 45 分
        #expect(count(after: WeatherReminderRecord(kind: .precipitation, sentAt: at(8, 45))) == 1)  // 恰好 6 小时
        #expect(count(after: WeatherReminderRecord(kind: .sunset, sentAt: at(10))) == 1)  // 别的类不算

        // 本次结果内：8:00 的降温与 13:00 的转晴同属天气变化，只留早的。
        let both = snapshot(now: at(6), hourly: hours(10...12, .rain).merging(hours(13...13, .clear)) { $1 }, highs: [17: 15])
        #expect(plan(both, enabled(.weatherChange), now: at(6), yesterdayHigh: 25).map(\.trigger) == [.temperatureDrop])

        let old = WeatherReminderRecord(kind: .sunset, sentAt: at(16, 50, day: 14))
        let recent = WeatherReminderRecord(kind: .sunset, sentAt: at(16, 50, day: 16))
        #expect(WeatherReminderPlanner.prunedHistory([old, recent], now: now) == [recent])
    }

    @Test func onlyWithinTheNextTwentyFourHours() {
        let s = snapshot(now: at(16, 40), hourly: hours(16...17, .clear).merging(hours(16...17, day: 18, .clear)) { $1 })
        // 16:40 排：今天 16:50 的在窗内；明天 16:50 在 24 小时 10 分之后，不排。
        #expect(plan(s, enabled(.sunset), now: at(16, 40)).map(\.fireDate) == [at(16, 50)])
        // 恰在 16:50：今天的不晚于 now，不排；明天的恰在 24 小时处，排。
        #expect(plan(s, enabled(.sunset), now: at(16, 50)).map(\.fireDate) == [at(16, 50, day: 18)])
    }

    @Test func everyTriggerUsesTheAppsOwnWording() {
        let everything = enabled(.precipitation, .weatherChange, .sunset, .morningGreeting)
        var reminders: [PlannedWeatherReminder] = []
        reminders += plan(
            snapshot(now: at(6), hourly: hours(15...15, .rain).merging(hours(16...17, .clear)) { $1 }, highs: [17: 15]),
            everything, now: at(6), yesterdayHigh: 25
        )
        reminders += plan(
            snapshot(now: at(10), minutes: minuteForecast(from: at(10)) { $0 >= 45 }), enabled(.precipitation), now: at(10)
        )
        reminders += plan(snapshot(now: at(10), hourly: hours(15...16, .snow)), enabled(.weatherChange), now: at(10))
        reminders += plan(
            snapshot(now: at(9), hourly: hours(11...13, .snow).merging(hours(14...14, .clear)) { $1 }),
            enabled(.weatherChange), now: at(9), lastSnowSeasonKey: "N2026"
        )
        reminders += plan(snapshot(now: at(6)), enabled(.weatherChange), now: at(6), yesterdayHigh: 5)
        reminders += plan(snapshot(now: at(12), hourly: hours(16...17, .clear)), enabled(.sunset), now: at(12))

        #expect(Set(reminders.map(\.trigger)) == Set(WeatherReminderTrigger.allCases))
        for reminder in reminders {
            #expect(reminder.id.hasPrefix("weather.\(reminder.kind.rawValue).2026111"), "\(reminder.id)")
            for word in ["预警", "警报", "警告", "气象局", "气象台"] {
                #expect(!reminder.title.contains(word) && !reminder.body.contains(word), "\(reminder.id)")
            }
        }
    }
}
