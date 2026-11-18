#if DEBUG_PANEL
import Foundation
import MusicMateCore

/// 天气回顾的示例收听日志（截图钩子 `-MMDemoScreen weatherRecap[:insufficient]`、单测用）。
///
/// 纯函数：同样的资料库、`now` 与日历得到同样的结果。在 `now` 所在的月份里取 `dayCount` 天（从今天起往前隔一天取一天；
/// 本月已过的日子不够时用本月别的日子补，可能在今天之后），每天一种天气（按 ``dayPlans`` 轮流：晴、小雨、阴、夜晚、大风……，
/// 温度带有舒适也有冷，出得了“最热 / 最冷的那天”），每天 4 条记录：这种天气的“最爱”播完两次、另一首播完一次、再一首跳过。
/// 同一种天气的“最爱”相同，所以每种情境都有明确的最常听的歌与艺人。引用都取自给定资料库。
nonisolated enum WeatherRecapSampleGenerator {
    struct DayPlan: Sendable {
        var scene: WeatherScene
        var isDaylight: Bool
        var temperatureBand: TemperatureBand
    }

    /// 按日期先后轮流用的天气：雨天 3 天，晴天 2 天，阴、夜晚、大风各 1 天；舒适的只有两个晴天（后一个是“最热的那天”）。
    static let dayPlans: [DayPlan] = [
        DayPlan(scene: .sunny, isDaylight: true, temperatureBand: .comfortable),
        DayPlan(scene: .rainy, isDaylight: true, temperatureBand: .cold),
        DayPlan(scene: .overcast, isDaylight: true, temperatureBand: .cold),
        DayPlan(scene: .night, isDaylight: false, temperatureBand: .cold),
        DayPlan(scene: .rainy, isDaylight: true, temperatureBand: .cold),
        DayPlan(scene: .windy, isDaylight: true, temperatureBand: .cold),
        DayPlan(scene: .sunny, isDaylight: true, temperatureBand: .comfortable),
        DayPlan(scene: .rainy, isDaylight: true, temperatureBand: .cold),
    ]

    /// `weatherRecap`：8 天，够看回顾。
    static let readyDayCount = 8
    /// `weatherRecap:insufficient`：3 天，还差 2 天。
    static let insufficientDayCount = 3

    static func events(library: [TrackItem], now: Date, calendar: Calendar, dayCount: Int) -> [ListeningEvent] {
        guard !library.isEmpty, dayCount > 0,
              let monthStart = calendar.dateInterval(of: .month, for: now)?.start,
              let daysInMonth = calendar.range(of: .day, in: .month, for: now)?.count
        else { return [] }
        let today = calendar.component(.day, from: now)
        var days = Array(stride(from: today, through: 1, by: -2).prefix(dayCount))
        if days.count < dayCount {
            days += (1...daysInMonth).filter { !days.contains($0) }.prefix(dayCount - days.count)
        }
        var events: [ListeningEvent] = []
        for (index, day) in days.sorted().enumerated() {
            let plan = dayPlans[index % dayPlans.count]
            let hour = plan.isDaylight ? 9 + index % 6 : 21
            guard let date = calendar.date(byAdding: .day, value: day - 1, to: monthStart),
                  var start = calendar.date(bySettingHour: hour, minute: 0, second: 0, of: date)
            else { continue }
            let weather = ListeningWeather(scene: plan.scene, isDaylight: plan.isDaylight, temperatureBand: plan.temperatureBand)
            let base = (WeatherScene.allCases.firstIndex(of: plan.scene) ?? 0) * 7
            let favorite = library[base % library.count]
            let picks: [(TrackItem, ListeningEndReason)] = [
                (favorite, .completed),
                (library[(base + 3 + index) % library.count], .completed),
                (favorite, .completed),
                (library[(base + 5 + index) % library.count], .skipped),
            ]
            for (track, reason) in picks {
                let seconds: TimeInterval = reason == .skipped ? 12 : (track.duration ?? 240)
                events.append(ListeningEvent(
                    track: track.ref, startAt: start, observedSeconds: seconds, endReason: reason, weather: weather
                ))
                start = start.addingTimeInterval(seconds + 5)
            }
        }
        return events
    }
}

extension AppEnvironment {
    /// `-MMDemoScreen weatherRecap[:insufficient]`：切到假数据、换成模拟天气（同 `weatherMusic`：白天小雨、测试城市），
    /// 清空收听日志后写入 ``WeatherRecapSampleGenerator`` 的示例记录（够：8 天；`insufficient`：3 天），会开启记录。
    func prepareWeatherRecapDemo(insufficient: Bool, now: Date = Date()) async {
        useMockData = true
        await prepareWeatherDemo(.demoDefault)
        guard listening.isAvailable else { return }
        try? await listening.clearAll()
        let query = LibraryQuery(limit: ListeningLogSampleGenerator.librarySampleSize)
        guard let page = try? await repository.librarySongs(query) else { return }
        let events = WeatherRecapSampleGenerator.events(
            library: page.items, now: now, calendar: .current,
            dayCount: insufficient ? WeatherRecapSampleGenerator.insufficientDayCount : WeatherRecapSampleGenerator.readyDayCount
        )
        if !listening.isEnabled { listening.setEnabled(true) }
        try? await listening.appendSampleEvents(events)
    }
}
#endif
