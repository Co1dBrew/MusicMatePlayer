import CoreGraphics
import Foundation
import MusicMateCore
import Testing
@testable import MusicMate

/// 首页天气卡片显示什么、取图回退、“未来 12 小时”取数（FR-WX-03）。
@MainActor
struct WeatherCardContentTests {
    private let shanghai = WeatherLocation(displayName: "上海", latitude: 31.2304, longitude: 121.4737)

    private func snapshot(category: WeatherCategory = .lightRain, isDaylight: Bool = true) -> WeatherSnapshot {
        let now = WeatherTestDates.date(2026, 11, 16, 9, 20)
        return WeatherSnapshot(
            locationKey: "31.23,121.47",
            fetchedAt: now,
            current: WeatherCurrent(
                date: now, condition: .drizzle, category: category, isDaylight: isDaylight,
                temperature: 14.2, apparentTemperature: 13
            ),
            hourly: [],
            daily: []
        )
    }

    private var today: WeatherDailyForecast {
        WeatherDailyForecast(
            date: WeatherTestDates.date(2026, 11, 16, 0), condition: .drizzle,
            highTemperature: 16, lowTemperature: 11, sunrise: nil, sunset: nil,
            precipitationChance: 0.6, snowfallAmount: nil
        )
    }

    private func resolve(
        _ state: WeatherState,
        location: WeatherLocationSetting,
        today: WeatherDailyForecast? = nil,
        scene: WeatherScene? = nil
    ) -> WeatherCardContent {
        WeatherCardContent.resolve(state: state, location: location, today: today, scene: scene)
    }

    // MARK: 卡片显示什么

    @Test func availableShowsWeatherWithScenePlayButton() {
        let content = resolve(.available(snapshot()), location: .manual(shanghai), today: today, scene: .rainy)
        guard case let .weather(summary) = content else {
            Issue.record("有天气时应显示天气内容，实际为 \(content)")
            return
        }
        #expect(summary.cityName == "上海")
        #expect(summary.conditionText == "小雨")
        #expect(summary.temperature == 14.2)
        #expect(summary.highTemperature == 16)
        #expect(summary.lowTemperature == 11)
        #expect(summary.playTitle == "播放 · 雨天")
        #expect(summary.highLowText() != nil)
        #expect(summary.accessibilityText().hasPrefix("上海，小雨，"))
    }

    @Test func availableWithoutSceneOrTodayOmitsThem() {
        let content = resolve(.available(snapshot()), location: .currentLocation)
        guard case let .weather(summary) = content else {
            Issue.record("有天气时应显示天气内容，实际为 \(content)")
            return
        }
        #expect(summary.cityName == "当前位置")
        #expect(summary.playTitle == nil)
        #expect(summary.highLowText() == nil)
    }

    @Test func noLocationShowsInvite() {
        #expect(resolve(.unavailable(.noLocation), location: .none) == .noLocation)
        #expect(resolve(.unavailable(.noLocation), location: .currentLocation) == .noLocation)
        // 位置未设置、启动时还没取过：直接显示邀请，不先闪占位。
        #expect(resolve(.idle, location: .none) == .noLocation)
    }

    @Test func offlineOrFailedHidesCard() {
        #expect(resolve(.unavailable(.offline), location: .manual(shanghai)) == .hidden)
        #expect(resolve(.unavailable(.failed), location: .manual(shanghai)) == .hidden)
        #expect(resolve(.unavailable(.offline), location: .currentLocation) == .hidden)
    }

    @Test func firstLoadShowsPlaceholder() {
        #expect(resolve(.loading, location: .manual(shanghai)) == .placeholder)
        #expect(resolve(.idle, location: .currentLocation) == .placeholder)
    }

    // MARK: 取图

    @Test func artworkFallsBackFromNightToDayThenUnavailable() {
        let assets: Set<String> = ["weather-clear-day", "weather-clear-night", "weather-light-rain-day", "weather-unavailable"]
        #expect(WeatherArtworkName.resolve(category: .clear, isDaylight: false, exists: assets.contains) == "weather-clear-night")
        #expect(WeatherArtworkName.resolve(category: .lightRain, isDaylight: false, exists: assets.contains) == "weather-light-rain-day")
        #expect(WeatherArtworkName.resolve(category: .lightRain, isDaylight: true, exists: assets.contains) == "weather-light-rain-day")
        #expect(WeatherArtworkName.resolve(category: .snow, isDaylight: false, exists: assets.contains) == "weather-unavailable")
        #expect(WeatherArtworkName.resolve(category: .snow, isDaylight: true, exists: { _ in false }) == "weather-unavailable")
        #expect(WeatherArtworkName.resolve(category: nil, isDaylight: true, exists: assets.contains) == "weather-unavailable")
    }

    @Test func bundledArtworkCoversEveryCategory() {
        // App 里的占位图：每个类别都有白天版；夜间缺图时用白天版，不会落到通用图。
        for category in WeatherCategory.allCases {
            let day = WeatherArtwork.imageName(category: category, isDaylight: true)
            #expect(WeatherArtworkName.resolve(category: category, isDaylight: true) == day)
            #expect(WeatherArtworkName.resolve(category: category, isDaylight: false) != WeatherArtwork.unavailableImageName)
        }
        #expect(WeatherArtworkName.resolve(category: .clear, isDaylight: false) == "weather-clear-night")
        #expect(WeatherArtworkName.resolve(category: .fog, isDaylight: false) == "weather-fog-day")
        #expect(WeatherArtworkName.assetExists(WeatherArtwork.unavailableImageName))
    }

    // MARK: 未来 12 小时

    @Test func hourlyStripStartsAtCurrentHourAndTakesTwelve() {
        let calendar = WeatherTestDates.calendar
        let midnight = WeatherTestDates.date(2026, 11, 16, 0)
        let hours = (0..<24).map { offset in
            WeatherHourlyForecast(
                date: midnight.addingTimeInterval(Double(offset) * 3600), condition: .clear, isDaylight: true,
                temperature: Double(offset), apparentTemperature: Double(offset),
                precipitationChance: 0, precipitationAmount: nil
            )
        }
        let entries = WeatherHourlyStrip.entries(
            from: hours.reversed(), now: WeatherTestDates.date(2026, 11, 16, 9, 40), calendar: calendar
        )
        #expect(entries.count == 12)
        #expect(entries.first?.date == WeatherTestDates.date(2026, 11, 16, 9))
        #expect(entries.last?.date == WeatherTestDates.date(2026, 11, 16, 20))

        // 剩下不够 12 个时有几个取几个。
        let late = WeatherHourlyStrip.entries(from: hours, now: WeatherTestDates.date(2026, 11, 16, 18, 5), calendar: calendar)
        #expect(late.count == 6)
        #expect(late.first?.date == WeatherTestDates.date(2026, 11, 16, 18))
    }

    // MARK: 尺寸

    @Test func cardAspectRatioStaysBetween16By9And3By1() {
        for width: CGFloat in [200, 320, 370, 402, 600, 1000] {
            let ratio = width / WeatherCardMetrics.imageHeight(forWidth: width)
            #expect(ratio >= 16.0 / 9.0 - 0.001)
            #expect(ratio <= 3.001)
        }
        #expect(WeatherCardMetrics.imageHeight(forWidth: 0) == WeatherCardMetrics.preferredHeight)
    }

    // MARK: 截图钩子

    #if DEBUG_PANEL
    @Test func weatherDemoScreensParse() {
        typealias Condition = AppDemoScreen.WeatherDemoCondition
        #expect(AppDemoScreen.parse("weatherHome:light-rain") == .weatherHome(Condition(category: .lightRain, isNight: false)))
        #expect(AppDemoScreen.parse("weatherHome:clear:night") == .weatherHome(Condition(category: .clear, isNight: true)))
        #expect(AppDemoScreen.parse("weatherHome:noLocation") == .weatherHome(nil))
        #expect(AppDemoScreen.parse("weatherHome:rain") == nil)
        #expect(AppDemoScreen.parse("weatherHome:clear:day") == nil)
        #expect(AppDemoScreen.parse("weatherMusic") == .weatherMusic)
        #expect(AppDemoScreen.parse("weatherSettings") == .weatherSettings)
    }
    #endif
}
