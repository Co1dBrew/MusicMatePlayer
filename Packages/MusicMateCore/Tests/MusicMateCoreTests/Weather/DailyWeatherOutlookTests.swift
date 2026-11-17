import Foundation
import Testing
@testable import MusicMateCore

/// 夹具：上海时区 2027-01-15 的逐小时预报。
private enum OutlookFixture {
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return calendar
    }()

    /// 当天中午（`day` 传当天任一时刻都行）。
    static let day = date(hour: 12)

    static func date(day: Int = 15, hour: Int, minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2027, month: 1, day: day, hour: hour, minute: minute))!
    }

    static func hour(
        _ hour: Int, _ condition: WeatherConditionCode, apparent: Double = 12, isDaylight: Bool? = nil,
        day: Int = 15, minute: Int = 0
    ) -> WeatherHourlyForecast {
        WeatherHourlyForecast(
            date: date(day: day, hour: hour, minute: minute), condition: condition,
            isDaylight: isDaylight ?? (7 ..< 18).contains(hour), temperature: apparent, apparentTemperature: apparent,
            precipitationChance: 0, precipitationAmount: nil
        )
    }

    /// 8–19 点每小时一条：默认 `base`，`overrides` 里的整点换成指定天气。
    static func daytime(
        _ base: WeatherConditionCode, _ overrides: [Int: WeatherConditionCode] = [:], apparent: Double = 12
    ) -> [WeatherHourlyForecast] {
        (8 ..< 20).map { hour($0, overrides[$0] ?? base, apparent: apparent) }
    }

    static func outlook(
        _ hourly: [WeatherHourlyForecast], config: DailyWeatherOutlookConfig = DailyWeatherOutlookConfig()
    ) -> DailyWeatherOutlook? {
        DailyWeatherOutlook.make(hourly: hourly, day: day, calendar: calendar, config: config)
    }
}

struct DailyWeatherOutlookTests {
    private typealias F = OutlookFixture

    @Test func clearDayIsSunny() throws {
        let outlook = try #require(F.outlook(F.daytime(.clear)))
        #expect(outlook.scene == .sunny)
        #expect(outlook.summary == "今天晴")
        #expect(outlook.firstHalf == .clear)
        #expect(outlook.secondHalf == .clear)
        #expect(outlook.hourCount == 12)
        #expect(outlook.mixWeather == DailyMixWeather(scene: .sunny, summary: "今天晴"))
    }

    @Test func morningRainThenOvercast() throws {
        let outlook = try #require(F.outlook(F.daytime(.cloudy, [8: .rain, 9: .drizzle, 10: .rain])))
        #expect(outlook.scene == .rainy)
        #expect(outlook.summary == "今天小雨转阴")
        #expect(outlook.firstHalf == .lightRain)
        #expect(outlook.secondHalf == .cloudy)
    }

    @Test func oneHourOfRainIsNotRainy() throws {
        let outlook = try #require(F.outlook(F.daytime(.cloudy, [9: .rain])))
        #expect(outlook.scene == .overcast)
        #expect(outlook.summary == "今天阴")
        // 只有 3 条、其中 1 小时雨：雨不参与比较，晴、阴各 1 小时并列，按优先级取晴天（类别并列取声明在前的晴）。
        let short = try #require(F.outlook([F.hour(8, .rain), F.hour(9, .clear), F.hour(10, .cloudy)]))
        #expect(short.scene == .sunny)
        #expect(short.summary == "今天晴")
    }

    @Test func twoHoursOfPrecipitationMakeARainyOrSnowyDay() throws {
        let rain = try #require(F.outlook(F.daytime(.clear, [16: .heavyRain, 17: .thunderstorms])))
        #expect(rain.scene == .rainy)
        #expect(rain.summary == "今天晴转大雨")
        // 雪（含雨夹雪）的小时多于雨：雪天；一样多：雨天。
        let snow = try #require(F.outlook(F.daytime(.cloudy, [8: .rain, 9: .rain, 14: .snow, 15: .snow, 16: .sleet])))
        #expect(snow.scene == .snowy)
        #expect(snow.summary == "今天小雨转雪")
        let even = try #require(F.outlook(F.daytime(.cloudy, [8: .rain, 9: .rain, 14: .snow, 15: .snow])))
        #expect(even.scene == .rainy)
        #expect(even.summary == "今天小雨转雪")
    }

    @Test func textAlwaysNamesTheDaysPrecipitation() throws {
        // 两段各 1 小时雨：两段都没取到雨，小雨放进前段（并列取前段）。
        let split = try #require(F.outlook(F.daytime(.clear, [10: .rain, 15: .rain])))
        #expect(split.scene == .rainy)
        #expect(split.summary == "今天小雨转晴")
        // 前段雪多于雨（取雪）、后段 1 小时雨（取阴）；全天雨雪各 2 小时算雨天，前段改写小雨。
        let mixed = try #require(F.outlook(F.daytime(.cloudy, [8: .snow, 9: .snow, 10: .rain, 15: .rain])))
        #expect(mixed.scene == .rainy)
        #expect(mixed.summary == "今天小雨转阴")
    }

    @Test func onlyEightToEightOfThatDayCounts() throws {
        let noise = [
            F.hour(7, .rain), F.hour(7, .rain, minute: 59), F.hour(20, .rain), F.hour(23, .rain),
            F.hour(9, .rain, day: 14), F.hour(10, .rain, day: 16), F.hour(11, .rain, day: 16),
        ]
        let outlook = try #require(F.outlook(noise + F.daytime(.clear)))
        #expect(outlook.hourCount == 12)
        #expect(outlook.scene == .sunny)
        #expect(outlook.summary == "今天晴")
        // 19 点多开始的仍算。
        let late = try #require(F.outlook(F.daytime(.clear) + [F.hour(19, .rain, minute: 30), F.hour(19, .rain, minute: 59)]))
        #expect(late.hourCount == 14)
        #expect(late.scene == .rainy)
        #expect(late.summary == "今天晴转小雨")
    }

    @Test func fewerThanThreeHoursGivesNothing() {
        #expect(F.outlook([]) == nil)
        #expect(F.outlook([F.hour(9, .rain), F.hour(10, .rain)]) == nil)
        #expect(F.outlook([F.hour(6, .clear), F.hour(7, .clear), F.hour(20, .clear), F.hour(9, .clear, day: 16)]) == nil)
        var config = DailyWeatherOutlookConfig()
        config.minimumHours = 2
        #expect(F.outlook([F.hour(9, .rain), F.hour(10, .rain)], config: config)?.scene == .rainy)
    }

    @Test func generatedLateUsesTheRemainingHours() throws {
        let hourly = (15 ..< 20).map { F.hour($0, [16, 17].contains($0) ? .heavyRain : .cloudy) }
        let outlook = try #require(F.outlook(hourly))
        #expect(outlook.firstHalf == nil)
        #expect(outlook.secondHalf == .heavyRain)
        #expect(outlook.scene == .rainy)
        #expect(outlook.summary == "今天大雨")
        let calm = try #require(F.outlook((15 ..< 20).map { F.hour($0, .mostlyCloudy) }))
        #expect(calm.scene == .overcast)
        #expect(calm.summary == "今天阴")
    }

    @Test func timeOfDayScenesNeverBecomeTheDaysScene() throws {
        // 天黑、体感 30°C：每小时只看天气，晴就是晴天（不是夜晚、闷热夜晚）。
        let dark = (8 ..< 20).map { F.hour($0, .clear, apparent: 30, isDaylight: false) }
        #expect(try #require(F.outlook(dark)).scene == .sunny)
        let timeScenes: [WeatherScene] = [.earlyMorning, .sunset, .night, .muggyNight]
        for condition in WeatherConditionCode.allCases {
            for apparent in [-5.0, 12, 30] {
                let hourly = (8 ..< 20).map {
                    F.hour($0, condition, apparent: apparent, isDaylight: (9 ..< 17).contains($0))
                }
                let scene = try #require(F.outlook(hourly)).scene
                #expect(!timeScenes.contains(scene), "\(condition) \(apparent)")
            }
        }
        // 体感 ≤ 0°C 的晴天是寒冷（天气类情境，可以是当天情境），文字仍写天气。
        let cold = try #require(F.outlook(F.daytime(.clear, apparent: -3)))
        #expect(cold.scene == .cold)
        #expect(cold.summary == "今天晴")
    }

    @Test func forecastNamesAreShortAndDistinct() {
        let names = WeatherCategory.allCases.map(\.forecastName)
        #expect(names == ["晴", "晴间多云", "阴", "雾", "小雨", "大雨", "雷阵雨", "雪", "雨夹雪", "大风"])
        #expect(Set(names).count == names.count)
    }
}
