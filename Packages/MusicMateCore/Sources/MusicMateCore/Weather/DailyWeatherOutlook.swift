import Foundation

// MARK: - 当天天气（FR-WX-05）

/// ``DailyWeatherOutlook/make(hourly:day:calendar:config:)`` 的参数。默认值即 PRD（FR-WX-05）。
public struct DailyWeatherOutlookConfig: Sendable, Hashable {
    /// 只看当天本地这个整点（含）以后开始的逐小时预报。
    public var startHour = 8
    /// 说明文字前后两段的分界：前段 startHour..<splitHour，后段 splitHour..<endHour。
    public var splitHour = 14
    /// 只看当天本地这个整点（不含）以前开始的逐小时预报。
    public var endHour = 20
    /// 可用的逐小时预报少于这么多条时不给当天天气（App 退回当前情境）。
    public var minimumHours = 3
    /// 降水（情境为雨天或雪天的小时）累计不少于这么多小时才算降水；当天情境与说明的每一段都按它判断。小于 1 时按 1。
    public var precipitationMinimumHours = 2
    /// 每小时匹配情境用的参数（这里只用得到“寒冷”的体感阈值）。
    public var scene = WeatherSceneConfig()

    public init() {}
}

/// 每日推荐的当天天气（FR-WX-05）：由当天 8 点到 20 点的逐小时预报归纳出的当天情境与一句说明（“今天小雨转阴”）。
///
/// 规则（``make(hourly:day:calendar:config:)``，数字均为 ``DailyWeatherOutlookConfig`` 的默认值）：
/// 1. 只看 `day` 当天本地 8:00 ≤ 开始时间 < 20:00 的逐小时预报（生成得晚就只有剩下的几个小时）；少于 3 条时为 nil。
/// 2. 每小时只匹配天气类情境：按白天、不给日出日落交给 ``WeatherSceneMatcher``，同时成立时按 ``WeatherScene/priorityOrder``，
///    所以只会是雨天、雪天、寒冷、晴天、阴天、雾天、大风天之一，不会是清晨、日落时分、夜晚、闷热夜晚。
/// 3. 当天情境：降水小时（雨天或雪天）累计不少于 2 小时时为雨天或雪天（雪天的小时多于雨天时为雪天，否则雨天）；
///    否则取其余小时里出现最多的情境，并列按 ``WeatherScene/priorityOrder``（不足 2 小时的降水不参与，1 小时雨不会算雨天）。
/// 4. 说明：8–14 点、14–20 点两段各取主要天气（名字见 ``WeatherCategory/forecastName``）：这段降水不少于 2 小时时，
///    按第 3 条定雨还是雪，取其中最多的类别；否则取其余小时里最多的类别（整段只有降水时取降水）。类别并列按
///    ``WeatherCategory`` 的声明顺序。两段相同写“今天<名>”，不同写“今天<前>转<后>”，只有一段时写“今天<名>”。
///    当天是雨天 / 雪天而两段都没取到这类降水时，把这类降水里最多的类别放进这类降水小时多的那段（并列取前段），
///    保证文字与情境一致。
public struct DailyWeatherOutlook: Sendable, Hashable {
    /// 当天情境（只会是天气类情境，见类型说明第 2 条）。
    public var scene: WeatherScene
    /// 说明，如“今天小雨转阴”“今天晴”。
    public var summary: String
    /// 前段（8–14 点）的主要天气；这段没有可用预报时为 nil。
    public var firstHalf: WeatherCategory?
    /// 后段（14–20 点）的主要天气；这段没有可用预报时为 nil。
    public var secondHalf: WeatherCategory?
    /// 参与归纳的逐小时预报条数。
    public var hourCount: Int

    public init(
        scene: WeatherScene, summary: String, firstHalf: WeatherCategory?, secondHalf: WeatherCategory?, hourCount: Int
    ) {
        self.scene = scene
        self.summary = summary
        self.firstHalf = firstHalf
        self.secondHalf = secondHalf
        self.hourCount = hourCount
    }

    /// 写进每日推荐的部分（``DailyMix/weather``）。
    public var mixWeather: DailyMixWeather {
        DailyMixWeather(scene: scene, summary: summary)
    }

    /// 由逐小时预报归纳当天天气（规则见类型说明）。
    /// - Parameters:
    ///   - hourly: 逐小时预报（一般是 ``WeatherSnapshot/hourly``），顺序不限，其他日子的条目忽略。
    ///   - day: 当天的任一时刻（一般传生成每日推荐的时间）。
    ///   - calendar: 按它（含时区）判断“当天”与几点。
    /// - Returns: 可用条数不够时为 nil（App 退回当前情境，不显示页顶说明）。
    public static func make(
        hourly: [WeatherHourlyForecast], day: Date, calendar: Calendar,
        config: DailyWeatherOutlookConfig = DailyWeatherOutlookConfig()
    ) -> DailyWeatherOutlook? {
        let hours = hourly.compactMap { forecast -> Hour? in
            guard calendar.isDate(forecast.date, inSameDayAs: day) else { return nil }
            let hour = calendar.component(.hour, from: forecast.date)
            guard config.startHour <= hour, hour < config.endHour else { return nil }
            return Hour(forecast, isFirstHalf: hour < config.splitHour, config: config.scene)
        }
        guard !hours.isEmpty, hours.count >= config.minimumHours else { return nil }

        let threshold = max(1, config.precipitationMinimumHours)
        let scene = dayScene(of: hours, threshold: threshold)
        let halves = [hours.filter(\.isFirstHalf), hours.filter { !$0.isFirstHalf }]
        var picks = halves.map { mainWeather(of: $0, threshold: threshold) }
        if scene.isPrecipitationScene, !picks.contains(where: { $0?.scene == scene }) {
            let counts = halves.map { half in half.filter { $0.scene == scene }.count }
            let index = counts[1] > counts[0] ? 1 : 0
            let sceneHours = halves[index].filter { $0.scene == scene }
            if let category = mostFrequent(sceneHours, by: \.category, order: WeatherCategory.allCases) {
                picks[index] = Pick(category: category, scene: scene)
            }
        }
        return DailyWeatherOutlook(
            scene: scene, summary: summary(picks.compactMap { $0?.category }),
            firstHalf: picks[0]?.category, secondHalf: picks[1]?.category, hourCount: hours.count
        )
    }

    /// “今天<名>”，或前后两段不同时“今天<前>转<后>”。
    static func summary(_ categories: [WeatherCategory]) -> String {
        guard let first = categories.first else { return "今天" }
        guard let last = categories.last, last != first else { return "今天\(first.forecastName)" }
        return "今天\(first.forecastName)转\(last.forecastName)"
    }

    // MARK: 归纳

    /// 一小时的天气类别与天气类情境。
    private struct Hour {
        let category: WeatherCategory
        let scene: WeatherScene
        let isFirstHalf: Bool

        init(_ forecast: WeatherHourlyForecast, isFirstHalf: Bool, config: WeatherSceneConfig) {
            // 按白天、不给日出日落：只会匹配到天气类情境（不会是清晨、日落时分、夜晚、闷热夜晚）。
            let current = WeatherCurrent(
                date: forecast.date, condition: forecast.condition, isDaylight: true,
                temperature: forecast.temperature, apparentTemperature: forecast.apparentTemperature
            )
            category = current.category
            scene = WeatherSceneMatcher.primaryScene(
                for: current, now: forecast.date, sunrise: nil, sunset: nil, config: config
            )
            self.isFirstHalf = isFirstHalf
        }

        var isPrecipitation: Bool { scene.isPrecipitationScene }
    }

    /// 一段的主要天气；`scene` 只在取的是降水时有值（雨天或雪天）。
    private struct Pick {
        var category: WeatherCategory
        var scene: WeatherScene?
    }

    private static func dayScene(of hours: [Hour], threshold: Int) -> WeatherScene {
        let precipitation = hours.filter(\.isPrecipitation)
        if precipitation.count >= threshold { return precipitationScene(of: precipitation) }
        let others = hours.filter { !$0.isPrecipitation }
        return mostFrequent(others.isEmpty ? hours : others, by: \.scene, order: WeatherScene.priorityOrder) ?? .overcast
    }

    private static func mainWeather(of hours: [Hour], threshold: Int) -> Pick? {
        guard !hours.isEmpty else { return nil }
        let precipitation = hours.filter(\.isPrecipitation)
        if precipitation.count >= threshold || precipitation.count == hours.count {
            let scene = precipitationScene(of: precipitation)
            let sceneHours = precipitation.filter { $0.scene == scene }
            return mostFrequent(sceneHours, by: \.category, order: WeatherCategory.allCases)
                .map { Pick(category: $0, scene: scene) }
        }
        return mostFrequent(hours.filter { !$0.isPrecipitation }, by: \.category, order: WeatherCategory.allCases)
            .map { Pick(category: $0, scene: nil) }
    }

    /// 降水小时里雪天多于雨天时为雪天，否则雨天。
    private static func precipitationScene(of hours: [Hour]) -> WeatherScene {
        let snowy = hours.filter { $0.scene == .snowy }.count
        return snowy > hours.count - snowy ? .snowy : .rainy
    }

    /// 出现最多的值，并列取 `order` 里靠前的；`hours` 为空时为 nil。
    private static func mostFrequent<Value: Equatable>(
        _ hours: [Hour], by value: (Hour) -> Value, order: [Value]
    ) -> Value? {
        let counts = order.map { candidate in (candidate, hours.filter { value($0) == candidate }.count) }
        guard let best = counts.map({ $0.1 }).max(), best > 0 else { return nil }
        return counts.first { $0.1 == best }?.0
    }
}

private extension WeatherScene {
    /// 雨天或雪天。
    var isPrecipitationScene: Bool { self == .rainy || self == .snowy }
}

// MARK: - 预报短名

extension WeatherCategory {
    /// 天气预报式的短名，放进“今天小雨转阴”这类句子：晴、多云、阴、雾、小雨、大雨、雷阵雨、雪、雨夹雪、大风。
    /// ``displayName`` 的叫法（“多云 / 阴”“雾霾”“雷暴”）不像一句预报；这里少云（partlyCloudy）叫“多云”，
    /// 多云 / 阴（mostlyCloudy、cloudy）叫“阴”。
    public var forecastName: String {
        switch self {
        case .clear: "晴"
        case .partlyCloudy: "晴间多云"
        case .cloudy: "阴"
        case .fog: "雾"
        case .lightRain: "小雨"
        case .heavyRain: "大雨"
        case .thunderstorm: "雷阵雨"
        case .snow: "雪"
        case .sleet: "雨夹雪"
        case .windy: "大风"
        }
    }
}
