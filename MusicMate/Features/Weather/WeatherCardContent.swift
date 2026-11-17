import CoreGraphics
import Foundation
import MusicMateCore
import UIKit

// MARK: - 卡片显示什么

/// 首页天气卡片显示什么（1.4 FR-WX-03；纯函数，`WeatherCardContentTests` 覆盖）：
/// - `available` → 天气内容 ``WeatherCardSummary``；
/// - `unavailable(.noLocation)`，或位置未设置时还没取过（启动时的 `idle`）→ 没有位置：邀请选择城市 / 使用当前位置；
/// - `unavailable(.offline | .failed)` → 隐藏（PRD FR-WX-03：天气请求失败时隐藏卡片；E2E-21）；
/// - 设了位置、手上还没有这里的天气（`idle` / `loading`）→ 同尺寸的低调占位：取到后原地换成内容，下面的卡片不跳；失败则收起。
enum WeatherCardContent: Equatable {
    case hidden
    case placeholder
    case noLocation
    case weather(WeatherCardSummary)

    static func resolve(
        state: WeatherState,
        location: WeatherLocationSetting,
        today: WeatherDailyForecast?,
        scene: WeatherScene?
    ) -> WeatherCardContent {
        switch state {
        case let .available(snapshot):
            return .weather(WeatherCardSummary(snapshot: snapshot, location: location, today: today, scene: scene))
        case .unavailable(.noLocation):
            return .noLocation
        case .unavailable(.offline), .unavailable(.failed):
            return .hidden
        case .idle, .loading:
            if case .none = location { return .noLocation }
            return .placeholder
        }
    }
}

/// 天气卡片与“天气与音乐”页顶部的天气内容。温度都是摄氏度，显示时按系统温度单位换算（``WeatherTemperatureText``）。
struct WeatherCardSummary: Equatable {
    /// 手选城市的名字；使用当前位置时为“当前位置”。
    var cityName: String
    var category: WeatherCategory
    var isDaylight: Bool
    var temperature: Double
    /// 今天（包含此刻那天的逐日预报）的最高 / 最低；没有逐日预报时为 nil，不显示。
    var highTemperature: Double?
    var lowTemperature: Double?
    /// 当前最匹配的情境（`WeatherStore.currentScene`，FR-WX-04）；nil 时不显示播放按钮。
    var scene: WeatherScene?

    init(snapshot: WeatherSnapshot, location: WeatherLocationSetting, today: WeatherDailyForecast?, scene: WeatherScene?) {
        cityName = Self.cityName(for: location)
        category = snapshot.current.category
        isDaylight = snapshot.current.isDaylight
        temperature = snapshot.current.temperature
        highTemperature = today?.highTemperature
        lowTemperature = today?.lowTemperature
        self.scene = scene
    }

    static func cityName(for location: WeatherLocationSetting) -> String {
        switch location {
        case let .manual(city): city.displayName
        case .currentLocation, .none: String(localized: "当前位置")
        }
    }

    /// 天气文字，如“小雨”。
    var conditionText: String { category.displayName }

    /// 播放按钮文字“播放 · 雨天”；没有情境时为 nil。
    var playTitle: String? { scene.map(Self.playTitle(for:)) }

    static func playTitle(for scene: WeatherScene) -> String {
        String(localized: "播放 · \(scene.displayName)")
    }

    /// 背景插图名（``WeatherArtworkName``：夜间缺图用白天版，都没有用通用图）。
    func imageName(exists: (String) -> Bool = WeatherArtworkName.assetExists) -> String {
        WeatherArtworkName.resolve(category: category, isDaylight: isDaylight, exists: exists)
    }

    /// “最高 16° 最低 11°”；没有今天的预报时为 nil。
    func highLowText(locale: Locale = .autoupdatingCurrent) -> String? {
        guard let highTemperature, let lowTemperature else { return nil }
        let high = WeatherTemperatureText.string(celsius: highTemperature, locale: locale)
        let low = WeatherTemperatureText.string(celsius: lowTemperature, locale: locale)
        return String(localized: "最高 \(high) 最低 \(low)")
    }

    /// 整卡的无障碍描述：“上海，小雨，14°，最高 16° 最低 11°”。
    func accessibilityText(locale: Locale = .autoupdatingCurrent) -> String {
        let current = WeatherTemperatureText.string(celsius: temperature, locale: locale)
        return [cityName, conditionText, current, highLowText(locale: locale)]
            .compactMap { $0 }
            .joined(separator: "，")
    }
}

// MARK: - 插图

/// 天气插图取图（9A.2、E2E-25）：按 `WeatherArtwork.candidateImageNames` 依次找第一张资源里有的（夜间缺图用白天版），
/// 都没有用通用图 `weather-unavailable`。插图在 `Assets.xcassets/Weather/`，按名字取；设计稿到了同名替换即可，不改代码。
enum WeatherArtworkName {
    static func resolve(
        category: WeatherCategory?,
        isDaylight: Bool,
        exists: (String) -> Bool = WeatherArtworkName.assetExists
    ) -> String {
        WeatherArtwork.candidateImageNames(category: category, isDaylight: isDaylight)
            .first(where: exists) ?? WeatherArtwork.unavailableImageName
    }

    /// App 资源目录里有没有这张图（`UIImage(named:)` 线程安全，不必在主线程）。
    nonisolated static func assetExists(_ name: String) -> Bool {
        UIImage(named: name) != nil
    }
}

// MARK: - 尺寸、温度、逐小时

/// 天气卡片插图区的尺寸（9A.2：卡片在不同设备上裁成 16:9 到 3:1 之间）。
enum WeatherCardMetrics {
    /// 还没量到宽度时的高度，也是 iPhone 竖屏的高度。
    static let preferredHeight: CGFloat = 180

    /// 宽 / 高：宽 ÷ 180（iPhone 竖屏约 1.9–2.2），夹在 16:9 到 3:1 之间（iPad 等宽屏为 3:1，更扁）。
    static func aspectRatio(forWidth width: CGFloat) -> CGFloat {
        min(max(width / preferredHeight, 16.0 / 9.0), 3)
    }

    static func imageHeight(forWidth width: CGFloat) -> CGFloat {
        guard width > 0 else { return preferredHeight }
        return width / aspectRatio(forWidth: width)
    }
}

/// 温度文字：按系统设置的温度单位（摄氏 / 华氏）换算、取整，不带单位字母，如“14°”。
enum WeatherTemperatureText {
    static func string(celsius: Double, locale: Locale = .autoupdatingCurrent) -> String {
        let formatter = MeasurementFormatter()
        formatter.locale = locale
        formatter.unitStyle = .short
        formatter.unitOptions = .temperatureWithoutUnit
        formatter.numberFormatter.maximumFractionDigits = 0
        formatter.numberFormatter.roundingMode = .halfUp
        // 取整后为 0 的负数（如 -0.3）写“0°”，不写“-0°”。
        let value = celsius.rounded() == 0 ? 0 : celsius
        return formatter.string(from: Measurement(value: value, unit: UnitTemperature.celsius))
    }
}

/// “天气与音乐”页的“未来 12 小时”：从当前这个小时（整点，含）起按时间取 `count` 个逐小时预报，不够就有几个取几个。
enum WeatherHourlyStrip {
    static func entries(
        from hourly: [WeatherHourlyForecast],
        now: Date,
        calendar: Calendar = .current,
        count: Int = 12
    ) -> [WeatherHourlyForecast] {
        let start = calendar.dateInterval(of: .hour, for: now)?.start ?? now
        return Array(hourly.filter { $0.date >= start }.sorted { $0.date < $1.date }.prefix(count))
    }
}

// MARK: - 图标

extension WeatherCategory {
    /// 天气图标（SF Symbol，“未来 12 小时”里用 accent 分层渲染）；晴、少云分昼夜。
    func symbolName(isDaylight: Bool) -> String {
        switch self {
        case .clear: isDaylight ? "sun.max.fill" : "moon.stars.fill"
        case .partlyCloudy: isDaylight ? "cloud.sun.fill" : "cloud.moon.fill"
        case .cloudy: "cloud.fill"
        case .fog: "cloud.fog.fill"
        case .lightRain: "cloud.drizzle.fill"
        case .heavyRain: "cloud.heavyrain.fill"
        case .thunderstorm: "cloud.bolt.rain.fill"
        case .snow: "cloud.snow.fill"
        case .sleet: "cloud.sleet.fill"
        case .windy: "wind"
        }
    }
}

extension WeatherScene {
    /// “天气与音乐”页情境入口的图标（SF Symbol）。
    var symbolName: String {
        switch self {
        case .rainy: "cloud.rain"
        case .snowy: "snowflake"
        case .sunny: "sun.max"
        case .overcast: "cloud"
        case .foggy: "cloud.fog"
        case .windy: "wind"
        case .muggyNight: "moon.haze"
        case .cold: "thermometer.snowflake"
        case .earlyMorning: "sunrise"
        case .sunset: "sunset"
        case .night: "moon.stars"
        }
    }
}
