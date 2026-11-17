import Foundation

// MARK: - 播放情境

/// 播放情境（FR-WX-04）：首页卡片的“播放 · 雨天”、情境连续播放、正在播放页的“正在播放：雨天”。
///
/// case 顺序即 PRD 情境表的顺序（“天气与音乐”页列全部情境时用 `allCases`）；
/// 同时成立时的取舍见 ``priorityOrder``。
public enum WeatherScene: String, Codable, Sendable, Hashable, CaseIterable {
    case rainy
    case snowy
    case sunny
    case overcast
    case foggy
    case windy
    case muggyNight
    case cold
    case earlyMorning
    case sunset
    case night

    /// 中文名（“正在播放：\(displayName)”）。
    public var displayName: String {
        switch self {
        case .rainy: "雨天"
        case .snowy: "雪天"
        case .sunny: "晴天"
        case .overcast: "阴天"
        case .foggy: "雾天"
        case .windy: "大风天"
        case .muggyNight: "闷热夜晚"
        case .cold: "寒冷"
        case .earlyMorning: "清晨"
        case .sunset: "日落时分"
        case .night: "夜晚"
        }
    }

    /// 放进句子里的名字（“适合寒冷天气”“你在寒冷天气听过 12 次”“寒冷天气常听”）；
    /// 只有“寒冷”“闷热夜晚”与 ``displayName`` 不同，其余相同。
    public var phraseName: String {
        switch self {
        case .muggyNight: "闷热的夜晚"
        case .cold: "寒冷天气"
        default: displayName
        }
    }

    /// 优先级从高到低：降水与雪 > 日落时分 / 清晨 > 闷热夜晚 / 寒冷 > 其余天气 > 夜晚。
    ///
    /// 同一档里的情境一般不会同时成立（同一时刻只有一种天气；体感不会既 ≥ 26 又 ≤ 0）。只有白天极短的
    /// 高纬度地区，清晨与日落时分的时段可能重叠，这时日落时分在前（PRD 的书写顺序）。
    public static let priorityOrder: [WeatherScene] = [
        .rainy, .snowy,
        .sunset, .earlyMorning,
        .muggyNight, .cold,
        .sunny, .overcast, .foggy, .windy,
        .night,
    ]
}

// MARK: - 匹配

/// ``WeatherSceneMatcher`` 的参数。默认值即 PRD 情境表（FR-WX-04）。
public struct WeatherSceneConfig: Sendable, Hashable {
    /// 清晨从日出前多久开始（秒）。
    public var earlyMorningBeforeSunrise: TimeInterval = 30 * 60
    /// 清晨到日出后多久结束（秒）。
    public var earlyMorningAfterSunrise: TimeInterval = 90 * 60
    /// 日落时分从日落前多久开始（秒）。
    public var sunsetBeforeSunset: TimeInterval = 45 * 60
    /// 日落时分到日落后多久结束（秒）。
    public var sunsetAfterSunset: TimeInterval = 30 * 60
    /// 闷热夜晚：夜间体感温度不低于此值（°C）。
    public var muggyNightMinimumApparentTemperature = 26.0
    /// 寒冷：体感温度不高于此值（°C），昼夜都算。
    public var coldMaximumApparentTemperature = 0.0

    public init() {}
}

/// 情境匹配（FR-WX-04 情境表）。“夜间”看 ``WeatherCurrent/isDaylight``（WeatherKit 的白天标记）。
///
/// | 情境 | 成立条件 |
/// | --- | --- |
/// | 雨天 | 小雨、大雨、雷暴 |
/// | 雪天 | 雪、雨夹雪 |
/// | 晴天 | 白天，且晴或少云（夜间的晴、少云不算晴天，落到“夜晚”等时间情境） |
/// | 阴天 | 多云 / 阴（昼夜都算） |
/// | 雾天 | 雾霾 |
/// | 大风天 | 大风 |
/// | 闷热夜晚 | 夜间，且体感 ≥ 26°C |
/// | 寒冷 | 体感 ≤ 0°C |
/// | 清晨 | 日出前 30 分钟到日出后 90 分钟（两端都含）；日出未知时不成立 |
/// | 日落时分 | 日落前 45 分钟到日落后 30 分钟（两端都含）；日落未知时不成立 |
/// | 夜晚 | 夜间，且不在清晨、日落时分的时段内 |
///
/// 日出、日落传当天的（``WeatherDailyForecast/sunrise`` / ``WeatherDailyForecast/sunset``），可为 nil。
public enum WeatherSceneMatcher {
    /// 所有成立的情境，按 ``WeatherScene/priorityOrder`` 排列（第一个即 ``primaryScene(for:now:sunrise:sunset:config:)``）。
    /// 总是至少有一个：白天的天气总落在某个天气情境上，夜间不是夜晚就是清晨或日落时分。
    public static func scenes(
        for current: WeatherCurrent,
        now: Date,
        sunrise: Date?,
        sunset: Date?,
        config: WeatherSceneConfig = WeatherSceneConfig()
    ) -> [WeatherScene] {
        var matched: Set<WeatherScene> = []

        switch current.category {
        case .lightRain, .heavyRain, .thunderstorm: matched.insert(.rainy)
        case .snow, .sleet: matched.insert(.snowy)
        case .clear, .partlyCloudy: if current.isDaylight { matched.insert(.sunny) }
        case .cloudy: matched.insert(.overcast)
        case .fog: matched.insert(.foggy)
        case .windy: matched.insert(.windy)
        }

        let isNight = !current.isDaylight
        let feelsLike = current.apparentTemperature
        if isNight, feelsLike >= config.muggyNightMinimumApparentTemperature { matched.insert(.muggyNight) }
        if feelsLike <= config.coldMaximumApparentTemperature { matched.insert(.cold) }

        let inEarlyMorning = sunrise.map {
            isWithin(now, from: $0.addingTimeInterval(-config.earlyMorningBeforeSunrise),
                     to: $0.addingTimeInterval(config.earlyMorningAfterSunrise))
        } ?? false
        let inSunset = sunset.map {
            isWithin(now, from: $0.addingTimeInterval(-config.sunsetBeforeSunset),
                     to: $0.addingTimeInterval(config.sunsetAfterSunset))
        } ?? false
        if inEarlyMorning { matched.insert(.earlyMorning) }
        if inSunset { matched.insert(.sunset) }
        if isNight, !inEarlyMorning, !inSunset { matched.insert(.night) }

        return WeatherScene.priorityOrder.filter(matched.contains)
    }

    /// 按优先级选出的一个当前情境（首页卡片的“播放 · 雨天”）。
    public static func primaryScene(
        for current: WeatherCurrent,
        now: Date,
        sunrise: Date?,
        sunset: Date?,
        config: WeatherSceneConfig = WeatherSceneConfig()
    ) -> WeatherScene {
        scenes(for: current, now: now, sunrise: sunrise, sunset: sunset, config: config).first
            ?? (current.isDaylight ? .sunny : .night)
    }

    private static func isWithin(_ date: Date, from start: Date, to end: Date) -> Bool {
        start <= date && date <= end
    }
}
