import Foundation
import Testing
@testable import MusicMateCore

/// 小组件（FR-WX-13）各状态、各尺寸显示的文字与点按深链，时间线怎么排；R14：只有中尺寸显示数值。
struct WeatherWidgetContentTests {
    private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private let zh = Locale(identifier: "zh_CN")
    typealias Content = WeatherWidgetContent

    private func entry(
        _ scene: WeatherScene = .rainy, category: WeatherCategory = .lightRain, temperature: Double = 17.6,
        at offset: TimeInterval = 0
    ) -> WeatherWidgetSnapshot.Entry {
        WeatherWidgetSnapshot.Entry(
            date: now.addingTimeInterval(offset), category: category, isDaylight: true, temperature: temperature,
            scene: scene, artworkName: "weather-\(category.rawValue)-day"
        )
    }

    // MARK: - 有天气

    @Test func mediumShowsTemperatureConditionPlayAndAttribution() {
        let content = Content(state: .weather(entry()), family: .medium, locale: zh)
        #expect(content.headline == "18°")
        #expect(content.detail == "小雨")
        #expect(content.actionText == "播放 · 雨天")
        #expect(content.showsAttribution)
        #expect(!content.showsPlaySymbol)
        #expect(content.symbolName == nil)
        #expect(content.artworkName == "weather-light-rain-day")
        #expect(content.tapURL == MusicMateDeepLink.playScene(.rainy).url)
        #expect(content.accessibilityLabel == "小雨，18°，雨天，点按播放适合雨天的歌")
    }

    @Test func smallShowsSceneNameAndPlaySymbolOnly() {
        let content = Content(state: .weather(entry()), family: .small, locale: zh)
        #expect(content.headline == "雨天")
        #expect(content.detail == nil)
        #expect(content.actionText == nil)
        #expect(content.showsPlaySymbol)
        #expect(!content.showsAttribution)
        #expect(content.symbolName == nil)
        #expect(content.artworkName == "weather-light-rain-day")
        #expect(content.tapURL == MusicMateDeepLink.playScene(.rainy).url)
        #expect(content.accessibilityLabel == "雨天，点按播放适合雨天的歌")
    }

    @Test func lockScreenShowsSceneIconAndName() {
        let circular = Content(state: .weather(entry(.cold, category: .clear, temperature: -3)), family: .circular, locale: zh)
        #expect(circular.symbolName == "thermometer.snowflake")
        #expect(circular.headline == "寒冷")
        #expect(circular.detail == nil)
        #expect(circular.artworkName == nil)
        #expect(!circular.showsPlaySymbol && !circular.showsAttribution && circular.actionText == nil)
        #expect(circular.accessibilityLabel == "寒冷，点按播放适合寒冷天气的歌")
        #expect(circular.tapURL == MusicMateDeepLink.playScene(.cold).url)

        let rectangular = Content(state: .weather(entry()), family: .rectangular, locale: zh)
        #expect(rectangular.symbolName == "cloud.rain")
        #expect(rectangular.headline == "雨天")
        #expect(rectangular.detail == "点按播放")
        #expect(rectangular.artworkName == nil)
        #expect(rectangular.accessibilityLabel == "雨天，点按播放适合雨天的歌")
    }

    /// R14：标识与法律链接只放得下中尺寸，其余尺寸的文字与无障碍描述都不带温度。
    @Test(arguments: WeatherScene.allCases)
    func onlyMediumShowsNumbers(scene: WeatherScene) {
        let state = Content.State.weather(entry(scene, temperature: 23.4))
        for family in Content.Family.allCases {
            let content = Content(state: state, family: family, locale: zh)
            let texts = [content.headline, content.detail, content.actionText, content.accessibilityLabel].compactMap { $0 }
            let showsNumber = texts.contains { $0.contains("23") || $0.contains("°") }
            #expect(showsNumber == (family == .medium), "\(family)")
            #expect(content.showsAttribution == (family == .medium))
            #expect(content.tapURL == MusicMateDeepLink.playScene(scene).url)
            #expect(texts.allSatisfy { !$0.isEmpty })
        }
    }

    @Test func temperatureRoundsWithoutNegativeZero() {
        #expect(Content(state: .weather(entry(temperature: -0.4)), family: .medium, locale: zh).headline == "0°")
        #expect(Content(state: .weather(entry(temperature: -3.6)), family: .medium, locale: zh).headline == "-4°")
        #expect(WeatherTemperatureText.string(celsius: 21.5, locale: zh) == "22°")
    }

    // MARK: - 没有天气

    @Test(arguments: Content.Family.allCases)
    func noLocationAsksToSetLocation(family: Content.Family) {
        let content = Content(state: .noLocation, family: family, locale: zh)
        #expect(content.tapURL == MusicMateDeepLink.weatherHome.url)
        #expect(!content.showsAttribution && !content.showsPlaySymbol && content.actionText == nil)
        #expect(content.accessibilityLabel == "天气与音乐，打开 App 设置天气位置，点按打开 App")
        if family == .circular {
            #expect(content.headline == "设置位置")
            #expect(content.detail == nil)
        } else {
            #expect(content.headline == "天气与音乐")
            #expect(content.detail == "打开 App 设置天气位置")
        }
        #expect(content.symbolName == (family.isHomeScreen ? nil : "location.slash"))
        #expect(content.artworkName == (family.isHomeScreen ? WeatherArtwork.unavailableImageName : nil))
    }

    @Test(arguments: Content.Family.allCases)
    func unavailableSaysWeatherUnavailable(family: Content.Family) {
        let content = Content(state: .unavailable, family: family, locale: zh)
        #expect(content.tapURL == MusicMateDeepLink.weatherHome.url)
        #expect(!content.showsAttribution && !content.showsPlaySymbol && content.actionText == nil)
        #expect(content.accessibilityLabel == "天气与音乐，暂时取不到天气，点按打开 App")
        #expect(content.headline == (family == .circular ? "暂无天气" : "天气与音乐"))
        #expect(content.detail == (family == .circular ? nil : "暂时取不到天气"))
        #expect(content.symbolName == (family.isHomeScreen ? nil : "cloud"))
        #expect(content.artworkName == (family.isHomeScreen ? WeatherArtwork.unavailableImageName : nil))
    }

    // MARK: - 时间线

    @Test func timelineWithoutFileIsUnavailable() {
        #expect(Content.timeline(for: nil, now: now) == [.init(date: now, state: .unavailable)])
        #expect(Content.nextRefreshDate(for: nil, now: now) == now.addingTimeInterval(WeatherWidgetSnapshot.retryInterval))
    }

    @Test func timelineForNoLocationAndUnavailableStatus() {
        #expect(Content.timeline(for: .noLocation(generatedAt: now), now: now) == [.init(date: now, state: .noLocation)])
        #expect(Content.timeline(for: .unavailable(generatedAt: now), now: now) == [.init(date: now, state: .unavailable)])
    }

    @Test func timelineListsEntriesThenUnavailableWhenLastExpires() {
        let entries = [entry(at: -1800), entry(.overcast, category: .cloudy, at: 1800), entry(.overcast, category: .cloudy, at: 5400)]
        let snapshot = WeatherWidgetSnapshot(
            generatedAt: now.addingTimeInterval(-1800), status: .available, entries: entries, legalPageURL: nil
        )
        let items = Content.timeline(for: snapshot, now: now)
        #expect(items.map(\.date) == [-1800, 1800, 5400, 9000].map { now.addingTimeInterval($0) })
        #expect(items.map(\.state) == entries.map { Content.State.weather($0) } + [.unavailable])
        #expect(Content.nextRefreshDate(for: snapshot, now: now) == now.addingTimeInterval(9000))
    }

    @Test func staleTimelineIsUnavailable() {
        let snapshot = WeatherWidgetSnapshot(
            generatedAt: now.addingTimeInterval(-7200), status: .available, entries: [entry(at: -7200)], legalPageURL: nil
        )
        #expect(Content.timeline(for: snapshot, now: now) == [.init(date: now, state: .unavailable)])
    }

    @Test func timelineStartsNowWhenClockWasSetBack() {
        let entries = [entry(at: 600), entry(at: 4200)]
        let snapshot = WeatherWidgetSnapshot(
            generatedAt: now.addingTimeInterval(600), status: .available, entries: entries, legalPageURL: nil
        )
        let items = Content.timeline(for: snapshot, now: now)
        #expect(items.map(\.date) == [0, 4200, 7800].map { now.addingTimeInterval($0) })
        #expect(items.first?.state == .weather(entries[0]))
    }

    @Test func sampleIsDaytimeLightRain() throws {
        guard case let .weather(sample) = Content.sampleState(now: now) else {
            Issue.record("示例应当有天气")
            return
        }
        #expect(sample.date == now)
        #expect(sample.scene == .rainy && sample.category == .lightRain && sample.isDaylight)
        #expect(sample.artworkName == WeatherArtwork.candidateImageNames(category: .lightRain, isDaylight: true).first)
    }

    @Test func sceneSymbolsAreDistinct() {
        #expect(WeatherScene.rainy.symbolName == "cloud.rain")
        #expect(WeatherScene.night.symbolName == "moon.stars")
        #expect(Set(WeatherScene.allCases.map(\.symbolName)).count == WeatherScene.allCases.count)
    }
}
