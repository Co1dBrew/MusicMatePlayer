import Foundation

// 天气数据值类型：App 把 WeatherKit 的结果转成这些，提醒排程、每日推荐、小组件都用它们。
// 温度一律摄氏度，降水量一律毫米；可空字段表示“未知 / 没有”，不得当 0。

/// 当前天气（WeatherKit `CurrentWeather`）。
public struct WeatherCurrent: Codable, Equatable, Sendable {
    /// 观测时间。
    public var date: Date
    public var condition: WeatherConditionCode
    /// 天气情境。默认按 ``condition`` 归类；单独存一份，调试面板的“天气覆盖”可以直接指定。
    public var category: WeatherCategory
    /// 是否白天（WeatherKit 的白天标记）。
    public var isDaylight: Bool
    /// 气温（°C）。
    public var temperature: Double
    /// 体感温度（°C）。温度带、“闷热夜晚”“寒冷”都按它判断。
    public var apparentTemperature: Double

    /// `category` 为 nil 时按 `condition` 归类（``WeatherCategory/init(condition:)``）。
    public init(
        date: Date,
        condition: WeatherConditionCode,
        category: WeatherCategory? = nil,
        isDaylight: Bool,
        temperature: Double,
        apparentTemperature: Double
    ) {
        self.date = date
        self.condition = condition
        self.category = category ?? WeatherCategory(condition: condition)
        self.isDaylight = isDaylight
        self.temperature = temperature
        self.apparentTemperature = apparentTemperature
    }

    /// 按体感温度分的温度带。
    public var temperatureBand: TemperatureBand {
        TemperatureBand(apparentTemperature: apparentTemperature)
    }
}

/// 逐小时预报中的一小时（WeatherKit `HourWeather`）。
public struct WeatherHourlyForecast: Codable, Equatable, Sendable {
    /// 这一小时的开始时间。
    public var date: Date
    public var condition: WeatherConditionCode
    /// 是否白天。
    public var isDaylight: Bool
    /// 气温（°C）。
    public var temperature: Double
    /// 体感温度（°C）。
    public var apparentTemperature: Double
    /// 降水概率，0...1。
    public var precipitationChance: Double
    /// 这一小时的降水量（毫米）；未知为 nil。
    public var precipitationAmount: Double?

    public init(
        date: Date,
        condition: WeatherConditionCode,
        isDaylight: Bool,
        temperature: Double,
        apparentTemperature: Double,
        precipitationChance: Double,
        precipitationAmount: Double?
    ) {
        self.date = date
        self.condition = condition
        self.isDaylight = isDaylight
        self.temperature = temperature
        self.apparentTemperature = apparentTemperature
        self.precipitationChance = precipitationChance
        self.precipitationAmount = precipitationAmount
    }

    /// 天气情境（按 ``condition`` 归类）。
    public var category: WeatherCategory { WeatherCategory(condition: condition) }

    /// 按体感温度分的温度带。
    public var temperatureBand: TemperatureBand {
        TemperatureBand(apparentTemperature: apparentTemperature)
    }
}

/// 逐日预报中的一天（WeatherKit `DayWeather`）。
public struct WeatherDailyForecast: Codable, Equatable, Sendable {
    /// 这一天的开始时间（WeatherKit `DayWeather.date`，所在地的午夜）。
    public var date: Date
    public var condition: WeatherConditionCode
    /// 最高气温（°C）。
    public var highTemperature: Double
    /// 最低气温（°C）。
    public var lowTemperature: Double
    /// 日出；极昼、极夜或数据缺失时为 nil（这时“清晨”不成立）。
    public var sunrise: Date?
    /// 日落；极昼、极夜或数据缺失时为 nil（这时“日落时分”不成立）。
    public var sunset: Date?
    /// 降水概率，0...1。
    public var precipitationChance: Double
    /// 降雪量（毫米）；未知为 nil。
    public var snowfallAmount: Double?

    public init(
        date: Date,
        condition: WeatherConditionCode,
        highTemperature: Double,
        lowTemperature: Double,
        sunrise: Date?,
        sunset: Date?,
        precipitationChance: Double,
        snowfallAmount: Double?
    ) {
        self.date = date
        self.condition = condition
        self.highTemperature = highTemperature
        self.lowTemperature = lowTemperature
        self.sunrise = sunrise
        self.sunset = sunset
        self.precipitationChance = precipitationChance
        self.snowfallAmount = snowfallAmount
    }

    /// 天气情境（按 ``condition`` 归类）。
    public var category: WeatherCategory { WeatherCategory(condition: condition) }
}

/// 逐分钟降水预报中的一分钟（WeatherKit `MinuteWeather`，部分地区才有）。
public struct WeatherMinuteForecast: Codable, Equatable, Sendable {
    /// 这一分钟的开始时间。
    public var date: Date
    /// 降水强度（毫米 / 小时）。
    public var precipitationIntensity: Double
    /// 降水概率，0...1。
    public var precipitationChance: Double

    public init(date: Date, precipitationIntensity: Double, precipitationChance: Double) {
        self.date = date
        self.precipitationIntensity = precipitationIntensity
        self.precipitationChance = precipitationChance
    }
}

/// 一次取得的天气（缓存的单位）。
public struct WeatherSnapshot: Codable, Equatable, Sendable {
    /// 缓存键（``WeatherCachePolicy/locationKey(latitude:longitude:)``），不是坐标本身。
    public var locationKey: String
    /// 取得时间，与 ``WeatherCachePolicy`` 一起判断是否新鲜。
    public var fetchedAt: Date
    public var current: WeatherCurrent
    /// 逐小时预报，按时间先后。
    public var hourly: [WeatherHourlyForecast]
    /// 逐日预报，按日期先后。
    public var daily: [WeatherDailyForecast]
    /// 逐分钟降水；只在排降水提醒时取，没取或该地区没有时为 nil。
    public var minutes: [WeatherMinuteForecast]?
    /// 今天 0 点到当前整点之前的逐小时数据（与 ``hourly`` 同一次请求取得），只给每日推荐归纳当天 8–20 点的天气用
    /// （FR-WX-05：傍晚才第一次生成时上午的天气也算进去）；其余地方只看 ``hourly``。旧缓存没有这一项，为 nil。
    public var pastHourly: [WeatherHourlyForecast]?

    public init(
        locationKey: String,
        fetchedAt: Date,
        current: WeatherCurrent,
        hourly: [WeatherHourlyForecast],
        daily: [WeatherDailyForecast],
        minutes: [WeatherMinuteForecast]? = nil,
        pastHourly: [WeatherHourlyForecast]? = nil
    ) {
        self.locationKey = locationKey
        self.fetchedAt = fetchedAt
        self.current = current
        self.hourly = hourly
        self.daily = daily
        self.minutes = minutes
        self.pastHourly = pastHourly
    }

    /// 今天已过去的几个小时 + 从当前整点起的逐小时预报，按时间先后（``DailyWeatherOutlook`` 用）。
    public var hourlyIncludingEarlierToday: [WeatherHourlyForecast] {
        (pastHourly ?? []) + hourly
    }
}
