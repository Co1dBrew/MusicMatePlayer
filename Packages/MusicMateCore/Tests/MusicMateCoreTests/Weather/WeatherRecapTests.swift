import Foundation
import Testing
@testable import MusicMateCore

/// 天气回顾的月度统计（FR-WX-12）。
struct WeatherRecapTests {
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return calendar
    }()
    private static let november = WeatherRecapMonth(year: 2026, month: 11)

    private static func ref(_ n: Int) -> TrackRef { TrackRef(libraryId: "i.\(n)", catalogId: "c\(n)")! }
    private static let unknown = TrackRef(catalogId: "x.unknown")!
    private static let library = [
        RuleTrack(ref: ref(1), title: "晴天", artistName: "周杰伦"),
        RuleTrack(ref: ref(2), title: "七里香", artistName: "周杰伦"),
        RuleTrack(ref: ref(3), title: "Shake It Off", artistName: "Taylor Swift"),
        RuleTrack(ref: ref(4), title: "Love Story", artistName: "taylor swift"), // 艺人名与上一首归并
        RuleTrack(ref: ref(5), title: "后来", artistName: "刘若英"),
        RuleTrack(ref: ref(6), title: "无名", artistName: " "),                  // 艺人名为空：不计艺人
    ]

    /// 2026 年 `month` 月 `day` 日 `hour` 点（上海时间）的一条记录；`scene` 为 `nil` 时不带天气。
    private static func event(
        _ ref: TrackRef, day: Int, hour: Int = 12, month: Int = 11,
        _ scene: WeatherScene? = .sunny, band: TemperatureBand = .comfortable,
        _ reason: ListeningEndReason = .completed
    ) -> ListeningEvent {
        ListeningEvent(
            track: ref,
            startAt: calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour))!,
            observedSeconds: 200,
            endReason: reason,
            weather: scene.map { ListeningWeather(scene: $0, isDaylight: true, temperatureBand: band) }
        )
    }

    /// `count` 条同样的记录，依次落在 11 月 1–5 日（舒适）。
    private static func events(
        _ ref: TrackRef, _ count: Int, _ scene: WeatherScene?, _ reason: ListeningEndReason = .completed
    ) -> [ListeningEvent] {
        (0..<count).map { event(ref, day: $0 % 5 + 1, hour: 8 + $0, scene, reason) }
    }

    private static func make(_ events: [ListeningEvent], minimumDays: Int = 5) -> WeatherRecapResult {
        WeatherRecap.make(
            events: events, library: library, month: november, calendar: calendar,
            config: WeatherRecapConfig(minimumDays: minimumDays)
        )
    }

    /// 2026 年 11 月 `day` 日 0 点（上海时间）。
    private static func startOfDay(_ day: Int) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 11, day: day))!
    }

    @Test func needsFiveDaysWithWeather() throws {
        // 4 天有天气（2 日 3 条，含跳过的、对应不到资料库的）；5、6 日只有没带天气的记录，不计天数。
        var events: [ListeningEvent] = (1...4).map { Self.event(Self.ref(1), day: $0) }
        events += [
            Self.event(Self.ref(2), day: 2, hour: 20),
            Self.event(Self.unknown, day: 2, hour: 21, .rainy, .skipped),
            Self.event(Self.ref(1), day: 5, nil),
            Self.event(Self.ref(1), day: 6, nil),
        ]
        let short = Self.make(events)
        #expect(short == .insufficient(daysWithWeather: 4, required: 5))
        #expect(short.missingDays == 1)
        #expect(short.recap == nil)

        // 只有一条跳过的、对应不到资料库的记录，也算有天气记录的一天。
        events.append(Self.event(Self.unknown, day: 30, .rainy, .skipped))
        let result = Self.make(events)
        #expect(result.missingDays == 0)
        let recap = try #require(result.recap)
        #expect(recap.month == Self.november)
        #expect(recap.daysWithWeather == 5)

        #expect(Self.make(events, minimumDays: 6) == .insufficient(daysWithWeather: 5, required: 6))
        #expect(Self.make([]) == .insufficient(daysWithWeather: 0, required: 5))
    }

    @Test func countsLocalDaysOfTheMonthOnly() throws {
        let events: [ListeningEvent] = [
            Self.event(Self.ref(1), day: 31, hour: 23, month: 10), // 上月最后一天
            Self.event(Self.ref(1), day: 1, hour: 0, month: 12),   // 下月第一天
            Self.event(Self.ref(1), day: 1, hour: 0),
            Self.event(Self.ref(1), day: 30, hour: 23),
        ]
        #expect(Self.make(events) == .insufficient(daysWithWeather: 2, required: 5))

        // 本地日期按传入日历的时区：UTC 10 月 31 日 17 点是上海 11 月 1 日 1 点，UTC 11 月 30 日 17 点是上海 12 月 1 日 1 点。
        let utc: Calendar = {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(identifier: "UTC")!
            return calendar
        }()
        func record(month: Int, day: Int) -> ListeningEvent {
            ListeningEvent(
                track: Self.ref(1),
                startAt: utc.date(from: DateComponents(year: 2026, month: month, day: day, hour: 17))!,
                observedSeconds: 200, endReason: .completed,
                weather: ListeningWeather(scene: .sunny, isDaylight: true, temperatureBand: .comfortable)
            )
        }
        func result(_ event: ListeningEvent, _ calendar: Calendar) -> WeatherRecapResult {
            WeatherRecap.make(events: [event], library: Self.library, month: Self.november, calendar: calendar)
        }
        #expect(result(record(month: 10, day: 31), Self.calendar) == .insufficient(daysWithWeather: 1, required: 5))
        #expect(result(record(month: 10, day: 31), utc) == .insufficient(daysWithWeather: 0, required: 5))
        #expect(result(record(month: 11, day: 30), Self.calendar) == .insufficient(daysWithWeather: 0, required: 5))
        #expect(result(record(month: 11, day: 30), utc) == .insufficient(daysWithWeather: 1, required: 5))

        let lateOctober = record(month: 10, day: 31).startAt
        #expect(WeatherRecapMonth(containing: lateOctober, calendar: Self.calendar) == Self.november)
        #expect(WeatherRecapMonth(containing: lateOctober, calendar: utc) == WeatherRecapMonth(year: 2026, month: 10))
        let interval = try #require(Self.november.dateInterval(in: Self.calendar))
        #expect(interval.start == Self.startOfDay(1))
        #expect(interval.end == Self.calendar.date(from: DateComponents(year: 2026, month: 12, day: 1)))
        #expect(WeatherRecapMonth(year: 2026, month: 13).dateInterval(in: Self.calendar) == nil)
    }

    @Test func scenesCountDaysAndListensSortedByDays() throws {
        let events: [ListeningEvent] = [
            // 雨天：3 天 4 次（含跳过的、对应不到资料库的）
            Self.event(Self.ref(1), day: 1, .rainy),
            Self.event(Self.ref(1), day: 1, hour: 13, .rainy, .skipped),
            Self.event(Self.unknown, day: 2, .rainy),
            Self.event(Self.ref(5), day: 3, .rainy),
            // 晴天：2 天 3 次
            Self.event(Self.ref(3), day: 4),
            Self.event(Self.ref(3), day: 4, hour: 13),
            Self.event(Self.ref(3), day: 5),
            // 阴天：2 天 2 次（天数与晴天相同、次数少，排在后）
            Self.event(Self.ref(2), day: 1, hour: 20, .overcast),
            Self.event(Self.ref(2), day: 6, .overcast),
            // 夜晚、雪天：各 1 天 1 次，按情境的声明顺序雪天在前
            Self.event(Self.ref(2), day: 7, hour: 23, .night),
            Self.event(Self.ref(2), day: 7, hour: 22, .snowy),
        ]
        let recap = try #require(Self.make(events).recap)
        #expect(recap.daysWithWeather == 7)
        #expect(recap.scenes.map(\.scene) == [.rainy, .sunny, .overcast, .snowy, .night])
        #expect(recap.scenes.map(\.days) == [3, 2, 2, 1, 1])
        #expect(recap.scenes.map(\.listenCount) == [4, 3, 2, 1, 1])
    }

    @Test func topTrackAndArtistCountOnlyUnskippedLibraryPlays() throws {
        let events = [
            Self.events(Self.ref(1), 2, .rainy),
            Self.events(Self.ref(1), 3, .rainy, .skipped),        // 跳过：只计入天数、次数
            Self.events(Self.ref(2), 2, .rainy, .switched),       // 切歌也算播放
            Self.events(Self.ref(3), 3, .rainy),
            Self.events(TrackRef(catalogId: "c3")!, 1, .rainy),   // 只有 catalogId：对应到第 3 首
            Self.events(Self.ref(4), 2, .rainy),
            Self.events(Self.unknown, 6, .rainy),                 // 对应不到资料库：只计入天数、次数
            Self.events(Self.ref(6), 2, .sunny),
            Self.events(Self.unknown, 1, .overcast),
            Self.events(Self.ref(1), 1, .overcast, .skipped),
        ].flatMap { $0 }
        let recap = try #require(Self.make(events).recap)

        let rainy = try #require(recap.scenes.first(where: { $0.scene == .rainy }))
        #expect(rainy.listenCount == 19)
        // 算上跳过的“晴天”有 5 次、周杰伦有 7 次；不算跳过的，分别只有 2、4 次。
        #expect(rainy.topTrack == WeatherRecapTrack(
            ref: Self.ref(3), title: "Shake It Off", artistName: "Taylor Swift", playCount: 4
        ))
        // “Taylor Swift” 4 次 +“taylor swift” 2 次归并，显示名取资料库里靠前的写法。
        #expect(rainy.topArtist == WeatherRecapArtist(name: "Taylor Swift", playCount: 6))

        let sunny = try #require(recap.scenes.first(where: { $0.scene == .sunny }))
        #expect(sunny.topTrack == WeatherRecapTrack(ref: Self.ref(6), title: "无名", artistName: " ", playCount: 2))
        #expect(sunny.topArtist == nil)

        let overcast = try #require(recap.scenes.first(where: { $0.scene == .overcast }))
        #expect(overcast.listenCount == 2)
        #expect(overcast.topTrack == nil)
        #expect(overcast.topArtist == nil)

        // 温度带全都一样：分不出最热、最冷那天；英文艺人名与中文之间加空格。
        #expect(recap.highlights == [WeatherRecapHighlight(
            kind: .rainyDayArtist(WeatherRecapArtist(name: "Taylor Swift", playCount: 6)),
            text: "下雨天你最常听 Taylor Swift"
        )])
    }

    @Test func tiesBreakByCompletionsThenNames() throws {
        let events = [
            Self.events(Self.ref(1), 2, .sunny),                  // 晴天：都是 2 次，播完多的“晴天”在前
            Self.events(Self.ref(2), 1, .sunny),
            Self.events(Self.ref(2), 1, .sunny, .switched),
            Self.events(Self.ref(5), 1, .snowy),                  // 雪天：次数、播完都一样，按名字键
            Self.events(Self.ref(1), 1, .snowy),
            Self.events(Self.ref(3), 2, .night),                  // 夜晚：艺人 2 比 2，按名字键
            Self.events(Self.ref(1), 1, .night),
            Self.events(Self.ref(2), 1, .night),
            Self.events(Self.unknown, 5, .overcast),
        ].flatMap { $0 }
        let recap = try #require(Self.make(events).recap)
        func scene(_ scene: WeatherScene) -> WeatherRecapScene? { recap.scenes.first(where: { $0.scene == scene }) }

        #expect(scene(.sunny)?.topTrack?.title == "晴天")
        #expect(scene(.sunny)?.topArtist == WeatherRecapArtist(name: "周杰伦", playCount: 4))
        #expect(scene(.snowy)?.topTrack?.title == "后来")
        #expect(scene(.snowy)?.topArtist?.name == "刘若英")
        #expect(scene(.night)?.topTrack?.title == "Shake It Off")
        #expect(scene(.night)?.topArtist == WeatherRecapArtist(name: "Taylor Swift", playCount: 2))
        // 与记录的先后顺序无关。
        #expect(Self.make(events.reversed()) == Self.make(events))
    }

    @Test func hottestAndColdestDays() throws {
        let events: [ListeningEvent] = [
            Self.event(Self.ref(1), day: 1),
            Self.event(Self.ref(2), day: 2, band: .hot),                       // 热，但只有 1 条
            Self.event(Self.ref(3), day: 3, band: .hot),
            Self.event(Self.ref(3), day: 3, hour: 13, band: .hot),             // 热、2 条，但比 5 日早
            Self.event(Self.ref(1), day: 4, band: .cold),
            Self.event(Self.ref(1), day: 4, hour: 13, band: .cold),
            Self.event(Self.ref(1), day: 4, hour: 14, band: .cold),
            Self.event(Self.ref(4), day: 5, band: .hot),
            Self.event(Self.ref(1), day: 5, hour: 13, band: .hot, .skipped),   // 跳过的计入当天记录数，不算最常听
            Self.event(Self.ref(5), day: 6, band: .hot),                       // 较晚，但只有 1 条
            Self.event(Self.ref(2), day: 7, band: .frigid),
            Self.event(Self.ref(5), day: 8, hour: 9),
            Self.event(Self.ref(5), day: 8, hour: 22, band: .frigid),          // 最低温度带严寒、2 条
        ]
        let recap = try #require(Self.make(events).recap)
        #expect(recap.highlights == [
            WeatherRecapHighlight(
                kind: .hottestDay(
                    date: Self.startOfDay(5), band: .hot,
                    track: WeatherRecapTrack(ref: Self.ref(4), title: "Love Story", artistName: "taylor swift", playCount: 1)
                ),
                text: "最热的那天（11月5日）你在听《Love Story》"
            ),
            WeatherRecapHighlight(
                kind: .coldestDay(
                    date: Self.startOfDay(8), band: .frigid,
                    track: WeatherRecapTrack(ref: Self.ref(5), title: "后来", artistName: "刘若英", playCount: 2)
                ),
                text: "最冷的那天（11月8日）你在听《后来》"
            ),
        ])
    }

    @Test func extremeDayWithoutCountedSongIsLeftOut() throws {
        let events: [ListeningEvent] = [
            // 1 日最热，但只有对应不到资料库的、跳过的记录：不出“最热的那天”，也不改用别的天。
            Self.event(Self.unknown, day: 1, band: .scorching),
            Self.event(Self.ref(1), day: 1, hour: 13, band: .scorching, .skipped),
            Self.event(Self.ref(2), day: 2),
            Self.event(Self.ref(1), day: 2, hour: 20, .rainy),
            Self.event(Self.ref(2), day: 3),
            Self.event(Self.ref(2), day: 4),
            Self.event(Self.ref(2), day: 4, hour: 13),
            Self.event(Self.ref(2), day: 5),
        ]
        let recap = try #require(Self.make(events).recap)
        // 最冷：2–5 日都是舒适，2 日、4 日各 2 条，取较晚的 4 日。
        #expect(recap.highlights.map(\.text) == ["最冷的那天（11月4日）你在听《七里香》", "下雨天你最常听周杰伦"])
        #expect(recap.highlights.first?.kind == WeatherRecapHighlight.Kind.coldestDay(
            date: Self.startOfDay(4), band: .comfortable,
            track: WeatherRecapTrack(ref: Self.ref(2), title: "七里香", artistName: "周杰伦", playCount: 2)
        ))
    }
}
