#if DEBUG_PANEL
import Foundation
import MusicMateCore

/// 模拟天气的昼夜覆盖。
nonisolated enum MockWeatherDaylight: String, CaseIterable, Sendable, Hashable {
    /// 按模拟的日出（6:30）、日落（17:45）判断。
    case automatic
    case day
    case night

    var title: String {
        switch self {
        case .automatic: "跟随时间"
        case .day: "白天"
        case .night: "夜间"
        }
    }
}

/// 模拟天气的调试覆盖（调试面板 > 天气覆盖）。
nonisolated struct MockWeatherOverrides: Sendable, Hashable {
    /// 当前天气的类别（10 类）；逐小时、今天的逐日跟它一致。
    var category: WeatherCategory = .partlyCloudy
    /// 当前天气的昼夜（逐小时、逐日总按模拟的日出日落）。
    var daylight: MockWeatherDaylight = .automatic
    /// 体感温度（°C）；nil 为 ``MockWeatherProvider/defaultApparentTemperature``。
    var apparentTemperature: Double?
    /// 从这一刻开始下雨（“N 分钟后开始下雨”按下时 = 当时 + N 分钟）：逐分钟、逐小时在那之后出现降水，
    /// 到时当前天气变成小雨。nil 为不模拟。
    var rainStartsAt: Date?
    /// 每天 14 点起（到当天结束）的类别（当前天气与逐小时跟它），如上午小雨、下午阴（每日推荐页顶的“今天小雨转阴”）；
    /// nil 为全天都是 `category`。
    var afternoonCategory: WeatherCategory?
    /// 逐小时从今天 0 点起（含今天已过去的小时），任何时刻截图每日推荐的当天天气（8–20 点）都完整；
    /// 默认 false：从此刻所在的小时起（同 WeatherKit 来源）。
    var hourlyFromStartOfDay = false
}

/// 模拟天气（模拟器上默认用它，`AppEnvironment.useMockWeather`）：按调试覆盖生成看起来合理的快照，不联网。
/// 日出 6:30、日落 17:45；逐小时 24 小时、逐日 7 天、逐分钟 60 分钟。
@Observable
final class MockWeatherProvider: WeatherProviding {
    /// 没有覆盖体感温度时用的值（°C，舒适）。
    nonisolated static let defaultApparentTemperature = 18.0

    var overrides = MockWeatherOverrides()
    /// 模拟网络延迟，让“获取中”看得见。
    @ObservationIgnored var latency: Duration = .milliseconds(300)
    private let now: () -> Date
    private let calendar: Calendar

    init(now: @escaping () -> Date = { Date() }, calendar: Calendar = .current) {
        self.now = now
        self.calendar = calendar
    }

    /// 从现在起 `minutes` 分钟后开始下雨。
    func simulateRain(inMinutes minutes: Int) {
        overrides.rainStartsAt = now().addingTimeInterval(TimeInterval(minutes) * 60)
    }

    func cancelRainSimulation() {
        overrides.rainStartsAt = nil
    }

    // MARK: WeatherProviding

    func snapshot(for coordinate: WeatherCoordinate, locationKey: String) async throws(WeatherProviderError) -> WeatherSnapshot {
        await simulateLatency()
        return makeSnapshot(locationKey: locationKey, at: now())
    }

    func minuteForecast(for coordinate: WeatherCoordinate) async throws(WeatherProviderError) -> [WeatherMinuteForecast]? {
        await simulateLatency()
        return makeMinutes(at: now())
    }

    func attribution() async throws(WeatherProviderError) -> WeatherAttributionInfo {
        .fallback
    }

    // MARK: 生成

    func makeSnapshot(locationKey: String, at date: Date) -> WeatherSnapshot {
        let feelsLike = overrides.apparentTemperature ?? Self.defaultApparentTemperature
        let base = Self.representativeCondition(for: overrides.category)
        let currentIsDaylight = switch overrides.daylight {
        case .automatic: isNaturalDaylight(at: date)
        case .day: true
        case .night: false
        }
        let current = WeatherCurrent(
            date: date,
            condition: code(baseCondition(at: date), raining: rainStarted(by: date)),
            isDaylight: currentIsDaylight,
            temperature: feelsLike + 1,
            apparentTemperature: feelsLike
        )
        let hourStart = calendar.dateInterval(of: .hour, for: date)?.start ?? date
        let firstHour = overrides.hourlyFromStartOfDay ? calendar.startOfDay(for: date) : hourStart
        // 总是覆盖此刻起的 24 小时；从今天 0 点起时再加上今天已过去的小时。
        let hourCount = 24 + max(0, Int(hourStart.timeIntervalSince(firstHour) / 3600))
        let hourly = (0..<hourCount).map { offset in
            let start = firstHour.addingTimeInterval(TimeInterval(offset) * 3600)
            let hourCode = code(baseCondition(at: start), raining: rainStarted(by: start.addingTimeInterval(3599)))
            let swing = 3 * sin(Double(offset) / 24 * 2 * .pi)
            return WeatherHourlyForecast(
                date: start,
                condition: hourCode,
                isDaylight: isNaturalDaylight(at: start),
                temperature: feelsLike + 1 + swing,
                apparentTemperature: feelsLike + swing,
                precipitationChance: Self.precipitationChance(hourCode),
                precipitationAmount: Self.precipitationAmount(hourCode)
            )
        }
        let today = calendar.startOfDay(for: date)
        let daily = (0..<7).map { offset in
            let day = calendar.date(byAdding: .day, value: offset, to: today) ?? today.addingTimeInterval(TimeInterval(offset) * 86400)
            let dayCode = offset == 0
                ? code(base, raining: rainStarted(by: today.addingTimeInterval(86399)))
                : Self.laterDays[(offset - 1) % Self.laterDays.count]
            return WeatherDailyForecast(
                date: day,
                condition: dayCode,
                highTemperature: feelsLike + 5,
                lowTemperature: feelsLike - 4,
                sunrise: time(hour: 6, minute: 30, on: day),
                sunset: time(hour: 17, minute: 45, on: day),
                precipitationChance: Self.precipitationChance(dayCode),
                snowfallAmount: WeatherCategory(condition: dayCode) == .snow ? 4 : 0
            )
        }
        return WeatherSnapshot(locationKey: locationKey, fetchedAt: date, current: current, hourly: hourly, daily: daily)
    }

    func makeMinutes(at date: Date) -> [WeatherMinuteForecast] {
        let start = calendar.dateInterval(of: .minute, for: date)?.start ?? date
        let alreadyWet = Self.isPrecipitating(baseCondition(at: date))
        return (0..<60).map { offset in
            let minute = start.addingTimeInterval(TimeInterval(offset) * 60)
            let wet = alreadyWet || rainStarted(by: minute)
            return WeatherMinuteForecast(date: minute, precipitationIntensity: wet ? 1.5 : 0, precipitationChance: wet ? 0.8 : 0.02)
        }
    }

    /// 每个类别的代表状况（归类后正好是这个类别）。
    nonisolated static func representativeCondition(for category: WeatherCategory) -> WeatherConditionCode {
        switch category {
        case .clear: .clear
        case .partlyCloudy: .partlyCloudy
        case .cloudy: .cloudy
        case .fog: .foggy
        case .lightRain: .rain
        case .heavyRain: .heavyRain
        case .thunderstorm: .thunderstorms
        case .snow: .snow
        case .sleet: .sleet
        case .windy: .windy
        }
    }

    // MARK: 内部

    /// 明天起的逐日状况（轮流用）。
    nonisolated private static let laterDays: [WeatherConditionCode] = [.mostlyClear, .cloudy, .rain, .partlyCloudy, .clear, .mostlyCloudy]

    private func simulateLatency() async {
        try? await Task.sleep(for: latency)
    }

    /// `date` 时的代表状况（还没算模拟的下雨）：14 点起有 `afternoonCategory` 时用它，否则用 `category`。
    private func baseCondition(at date: Date) -> WeatherConditionCode {
        let afternoon = overrides.afternoonCategory.flatMap { calendar.component(.hour, from: date) >= 14 ? $0 : nil }
        return Self.representativeCondition(for: afternoon ?? overrides.category)
    }

    private func rainStarted(by date: Date) -> Bool {
        overrides.rainStartsAt.map { $0 <= date } ?? false
    }

    /// 下雨时把不带降水的状况换成雨；本来就有降水的保持不变。
    private func code(_ base: WeatherConditionCode, raining: Bool) -> WeatherConditionCode {
        raining && !Self.isPrecipitating(base) ? .rain : base
    }

    private func isNaturalDaylight(at date: Date) -> Bool {
        let day = calendar.startOfDay(for: date)
        guard let sunrise = time(hour: 6, minute: 30, on: day), let sunset = time(hour: 17, minute: 45, on: day) else { return true }
        return sunrise <= date && date < sunset
    }

    private func time(hour: Int, minute: Int, on day: Date) -> Date? {
        calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day)
    }

    nonisolated private static func isPrecipitating(_ code: WeatherConditionCode) -> Bool {
        switch WeatherCategory(condition: code) {
        case .lightRain, .heavyRain, .thunderstorm, .snow, .sleet: true
        default: false
        }
    }

    nonisolated private static func precipitationChance(_ code: WeatherConditionCode) -> Double {
        switch WeatherCategory(condition: code) {
        case .lightRain, .snow: 0.7
        case .heavyRain: 0.9
        case .thunderstorm: 0.8
        case .sleet: 0.6
        default: 0.05
        }
    }

    nonisolated private static func precipitationAmount(_ code: WeatherConditionCode) -> Double {
        switch WeatherCategory(condition: code) {
        case .lightRain: 1.2
        case .heavyRain: 8
        case .thunderstorm: 5
        case .snow: 0.8
        case .sleet: 1
        default: 0
        }
    }
}
#endif
