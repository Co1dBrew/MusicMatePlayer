import Foundation

// MARK: - 天气状况

/// WeatherKit `WeatherCondition` 在 Core 里的对应（Core 不依赖 WeatherKit）。
///
/// 与 iOS 27.2 SDK 的 `WeatherCondition` 一一对应（34 个，case 名相同），另加 ``unknown`` 兜底。
/// App 层用 `switch` 逐个转换，`@unknown default` 转成 ``unknown``；不要依赖 WeatherKit 的 rawValue
/// （SDK 接口里没有公开具体字符串）。
///
/// 这里的 rawValue 就是 case 名，缓存里存的是它。解码遇到不认识的值（新版本写入的新状况）得到 ``unknown``，
/// 不会让整份缓存解码失败。
public enum WeatherConditionCode: String, Codable, Sendable, Hashable, CaseIterable {
    case blizzard
    case blowingDust
    case blowingSnow
    case breezy
    case clear
    case cloudy
    case drizzle
    case flurries
    case foggy
    case freezingDrizzle
    case freezingRain
    case frigid
    case hail
    case haze
    case heavyRain
    case heavySnow
    case hot
    case hurricane
    case isolatedThunderstorms
    case mostlyClear
    case mostlyCloudy
    case partlyCloudy
    case rain
    case scatteredThunderstorms
    case sleet
    case smoky
    case snow
    case strongStorms
    case sunFlurries
    case sunShowers
    case thunderstorms
    case tropicalStorm
    case windy
    case wintryMix
    /// SDK 新增、App 还不认识的状况。归为多云 / 阴。
    case unknown

    /// 不认识的值解码为 ``unknown``。
    public init(from decoder: any Decoder) throws {
        let rawValue = try decoder.singleValueContainer().decode(String.self)
        self = WeatherConditionCode(rawValue: rawValue) ?? .unknown
    }
}

// MARK: - 天气情境（10 类）

/// 天气情境（FR-WX-01 的 10 类）：天气状况归类后的结果，决定插图、播放情境与推荐倾向。
///
/// rawValue 即 9A.2 插图名里的英文：`weather-<rawValue>-<day|night>`。
public enum WeatherCategory: String, Codable, Sendable, Hashable, CaseIterable {
    /// 晴
    case clear
    /// 少云
    case partlyCloudy = "partly-cloudy"
    /// 多云 / 阴
    case cloudy
    /// 雾霾（含沙尘、烟）
    case fog
    /// 小雨（含毛毛雨、阵雨）
    case lightRain = "light-rain"
    /// 大雨（含暴雨）
    case heavyRain = "heavy-rain"
    /// 雷暴
    case thunderstorm
    /// 雪
    case snow
    /// 雨夹雪（含冻雨、冰雹）
    case sleet
    /// 大风
    case windy

    /// 插图名里的情境英文（9A.2），与 rawValue 相同。
    public var assetKey: String { rawValue }

    /// 中文名。
    public var displayName: String {
        switch self {
        case .clear: "晴"
        case .partlyCloudy: "少云"
        case .cloudy: "多云 / 阴"
        case .fog: "雾霾"
        case .lightRain: "小雨"
        case .heavyRain: "大雨"
        case .thunderstorm: "雷暴"
        case .snow: "雪"
        case .sleet: "雨夹雪"
        case .windy: "大风"
        }
    }

    /// 把天气状况归成 10 类情境（归类表，依据 PRD FR-WX-01 的括注）。
    public init(condition: WeatherConditionCode) {
        self = switch condition {
        // 晴：晴、大部晴朗（天空以晴为主，Apple 天气对它也用晴的图标）。
        // “炎热”“严寒”只描述温度、不描述天空，按晴算；温度另由 TemperatureBand 与“寒冷”“闷热夜晚”体现。
        case .clear, .mostlyClear, .hot, .frigid: .clear
        // 少云
        case .partlyCloudy: .partlyCloudy
        // 多云 / 阴：大部多云、阴。未知状况也归这里：最中性的天空，不会误触发降水或晴天的倾向。
        case .mostlyCloudy, .cloudy, .unknown: .cloudy
        // 雾霾：雾、霾、烟、扬沙（PRD：含沙尘、烟）。
        case .foggy, .haze, .smoky, .blowingDust: .fog
        // 小雨：毛毛雨、雨、太阳雨（阵雨）。WeatherKit 的 rain 不分大小，按小雨；明确的 heavyRain 才算大雨。
        case .drizzle, .rain, .sunShowers: .lightRain
        // 大雨：大雨（暴雨）；热带风暴、飓风以强降水为主，也归大雨（降水在播放情境里优先级最高）。
        case .heavyRain, .tropicalStorm, .hurricane: .heavyRain
        // 雷暴：局地、零星、普通雷暴与强风暴。
        case .isolatedThunderstorms, .scatteredThunderstorms, .thunderstorms, .strongStorms: .thunderstorm
        // 雪：雪、小阵雪、晴间阵雪、大雪、暴风雪、吹雪（吹雪是地上的雪被风卷起，仍按雪）。
        case .snow, .flurries, .sunFlurries, .heavySnow, .blizzard, .blowingSnow: .snow
        // 雨夹雪：雨夹雪、冻雨、冻毛毛雨、冰雹、雨雪混合（PRD：含冻雨、冰雹）。
        case .sleet, .freezingRain, .freezingDrizzle, .hail, .wintryMix: .sleet
        // 大风：有风、大风。
        case .breezy, .windy: .windy
        }
    }
}

// MARK: - 温度带

/// 按体感温度（°C）分的温度带（FR-WX-01）。
///
/// 边界：严寒 t < 0；冷 0 ≤ t < 10；舒适 10 ≤ t < 25；热 25 ≤ t ≤ 32；酷热 t > 32。
/// 即 0、10、25 归上一档的起点，32 仍是“热”，超过 32 才是“酷热”。
public enum TemperatureBand: String, Codable, Sendable, Hashable, CaseIterable {
    /// 严寒（低于 0°C）
    case frigid
    /// 冷（0 到 10°C，不含 10）
    case cold
    /// 舒适（10 到 25°C，不含 25）
    case comfortable
    /// 热（25 到 32°C，含 32）
    case hot
    /// 酷热（高于 32°C）
    case scorching

    /// 体感温度 `celsius` 所在的温度带。NaN 按舒适（不带来任何温度倾向）。
    public init(apparentTemperature celsius: Double) {
        if celsius.isNaN {
            self = .comfortable
        } else if celsius < 0 {
            self = .frigid
        } else if celsius < 10 {
            self = .cold
        } else if celsius < 25 {
            self = .comfortable
        } else if celsius <= 32 {
            self = .hot
        } else {
            self = .scorching
        }
    }

    /// 中文名。
    public var displayName: String {
        switch self {
        case .frigid: "严寒"
        case .cold: "冷"
        case .comfortable: "舒适"
        case .hot: "热"
        case .scorching: "酷热"
        }
    }
}
