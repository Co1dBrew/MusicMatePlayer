import Foundation

// MARK: - 参数

/// ``WeatherReminderPlanner`` 的参数。默认值即 PRD FR-WX-08 的规则。
public struct WeatherReminderConfig: Sendable, Hashable {
    /// 只排 now 之后这么久以内的提醒（秒）。
    public var planningWindow: TimeInterval = 24 * 3600
    /// “立刻发”：now 之后这么久（秒），再取到下一个整分钟。
    public var immediateDelay: TimeInterval = 60
    /// 同一类提醒的最短间隔（秒）：与已发记录、本次结果都比，间隔不到它的不排。
    public var sameKindMinimumInterval: TimeInterval = 6 * 3600

    // 降水

    /// 逐分钟预报只看 now 之后这么久以内开始的降水（秒）。
    public var minutelyLookahead: TimeInterval = 60 * 60
    /// 逐分钟：在降水开始前这么久发（秒）。
    public var minutelyLeadTime: TimeInterval = 30 * 60
    /// 逐分钟：来不及提前 ``minutelyLeadTime``、但离开始至少还有这么久（秒）时立刻发；再近就不发。
    public var minutelyMinimumLeadTime: TimeInterval = 15 * 60
    /// 逐分钟：降水概率不低于它、且强度不低于 ``minutePrecipitationIntensityThreshold`` 的一分钟算在下。
    public var minutePrecipitationChanceThreshold = 0.5
    /// 逐分钟：降水强度阈值（毫米 / 小时），低于它的零星雨点不算开始下。
    public var minutePrecipitationIntensityThreshold = 0.1
    /// 逐小时：天气是雨 / 雪类，或降水概率不低于它的一小时算降水小时。
    public var hourlyPrecipitationChanceThreshold = 0.5
    /// 逐小时：在降水的那个整点前这么久发（秒）。
    public var hourlyLeadTime: TimeInterval = 15 * 60
    /// 只凭降水概率算降水的一小时：气温不高于它（°C）文案说雪，否则说雨。
    public var snowTemperatureThreshold = 0.0

    // 天气变化

    /// 今天最高温与昨天相差至少这么多（°C，含）算明显降温 / 升温。
    public var temperatureChangeThreshold = 8.0
    /// 降温 / 升温提醒在那天免打扰结束时发；没设免打扰（开始 = 结束）时在这个时刻发，免得半夜发。
    public var dayStartWithoutQuietHours = WeatherReminderTimeOfDay(hour: 8, minute: 0)
    /// 入冬首雪：在降雪开始前这么久发（秒）。
    public var firstSnowLeadTime: TimeInterval = 30 * 60
    /// 入冬首雪：来不及提前时，离开始至少还有这么久（秒）才立刻发。
    public var firstSnowMinimumLeadTime: TimeInterval = 15 * 60
    /// 首雪提醒与降水提醒的开始时刻相差不超过这么久（秒）算同一场雪，只留首雪。
    public var sameSnowTolerance: TimeInterval = 3600
    /// 连续降水至少这么多小时后转晴才提醒。
    public var clearingMinimumPrecipitationHours = 3

    // 日落

    /// 在日落前这么久发（秒）。
    public var sunsetLeadTime: TimeInterval = 15 * 60
    /// 日落前后各这么久（秒，合起来一小时）里的逐小时预报都要是晴或少云，才算看得到日落。
    public var sunsetSkyMargin: TimeInterval = 30 * 60

    public init() {}
}

// MARK: - 排程

/// 本地天气提醒的排程规则（FR-WX-08）：给一份预报，算出未来 24 小时内该发哪些提醒。纯函数，不碰通知。
///
/// App 的用法：每次拿到新预报（后台刷新、打开 App、回到前台）先把上次排好、发出时间已过的提醒记为已发
/// （``WeatherReminderRecord/init(_:)``），再撤掉所有待发的天气提醒、按这里的结果重排（id 稳定，预报不变时结果不变）。
/// 入冬首雪提醒发出后（或看到当季已经在下雪时），把季节键存为下次的 `lastSnowSeasonKey`。
///
/// 规则（数值都在 ``WeatherReminderConfig``）：
/// - 只排晚于 now、24 小时以内的提醒，结果按发出时间排序。
/// - 降水：逐分钟预报覆盖的那一小时以它为准：开始降水前 30 分钟发；不足 30 分钟但还有 ≥ 15 分钟就立刻发
///   （now + 1 分钟）；不足 15 分钟不发。之后（或没有逐分钟时）看逐小时：每个由不降水转为降水的整点
///   （雨 / 雪类，或降水概率 ≥ 50%）前 15 分钟发，已经错过的不补。已经在下的不算“开始”。
/// - 天气变化：今天最高温比昨天低 / 高 ≥ 8°C，在那天第一个允许的时刻发（免打扰结束时；已过就立刻），一天最多一条；
///   明天比今天的变化若落在 24 小时内也一并排上。入冬后第一场雪：降雪开始前 30 分钟。连续降水 ≥ 3 小时后
///   转晴（晴或少云）：转晴的那个整点。
/// - 日落：日落前 15 分钟，且日落前后那一小时的逐小时预报都是晴或少云。
/// - 早晨问候：用户选的时刻；今天的已过就排明天的。
/// - 免打扰时段内的直接丢弃、不顺延（早晨问候除外）；同一类 6 小时内不重复；每天合计上限按自然日、含当天已发的，
///   超出时按 ``WeatherReminderKind/priorityOrder`` 保留。
/// - 文案只用 App 自己的说法（不说“预警”“警报”，不冒充系统天气或灾害预警），不含位置信息。
public enum WeatherReminderPlanner {
    /// 排出未来 24 小时内的提醒。
    ///
    /// - Parameters:
    ///   - snapshot: 最近一次取得的天气。`hourly` 可以含 now 之前的小时（连续降水时长会算上）。
    ///   - yesterdayHigh: 昨天的最高温（°C），App 自己存；未知传 nil（这时不判断今天的降温 / 升温）。
    ///   - lastSnowSeasonKey: 上次提醒过（或看到过）下雪的季节键；从没有过传 nil。
    ///   - latitude: 所在地纬度，只用来分南北半球的雪季；未知传 nil，按北半球。
    ///   - history: 已发记录（``prunedHistory(_:now:)`` 剪过的即可）。
    ///   - calendar: 只取它的时区（App 传 `Calendar.current`）；时刻、自然日、季节键与 id 一律按公历算。
    public static func plan(
        snapshot: WeatherSnapshot,
        yesterdayHigh: Double?,
        lastSnowSeasonKey: String?,
        latitude: Double?,
        settings: WeatherReminderSettings,
        history: [WeatherReminderRecord],
        now: Date,
        calendar: Calendar,
        config: WeatherReminderConfig = WeatherReminderConfig()
    ) -> [PlannedWeatherReminder] {
        guard settings.hasAnyEnabled else { return [] }
        let context = PlanningContext(snapshot: snapshot, now: now, calendar: calendar, config: config)
        var candidates: [Candidate] = []
        if settings.precipitationEnabled {
            candidates += context.precipitationCandidates()
        }
        if settings.weatherChangeEnabled {
            candidates += context.temperatureCandidates(yesterdayHigh: yesterdayHigh, settings: settings, history: history)
            candidates += context.firstSnowCandidates(lastSnowSeasonKey: lastSnowSeasonKey, latitude: latitude)
            candidates += context.clearingCandidates()
        }
        if settings.sunsetEnabled {
            candidates += context.sunsetCandidates()
        }
        if settings.morningGreetingEnabled {
            candidates += context.morningCandidates(at: settings.morningTime)
        }
        return context.select(candidates, settings: settings, history: history)
    }

    /// 雪季的键：北半球 10 月到次年 4 月算同一季，键为 `N<10 月所在年>`（2026-10 到 2027-04 都是 `N2026`）；
    /// 南半球 4 月到 10 月，键为 `S<年>`。季外（北半球 5–9 月、南半球 11–3 月）为 nil：季外的雪不算“入冬后第一场雪”。
    /// `latitude` 为 nil 按北半球；按公历、`calendar` 的时区取年月。
    public static func snowSeasonKey(for date: Date, latitude: Double?, calendar: Calendar) -> String? {
        let parts = PlanningContext.gregorian(timeZone: calendar.timeZone).dateComponents([.year, .month], from: date)
        guard let year = parts.year, let month = parts.month else { return nil }
        if let latitude, latitude < 0 {
            return (4...10).contains(month) ? "S\(year)" : nil
        }
        switch month {
        case 10...12: return "N\(year)"
        case 1...4: return "N\(year - 1)"
        default: return nil
        }
    }

    /// 排程只用得到最近两天的已发记录（6 小时去重、当天上限）；App 存记录前可以先剪掉更早的。
    public static func prunedHistory(_ history: [WeatherReminderRecord], now: Date) -> [WeatherReminderRecord] {
        history.filter { $0.sentAt >= now.addingTimeInterval(-2 * 24 * 3600) }
    }
}

// MARK: - 实现

/// 一条候选提醒（还没过免打扰、去重与每天上限）。
private struct Candidate {
    var trigger: WeatherReminderTrigger
    var fireDate: Date
    var scene: WeatherScene
    var title: String
    var body: String
    var snowSeasonKey: String?
    /// 降水 / 入冬首雪：那次降水开始的时刻与种类，用来让首雪提醒盖掉同一场雪的降水提醒。
    var precipitationStart: Date?
    var precipitation: Precipitation?

    var kind: WeatherReminderKind { trigger.kind }
}

/// 降水的种类：文案里的说法与“播放”按钮的情境。
private enum Precipitation {
    case rain, snow, sleet

    /// 雨 / 雪类天气情境才有，其余为 nil。
    init?(category: WeatherCategory) {
        switch category {
        case .lightRain, .heavyRain, .thunderstorm: self = .rain
        case .snow: self = .snow
        case .sleet: self = .sleet
        case .clear, .partlyCloudy, .cloudy, .fog, .windy: return nil
        }
    }

    var noun: String {
        switch self {
        case .rain: "雨"
        case .snow: "雪"
        case .sleet: "雨夹雪"
        }
    }

    /// 雨 → 雨天；雪、雨夹雪 → 雪天（与 ``WeatherSceneMatcher`` 一致）。
    var scene: WeatherScene { self == .rain ? .rainy : .snowy }
}

private struct PlanningContext {
    let snapshot: WeatherSnapshot
    let hourly: [WeatherHourlyForecast]
    let daily: [WeatherDailyForecast]
    let now: Date
    let windowEnd: Date
    /// 公历 + 传入的时区（用户的日历是农历、伊斯兰历等也不影响月份与 id）。
    let calendar: Calendar
    let config: WeatherReminderConfig

    init(snapshot: WeatherSnapshot, now: Date, calendar: Calendar, config: WeatherReminderConfig) {
        self.snapshot = snapshot
        self.hourly = snapshot.hourly.sorted { $0.date < $1.date }
        self.daily = snapshot.daily.sorted { $0.date < $1.date }
        self.now = now
        self.windowEnd = now.addingTimeInterval(config.planningWindow)
        self.calendar = Self.gregorian(timeZone: calendar.timeZone)
        self.config = config
    }

    static func gregorian(timeZone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar
    }

    // MARK: 降水

    func precipitationCandidates() -> [Candidate] {
        var result: [Candidate] = []
        var hourlyNotBefore = now
        var minutelyEndsWet = false

        let minutes = (snapshot.minutes ?? []).sorted { $0.date < $1.date }
        if let first = minutes.first, let last = minutes.last,
           first.date <= now.addingTimeInterval(60), last.date.addingTimeInterval(60) > now {
            // 逐分钟覆盖到的时段（最多 now 之后 60 分钟）以它为准，逐小时只看这之后开始的降水。
            let lookaheadEnd = now.addingTimeInterval(config.minutelyLookahead)
            let coverageEnd = min(last.date.addingTimeInterval(60), lookaheadEnd)
            hourlyNotBefore = coverageEnd
            minutelyEndsWet = minutes.last(where: { $0.date < coverageEnd }).map { isWet($0) } ?? false

            let currentIndex = minutes.lastIndex { $0.date <= now } ?? 0
            var previousWet = isWet(minutes[currentIndex])
            for minute in minutes[(currentIndex + 1)...] where minute.date <= lookaheadEnd {
                let wet = isWet(minute)
                if wet, !previousWet {
                    if let fire = leadFireDate(
                        before: minute.date, lead: config.minutelyLeadTime, minimumLead: config.minutelyMinimumLeadTime
                    ) {
                        result.append(precipitationCandidate(
                            .precipitationMinutely, start: minute.date, fire: fire, type: precipitation(at: minute.date)
                        ))
                    }
                    break
                }
                previousWet = wet
            }
        }

        // 逐小时：每个由不降水转为降水的整点。逐分钟时段末尾还在下的，紧接着的整点不算“开始”。
        var carryWet = minutelyEndsWet
        for (index, hour) in hourly.enumerated() where hour.date > now && hour.date >= hourlyNotBefore {
            let previousWet = carryWet
                || (index > 0 ? isWet(hourly[index - 1]) : Precipitation(category: snapshot.current.category) != nil)
            carryWet = false
            guard isWet(hour), !previousWet else { continue }
            let fire = Self.floorToMinute(hour.date.addingTimeInterval(-config.hourlyLeadTime))
            guard fire > now else { continue }
            guard fire <= windowEnd else { break }
            result.append(precipitationCandidate(
                .precipitationHourly, start: hour.date, fire: fire, type: precipitation(for: hour)
            ))
        }
        return result
    }

    func precipitationCandidate(
        _ trigger: WeatherReminderTrigger, start: Date, fire: Date, type: Precipitation
    ) -> Candidate {
        let when = trigger == .precipitationMinutely
            ? "\(Self.wholeMinutes(from: fire, to: start)) 分钟后有\(type.noun)"
            : "\(hourText(start))前后可能下\(type.noun)"
        return Candidate(
            trigger: trigger, fireDate: fire, scene: type.scene, title: "要下\(type.noun)了",
            body: "\(when)，给你准备了\(type.scene.displayName)的歌",
            precipitationStart: start, precipitation: type
        )
    }

    // MARK: 天气变化

    func temperatureCandidates(
        yesterdayHigh: Double?, settings: WeatherReminderSettings, history: [WeatherReminderRecord]
    ) -> [Candidate] {
        let today = calendar.startOfDay(for: now)
        guard let tomorrow = calendar.date(byAdding: .day, value: 1, to: today) else { return [] }
        // 今天与昨天比；明天与今天的预报比（明早那条落在 24 小时内就先排上，后台刷新不一定赶得上）。
        let comparisons: [(day: Date, previousHigh: Double?)] = [
            (today, yesterdayHigh),
            (tomorrow, dayForecast(forDayOf: today)?.highTemperature),
        ]
        var result: [Candidate] = []
        for comparison in comparisons {
            let day = comparison.day
            guard let previousHigh = comparison.previousHigh, Self.isSaneTemperature(previousHigh),
                  let high = dayForecast(forDayOf: day)?.highTemperature, Self.isSaneTemperature(high)
            else { continue }
            let change = high - previousHigh
            let trigger: WeatherReminderTrigger
            if change <= -config.temperatureChangeThreshold {
                trigger = .temperatureDrop
            } else if change >= config.temperatureChangeThreshold {
                trigger = .temperatureRise
            } else {
                continue
            }
            // 一天最多一条：那天已经发过天气变化类提醒就不再排。发出时刻“晚于 now”会随重排往后挪，
            // 只靠 6 小时去重的话傍晚会再发一次。
            if history.contains(where: { $0.kind == .weatherChange && calendar.isDate($0.sentAt, inSameDayAs: day) }) {
                continue
            }
            // 那天第一个允许的时刻：免打扰结束时（默认 8:00）；已过就立刻（仍须是那天，免打扰里的之后会被丢弃）。
            let dayStart = settings.hasQuietHours ? settings.quietHoursEnd : config.dayStartWithoutQuietHours
            guard let start = dayStart.date(on: day, calendar: calendar) else { continue }
            let fire = start > now ? start : immediateFireDate
            guard calendar.isDate(fire, inSameDayAs: day) else { continue }
            let scene = playScene(at: fire)
            let direction = trigger == .temperatureDrop ? "低" : "高"
            result.append(Candidate(
                trigger: trigger, fireDate: fire, scene: scene,
                title: trigger == .temperatureDrop ? "明显降温" : "明显升温",
                body: "今天最高 \(Self.degrees(high))，比昨天\(direction) \(Self.degrees(abs(change)))，"
                    + "给你准备了\(scene.displayName)的歌"
            ))
        }
        return result
    }

    func firstSnowCandidates(lastSnowSeasonKey: String?, latitude: Double?) -> [Candidate] {
        // 已经在下雪：这一季的雪已经开始了，不再当“第一场”提醒。
        if snapshot.current.category == .snow || hourForecast(containing: now)?.category == .snow { return [] }
        guard let snowHour = hourly.first(where: { $0.date > now && $0.date <= windowEnd && $0.category == .snow }),
              let seasonKey = WeatherReminderPlanner.snowSeasonKey(
                  for: snowHour.date, latitude: latitude, calendar: calendar
              ),
              seasonKey != lastSnowSeasonKey,
              let fire = leadFireDate(
                  before: snowHour.date, lead: config.firstSnowLeadTime, minimumLead: config.firstSnowMinimumLeadTime
              )
        else { return [] }
        return [Candidate(
            trigger: .firstSnow, fireDate: fire, scene: .snowy, title: "入冬后第一场雪",
            body: "\(hourText(snowHour.date))前后可能下雪，给你准备了\(WeatherScene.snowy.displayName)的歌",
            snowSeasonKey: seasonKey, precipitationStart: snowHour.date, precipitation: .snow
        )]
    }

    func clearingCandidates() -> [Candidate] {
        var result: [Candidate] = []
        var wetHours = 0
        var lastWetHour: WeatherHourlyForecast?
        for (index, hour) in hourly.enumerated() {
            // 中间缺了小时就不算连续。
            if index > 0, hour.date.timeIntervalSince(hourly[index - 1].date) > 1.5 * 3600 { wetHours = 0 }
            if isWet(hour) {
                wetHours += 1
                lastWetHour = hour
                continue
            }
            if wetHours >= config.clearingMinimumPrecipitationHours, let lastWetHour,
               Self.isClearSky(hour.category), hour.date > now, hour.date <= windowEnd {
                let noun = precipitation(for: lastWetHour).noun
                let fire = Self.floorToMinute(hour.date)
                let scene = playScene(at: fire)
                result.append(Candidate(
                    trigger: .clearing, fireDate: fire, scene: scene, title: "\(noun)后转晴",
                    body: "下了 \(wetHours) 小时的\(noun)，接下来转晴，给你准备了\(scene.displayName)的歌"
                ))
            }
            wetHours = 0
        }
        return result
    }

    // MARK: 日落、早晨问候

    func sunsetCandidates() -> [Candidate] {
        var result: [Candidate] = []
        for day in daily {
            guard let sunset = day.sunset else { continue }  // 极昼、极夜或数据缺失
            let fire = Self.floorToMinute(sunset.addingTimeInterval(-config.sunsetLeadTime))
            guard fire > now, fire <= windowEnd else { continue }
            // 日落前后那一小时：与这段时间重叠的逐小时预报都要是晴或少云（看得到日落）；没有预报不发。
            let from = sunset.addingTimeInterval(-config.sunsetSkyMargin)
            let to = sunset.addingTimeInterval(config.sunsetSkyMargin)
            let around = hourly.filter { $0.date < to && $0.date.addingTimeInterval(3600) > from }
            guard !around.isEmpty, around.allSatisfy({ Self.isClearSky($0.category) }) else { continue }
            result.append(Candidate(
                trigger: .sunset, fireDate: fire, scene: .sunset, title: "日落时分快到了",
                body: "\(clockText(sunset)) 日落，给你准备了\(WeatherScene.sunset.displayName)的歌"
            ))
        }
        return result
    }

    func morningCandidates(at time: WeatherReminderTimeOfDay) -> [Candidate] {
        let today = calendar.startOfDay(for: now)
        var result: [Candidate] = []
        // 今天的时刻已过就是明天的（仍须在 24 小时内）。
        for offset in 0...1 {
            guard let day = calendar.date(byAdding: .day, value: offset, to: today),
                  let fire = time.date(on: day, calendar: calendar), fire > now, fire <= windowEnd
            else { continue }
            var body = "今日推荐已更新"
            if let forecast = dayForecast(forDayOf: day), Self.isSaneTemperature(forecast.highTemperature) {
                body = "今天\(Self.summary(of: forecast.category)) \(Self.degrees(forecast.highTemperature)) · " + body
            }
            result.append(Candidate(
                trigger: .morningGreeting, fireDate: fire, scene: playScene(at: fire), title: "早上好", body: body
            ))
        }
        return result
    }

    // MARK: 筛选

    func select(
        _ candidates: [Candidate], settings: WeatherReminderSettings, history: [WeatherReminderRecord]
    ) -> [PlannedWeatherReminder] {
        let minimumGap = config.sameKindMinimumInterval
        func tooClose(_ lhs: Date, _ rhs: Date) -> Bool { abs(lhs.timeIntervalSince(rhs)) < minimumGap }

        var pool = candidates.filter { candidate in
            guard candidate.fireDate > now, candidate.fireDate <= windowEnd else { return false }
            // 免打扰时段内不发：直接丢弃，不顺延。
            // 判断：早晨问候不受免打扰限制。它是用户自己定的时刻，而默认的 7:30 本来就落在默认免打扰
            // （22:00–8:00）里，受限的话默认设置下永远发不出。它仍计入每天上限。
            if candidate.kind != .morningGreeting, settings.isInQuietHours(candidate.fireDate, calendar: calendar) {
                return false
            }
            // 同一类 6 小时内不重复（与已发记录比）。
            return !history.contains { $0.kind == candidate.kind && tooClose($0.sentAt, candidate.fireDate) }
        }

        // 入冬首雪与同一场雪的降水提醒只留首雪：首雪的文案已经说了几点前后下雪。
        let firstSnowStarts = pool.filter { $0.trigger == .firstSnow }.compactMap(\.precipitationStart)
        pool.removeAll { candidate in
            guard candidate.kind == .precipitation, candidate.precipitation == .snow,
                  let start = candidate.precipitationStart else { return false }
            return firstSnowStarts.contains { abs($0.timeIntervalSince(start)) <= config.sameSnowTolerance }
        }

        // 按类别优先级（同类按时间先后）逐条收下：同类 6 小时内已收过的跳过（与本次结果比）；
        // 那个自然日已发 + 已收的条数到了上限就跳过。
        func rank(_ kind: WeatherReminderKind) -> Int { WeatherReminderKind.priorityOrder.firstIndex(of: kind) ?? .max }
        pool.sort { (rank($0.kind), $0.fireDate) < (rank($1.kind), $1.fireDate) }
        var accepted: [Candidate] = []
        for candidate in pool {
            if accepted.contains(where: { $0.kind == candidate.kind && tooClose($0.fireDate, candidate.fireDate) }) {
                continue
            }
            let sentThatDay = history.filter { calendar.isDate($0.sentAt, inSameDayAs: candidate.fireDate) }.count
            let plannedThatDay = accepted.filter { calendar.isDate($0.fireDate, inSameDayAs: candidate.fireDate) }.count
            guard sentThatDay + plannedThatDay < settings.dailyLimit else { continue }
            accepted.append(candidate)
        }
        accepted.sort { ($0.fireDate, rank($0.kind)) < ($1.fireDate, rank($1.kind)) }
        return accepted.map { reminder(for: $0) }
    }

    func reminder(for candidate: Candidate) -> PlannedWeatherReminder {
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: candidate.fireDate)
        let stamp = String(
            format: "%04ld%02ld%02ld%02ld%02ld",
            parts.year ?? 0, parts.month ?? 0, parts.day ?? 0, parts.hour ?? 0, parts.minute ?? 0
        )
        return PlannedWeatherReminder(
            id: "weather.\(candidate.kind.rawValue).\(stamp)", trigger: candidate.trigger, fireDate: candidate.fireDate,
            scene: candidate.scene, title: candidate.title, body: candidate.body, snowSeasonKey: candidate.snowSeasonKey
        )
    }

    // MARK: 判断与工具

    func isWet(_ hour: WeatherHourlyForecast) -> Bool {
        Precipitation(category: hour.category) != nil
            || hour.precipitationChance >= config.hourlyPrecipitationChanceThreshold
    }

    func isWet(_ minute: WeatherMinuteForecast) -> Bool {
        minute.precipitationChance >= config.minutePrecipitationChanceThreshold
            && minute.precipitationIntensity >= config.minutePrecipitationIntensityThreshold
    }

    static func isClearSky(_ category: WeatherCategory) -> Bool {
        category == .clear || category == .partlyCloudy
    }

    func precipitation(for hour: WeatherHourlyForecast) -> Precipitation {
        Precipitation(category: hour.category) ?? (hour.temperature <= config.snowTemperatureThreshold ? .snow : .rain)
    }

    func precipitation(at date: Date) -> Precipitation {
        if let hour = hourForecast(containing: date) { return precipitation(for: hour) }
        let current = snapshot.current
        return Precipitation(category: current.category)
            ?? (current.temperature <= config.snowTemperatureThreshold ? .snow : .rain)
    }

    func hourForecast(containing date: Date) -> WeatherHourlyForecast? {
        hourly.last { $0.date <= date && date < $0.date.addingTimeInterval(3600) }
    }

    /// 覆盖 `instant` 的那天（到下一天的开始为止）。
    func dayForecast(covering instant: Date) -> WeatherDailyForecast? {
        for (index, day) in daily.enumerated() {
            let end = index + 1 < daily.count ? daily[index + 1].date : day.date.addingTimeInterval(25 * 3600)
            if day.date <= instant, instant < end { return day }
        }
        return nil
    }

    /// `date` 那天的逐日预报。用那天中午去找：预报的日期是所在地的午夜，时区与 calendar 不同时也不会差出一天。
    func dayForecast(forDayOf date: Date) -> WeatherDailyForecast? {
        calendar.date(bySettingHour: 12, minute: 0, second: 0, of: date).flatMap { dayForecast(covering: $0) }
    }

    /// 发出时刻的情境：那个小时的预报（没有就用当前天气）加那天的日出日落。
    func playScene(at date: Date) -> WeatherScene {
        let weather = hourForecast(containing: date).map {
            WeatherCurrent(
                date: $0.date, condition: $0.condition, isDaylight: $0.isDaylight,
                temperature: $0.temperature, apparentTemperature: $0.apparentTemperature
            )
        } ?? snapshot.current
        let day = dayForecast(covering: date)
        return WeatherSceneMatcher.primaryScene(for: weather, now: date, sunrise: day?.sunrise, sunset: day?.sunset)
    }

    /// `start` 之前 `lead` 发；那一刻已过、但离 `start` 至少还有 `minimumLead` 时立刻发；否则不发。
    func leadFireDate(before start: Date, lead: TimeInterval, minimumLead: TimeInterval) -> Date? {
        let ideal = Self.floorToMinute(start.addingTimeInterval(-lead))
        if ideal > now { return ideal }
        let immediate = immediateFireDate
        guard start.timeIntervalSince(now) >= minimumLead, immediate < start else { return nil }
        return immediate
    }

    /// “立刻”：now + 1 分钟，取到整分钟（id 精确到分钟）。
    var immediateFireDate: Date {
        Self.ceilToMinute(now.addingTimeInterval(config.immediateDelay))
    }

    static func floorToMinute(_ date: Date) -> Date {
        Date(timeIntervalSinceReferenceDate: (date.timeIntervalSinceReferenceDate / 60).rounded(.down) * 60)
    }

    static func ceilToMinute(_ date: Date) -> Date {
        Date(timeIntervalSinceReferenceDate: (date.timeIntervalSinceReferenceDate / 60).rounded(.up) * 60)
    }

    static func wholeMinutes(from start: Date, to end: Date) -> Int {
        Int((end.timeIntervalSince(start) / 60).rounded())
    }

    static func isSaneTemperature(_ celsius: Double) -> Bool {
        celsius.isFinite && abs(celsius) < 200
    }

    static func degrees(_ celsius: Double) -> String {
        "\(Int(celsius.rounded()))°"
    }

    func hourText(_ date: Date) -> String {
        "\(calendar.component(.hour, from: date)) 点"
    }

    func clockText(_ date: Date) -> String {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return String(format: "%ld:%02ld", parts.hour ?? 0, parts.minute ?? 0)
    }

    /// 早晨问候里那天的天气说法（“今天多云 18°”）。
    static func summary(of category: WeatherCategory) -> String {
        switch category {
        case .clear: "晴"
        case .partlyCloudy: "少云"
        case .cloudy: "多云"
        case .fog: "有雾霾"
        case .lightRain: "有小雨"
        case .heavyRain: "有大雨"
        case .thunderstorm: "有雷雨"
        case .snow: "有雪"
        case .sleet: "有雨夹雪"
        case .windy: "风大"
        }
    }
}
