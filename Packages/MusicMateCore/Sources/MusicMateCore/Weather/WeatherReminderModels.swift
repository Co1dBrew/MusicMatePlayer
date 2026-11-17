import Foundation

// 本地天气提醒（FR-WX-08）的设置、已发记录与排好的提醒。排程规则在 ``WeatherReminderPlanner``；
// 真正排通知（通知权限、日历触发器、“播放”按钮）在 App 层。

// MARK: - 类型

/// 天气提醒的四类，每类单独开关（默认全关）。rawValue 用在通知 id 与已发记录里，不要改。
public enum WeatherReminderKind: String, Codable, Sendable, Hashable, CaseIterable {
    /// 降水提醒：预计开始下雨或下雪之前。
    case precipitation
    /// 天气变化：明显降温 / 升温、入冬后第一场雪、连续降水后转晴。
    case weatherChange
    /// 日落提醒：日落前 15 分钟，只在晴或少云时。
    case sunset
    /// 早晨问候：用户选的时刻。
    case morningGreeting

    /// 当天条数超出上限时的保留顺序（靠前的先留）：降水 > 天气变化 > 早晨问候 > 日落。
    ///
    /// 降水最有时效、对出门最有用；天气变化是少有的明显变化；早晨问候每天都有、内容固定；
    /// 日落提醒最可有可无，名额不够时先让出来。
    public static let priorityOrder: [WeatherReminderKind] = [.precipitation, .weatherChange, .morningGreeting, .sunset]
}

/// 一条提醒具体因为什么排出（四类里再细分），供 App 记录、调试与测试。rawValue 可持久化。
public enum WeatherReminderTrigger: String, Codable, Sendable, Hashable, CaseIterable {
    /// 降水，按逐分钟预报：开始前 30 分钟（来不及就立刻）。
    case precipitationMinutely
    /// 降水，按逐小时预报：降水的那个整点前 15 分钟。
    case precipitationHourly
    /// 明显降温。
    case temperatureDrop
    /// 明显升温。
    case temperatureRise
    /// 入冬后第一场雪。
    case firstSnow
    /// 连续降水后转晴。
    case clearing
    /// 日落。
    case sunset
    /// 早晨问候。
    case morningGreeting

    public var kind: WeatherReminderKind {
        switch self {
        case .precipitationMinutely, .precipitationHourly: .precipitation
        case .temperatureDrop, .temperatureRise, .firstSnow, .clearing: .weatherChange
        case .sunset: .sunset
        case .morningGreeting: .morningGreeting
        }
    }
}

// MARK: - 时刻

/// 一天里的时刻（时、分），早晨时间与免打扰起止用它存。超出范围的值收进 0:00...23:59。
public struct WeatherReminderTimeOfDay: Codable, Sendable, Hashable, Comparable {
    public private(set) var hour: Int
    public private(set) var minute: Int

    public init(hour: Int, minute: Int) {
        self.hour = min(max(hour, 0), 23)
        self.minute = min(max(minute, 0), 59)
    }

    /// 从午夜起的分钟数。
    public var minutesSinceMidnight: Int { hour * 60 + minute }

    /// `day` 所在那天的这个时刻（按 `calendar` 的时区）；夏令时跳过的时刻取之后最近的有效时刻。
    public func date(on day: Date, calendar: Calendar) -> Date? {
        calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day)
    }

    public static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.minutesSinceMidnight < rhs.minutesSinceMidnight
    }

    private enum CodingKeys: String, CodingKey {
        case hour, minute
    }

    /// 缺字段按 0，超出范围的收进有效范围。
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            hour: (try? container.decode(Int.self, forKey: .hour)) ?? 0,
            minute: (try? container.decode(Int.self, forKey: .minute)) ?? 0
        )
    }
}

// MARK: - 设置

/// 设置 > 天气与通知 里的提醒设置。整份 Codable 持久化；缺字段或类型不对的字段解码为默认值。
public struct WeatherReminderSettings: Codable, Sendable, Hashable {
    /// 每天合计上限的可选值（PRD D9：默认 2，可选 1 至 3）。
    public static let dailyLimitRange: ClosedRange<Int> = 1...3
    public static let defaultDailyLimit = 2
    public static let defaultMorningTime = WeatherReminderTimeOfDay(hour: 7, minute: 30)
    public static let defaultQuietHoursStart = WeatherReminderTimeOfDay(hour: 22, minute: 0)
    public static let defaultQuietHoursEnd = WeatherReminderTimeOfDay(hour: 8, minute: 0)

    public var precipitationEnabled: Bool
    public var weatherChangeEnabled: Bool
    public var sunsetEnabled: Bool
    public var morningGreetingEnabled: Bool
    /// 早晨问候的时刻。
    public var morningTime: WeatherReminderTimeOfDay
    /// 每天合计最多几条（四类加起来，按自然日）；超出 1...3 的值收进范围。
    public var dailyLimit: Int {
        didSet { dailyLimit = Self.clampedDailyLimit(dailyLimit) }
    }
    /// 免打扰开始（含这一刻）。
    public var quietHoursStart: WeatherReminderTimeOfDay
    /// 免打扰结束（不含：到这一刻就可以发）。早于开始即跨午夜；与开始相同表示不设免打扰。
    public var quietHoursEnd: WeatherReminderTimeOfDay

    public init(
        precipitationEnabled: Bool = false,
        weatherChangeEnabled: Bool = false,
        sunsetEnabled: Bool = false,
        morningGreetingEnabled: Bool = false,
        morningTime: WeatherReminderTimeOfDay = Self.defaultMorningTime,
        dailyLimit: Int = Self.defaultDailyLimit,
        quietHoursStart: WeatherReminderTimeOfDay = Self.defaultQuietHoursStart,
        quietHoursEnd: WeatherReminderTimeOfDay = Self.defaultQuietHoursEnd
    ) {
        self.precipitationEnabled = precipitationEnabled
        self.weatherChangeEnabled = weatherChangeEnabled
        self.sunsetEnabled = sunsetEnabled
        self.morningGreetingEnabled = morningGreetingEnabled
        self.morningTime = morningTime
        self.dailyLimit = Self.clampedDailyLimit(dailyLimit)
        self.quietHoursStart = quietHoursStart
        self.quietHoursEnd = quietHoursEnd
    }

    public func isEnabled(_ kind: WeatherReminderKind) -> Bool {
        switch kind {
        case .precipitation: precipitationEnabled
        case .weatherChange: weatherChangeEnabled
        case .sunset: sunsetEnabled
        case .morningGreeting: morningGreetingEnabled
        }
    }

    public mutating func setEnabled(_ enabled: Bool, for kind: WeatherReminderKind) {
        switch kind {
        case .precipitation: precipitationEnabled = enabled
        case .weatherChange: weatherChangeEnabled = enabled
        case .sunset: sunsetEnabled = enabled
        case .morningGreeting: morningGreetingEnabled = enabled
        }
    }

    /// 是否打开了任一类提醒。
    public var hasAnyEnabled: Bool {
        WeatherReminderKind.allCases.contains { isEnabled($0) }
    }

    /// 是否设了免打扰（开始与结束不同）。
    public var hasQuietHours: Bool { quietHoursStart != quietHoursEnd }

    /// `date` 是否落在免打扰时段 [开始, 结束) 内（按 `calendar` 的时区取时分）。
    public func isInQuietHours(_ date: Date, calendar: Calendar) -> Bool {
        guard hasQuietHours else { return false }
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        let minutes = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
        let start = quietHoursStart.minutesSinceMidnight
        let end = quietHoursEnd.minutesSinceMidnight
        return start < end
            ? start <= minutes && minutes < end
            : minutes >= start || minutes < end
    }

    private static func clampedDailyLimit(_ value: Int) -> Int {
        min(max(value, dailyLimitRange.lowerBound), dailyLimitRange.upperBound)
    }

    private enum CodingKeys: String, CodingKey {
        case precipitationEnabled, weatherChangeEnabled, sunsetEnabled, morningGreetingEnabled
        case morningTime, dailyLimit, quietHoursStart, quietHoursEnd
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        func value<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T {
            (try? container.decodeIfPresent(T.self, forKey: key)) ?? fallback
        }
        self.init(
            precipitationEnabled: value(.precipitationEnabled, false),
            weatherChangeEnabled: value(.weatherChangeEnabled, false),
            sunsetEnabled: value(.sunsetEnabled, false),
            morningGreetingEnabled: value(.morningGreetingEnabled, false),
            morningTime: value(.morningTime, Self.defaultMorningTime),
            dailyLimit: value(.dailyLimit, Self.defaultDailyLimit),
            quietHoursStart: value(.quietHoursStart, Self.defaultQuietHoursStart),
            quietHoursEnd: value(.quietHoursEnd, Self.defaultQuietHoursEnd)
        )
    }
}

// MARK: - 已发记录

/// 一条已经发出的提醒（类型 + 发出时间），供“同类 6 小时内不重复”“每天合计上限”计算。只存本机。
public struct WeatherReminderRecord: Codable, Sendable, Hashable {
    public var kind: WeatherReminderKind
    public var sentAt: Date

    public init(kind: WeatherReminderKind, sentAt: Date) {
        self.kind = kind
        self.sentAt = sentAt
    }

    /// 排好的提醒到点发出后记一笔（发出时间取它的 ``PlannedWeatherReminder/fireDate``）。
    public init(_ reminder: PlannedWeatherReminder) {
        self.init(kind: reminder.kind, sentAt: reminder.fireDate)
    }
}

// MARK: - 排好的提醒

/// ``WeatherReminderPlanner`` 排出的一条提醒；App 照它排一条本地通知（普通中断级别）。
public struct PlannedWeatherReminder: Codable, Sendable, Hashable, Identifiable {
    /// `weather.<类型>.<yyyyMMddHHmm>`（发出时刻，按排程时传入的时区）。同一份预报重排得到同样的 id，
    /// 用作通知请求的 identifier。
    public var id: String
    public var trigger: WeatherReminderTrigger
    /// 发出时刻（整分钟）。
    public var fireDate: Date
    /// 通知上“播放”按钮开始的情境：降水 → 雨天或雪天，日落 → 日落时分，其余 → 发出时刻的情境。
    public var scene: WeatherScene
    public var title: String
    public var body: String
    /// 入冬首雪提醒：那一季的季节键（``WeatherReminderPlanner/snowSeasonKey(for:latitude:calendar:)``），
    /// 发出后 App 存为下次排程的 `lastSnowSeasonKey`。其余为 nil。
    public var snowSeasonKey: String?

    public var kind: WeatherReminderKind { trigger.kind }
}
