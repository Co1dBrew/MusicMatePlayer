import Foundation
import Testing
@testable import MusicMateCore

struct WeatherWidgetSnapshotTests {
    /// 第一天 0 点（相对时间，与时区无关）。第一天日出 06:00、日落 18:00；第二天日出 06:05、日落 17:55。
    private let midnight = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private let legal = URL(string: "https://weatherkit.apple.com/legal-attribution.html")

    /// 生成时间：第一天 14:20。
    private var now: Date { at(14, minutes: 20) }

    private func at(_ hour: Int, minutes: Int = 0) -> Date {
        midnight.addingTimeInterval(TimeInterval(hour * 3600 + minutes * 60))
    }

    private static let allArtwork = Set(
        WeatherCategory.allCases.flatMap { category in
            [true, false].map { WeatherArtwork.imageName(category: category, isDaylight: $0) }
        } + [WeatherArtwork.unavailableImageName]
    )

    /// 当前天气：14:10 观测，晴，21.5°C。逐小时预报：第一天 12:00 到第三天 0:00（第 12...48 小时），
    /// 默认晴；`hour % 24` 在 6..<18 为白天；气温 10 + hour / 10。
    private func weather(conditions: [Int: WeatherConditionCode] = [:]) -> WeatherSnapshot {
        let hourly = (12...48).map { hour in
            let temperature = 10 + Double(hour) / 10
            return WeatherHourlyForecast(
                date: at(hour), condition: conditions[hour] ?? .clear, isDaylight: (6..<18).contains(hour % 24),
                temperature: temperature, apparentTemperature: temperature, precipitationChance: 0,
                precipitationAmount: nil
            )
        }
        let daily = [
            WeatherDailyForecast(
                date: at(0), condition: .clear, highTemperature: 15, lowTemperature: 10, sunrise: at(6),
                sunset: at(18), precipitationChance: 0, snowfallAmount: nil
            ),
            WeatherDailyForecast(
                date: at(24), condition: .clear, highTemperature: 15, lowTemperature: 10,
                sunrise: at(30, minutes: 5), sunset: at(41, minutes: 55), precipitationChance: 0, snowfallAmount: nil
            ),
        ]
        let current = WeatherCurrent(
            date: at(14, minutes: 10), condition: .clear, isDaylight: true, temperature: 21.5, apparentTemperature: 21.5
        )
        return WeatherSnapshot(
            locationKey: "31.2,121.5", fetchedAt: at(14, minutes: 10), current: current, hourly: hourly, daily: daily
        )
    }

    private func makeWidget(
        now: Date? = nil, hours: Int = 12, conditions: [Int: WeatherConditionCode] = [:],
        artwork: Set<String> = WeatherWidgetSnapshotTests.allArtwork
    ) -> WeatherWidgetSnapshot {
        WeatherWidgetSnapshot.make(
            from: weather(conditions: conditions), now: now ?? self.now, hours: hours, availableArtwork: artwork,
            legalPageURL: legal
        )
    }

    /// 逐小时的条目（去掉第一条当前天气），按第几小时（从第一天 0 点算）索引。
    private func byHour<Value>(
        _ widget: WeatherWidgetSnapshot, _ value: (WeatherWidgetSnapshot.Entry) -> Value
    ) -> [Int: Value] {
        Dictionary(uniqueKeysWithValues: widget.entries.dropFirst().map {
            (Int($0.date.timeIntervalSince(midnight)) / 3600, value($0))
        })
    }

    private func jsonObject(_ widget: WeatherWidgetSnapshot) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: widget.jsonData()) as? [String: Any])
    }

    private func decode(_ object: [String: Any]) throws -> WeatherWidgetSnapshot {
        try WeatherWidgetSnapshot(jsonData: JSONSerialization.data(withJSONObject: object))
    }

    private static func keys(in object: Any) -> Set<String> {
        if let dictionary = object as? [String: Any] {
            return Set(dictionary.keys).union(dictionary.values.flatMap { keys(in: $0) })
        }
        if let array = object as? [Any] {
            return Set(array.flatMap { keys(in: $0) })
        }
        return []
    }

    // MARK: - 生成

    @Test func firstEntryIsCurrentWeatherAtNow() {
        let widget = makeWidget()
        #expect(widget.version == 1)
        #expect(widget.status == .available)
        #expect(widget.generatedAt == now)
        #expect(widget.legalPageURL == legal)
        #expect(widget.entries.first == WeatherWidgetSnapshot.Entry(
            date: now, category: .clear, isDaylight: true, temperature: 21.5, scene: .sunny,
            artworkName: "weather-clear-day"
        ))
        // 当前条目按 now 匹配情境（不是观测时间 14:10）：17:30 已在日落时分（17:15–18:30）里
        #expect(makeWidget(now: at(17, minutes: 30)).entries.first?.scene == .sunset)
    }

    @Test func takesForecastHoursStartingAfterNow() {
        let widget = makeWidget()
        #expect(widget.entries.count == 13)
        #expect(widget.entries.dropFirst().map(\.date) == (15...26).map { at($0) })
        #expect(widget.entries.dropFirst().map(\.temperature) == (15...26).map { 10 + Double($0) / 10 })
        #expect(makeWidget(hours: 3).entries.map(\.date) == [now, at(15), at(16), at(17)])
        #expect(makeWidget(hours: 0).entries.map(\.date) == [now])
        #expect(makeWidget(hours: -1).entries.map(\.date) == [now])
        // 正好在 now 开始的那小时不算“之后”：当前天气已代表它
        #expect(makeWidget(now: at(15), hours: 2).entries.map(\.date) == [at(15), at(16), at(17)])
        // 预报不够时有多少取多少（到第三天 0 点）
        #expect(makeWidget(hours: 100).entries.dropFirst().map(\.date) == (15...48).map { at($0) })
    }

    @Test func artworkFallsBackFromNightToDayThenToUnavailable() {
        let artwork: Set<String> = ["weather-clear-day", "weather-clear-night", "weather-cloudy-day", "weather-unavailable"]
        let widget = makeWidget(conditions: [16: .cloudy, 20: .cloudy, 21: .foggy], artwork: artwork)
        let names = byHour(widget, \.artworkName)
        #expect(widget.entries.first?.artworkName == "weather-clear-day")
        #expect(names[15] == "weather-clear-day")
        #expect(names[16] == "weather-cloudy-day")
        #expect(names[19] == "weather-clear-night")
        #expect(names[20] == "weather-cloudy-day")  // 夜间多云缺夜间版：用白天版
        #expect(names[21] == "weather-unavailable")  // 雾霾两版都没有：通用图
        #expect(makeWidget(artwork: []).entries.allSatisfy { $0.artworkName == WeatherArtwork.unavailableImageName })
    }

    @Test func sceneUsesEachEntrysWeatherAndItsOwnDaysSunriseAndSunset() {
        let scenes = byHour(makeWidget(hours: 24, conditions: [16: .cloudy]), \.scene)
        #expect(scenes[15] == .sunny)
        #expect(scenes[16] == .overcast)
        #expect(scenes[17] == .sunny)  // 日落时分 17:15 才开始
        #expect(scenes[18] == .sunset)  // 第一天日落 18:00
        #expect(scenes[19] == .night)
        #expect(scenes[29] == .night)  // 第二天 05:00，清晨 05:35 才开始
        #expect(scenes[30] == .earlyMorning)  // 第二天 06:00：按第二天的日出 06:05
        #expect(scenes[31] == .earlyMorning)
        #expect(scenes[32] == .sunny)
    }

    @Test func placeholderStatesHaveNoEntries() {
        let cases: [(WeatherWidgetSnapshot, WeatherWidgetSnapshot.Status)] = [
            (.noLocation(generatedAt: now), .noLocation), (.unavailable(generatedAt: now), .unavailable),
        ]
        for (widget, status) in cases {
            #expect(widget.status == status)
            #expect(widget.version == 1)
            #expect(widget.generatedAt == now)
            #expect(widget.entries.isEmpty)
            #expect(widget.legalPageURL == nil)
            #expect(widget.timelineEntries(now: now).isEmpty)
            #expect(widget.nextRefreshDate(now: now) == at(15, minutes: 20))
        }
    }

    // MARK: - JSON

    @Test func jsonRoundTrip() throws {
        let widgets: [WeatherWidgetSnapshot] = [
            makeWidget(), .noLocation(generatedAt: now), .unavailable(generatedAt: now),
            WeatherWidgetSnapshot(generatedAt: now, status: .available, entries: makeWidget().entries, legalPageURL: nil),
        ]
        for widget in widgets {
            #expect(try WeatherWidgetSnapshot(jsonData: widget.jsonData()) == widget)
        }
        // 用默认设置的 JSONDecoder 读也一样
        #expect(try JSONDecoder().decode(WeatherWidgetSnapshot.self, from: makeWidget().jsonData()) == makeWidget())
    }

    @Test func jsonHasNoLocationData() throws {
        let data = try makeWidget().jsonData()
        let object = try JSONSerialization.jsonObject(with: data)
        #expect(Self.keys(in: object) == [
            "version", "generatedAt", "status", "entries", "legalPageURL",
            "date", "category", "isDaylight", "temperature", "scene", "artworkName",
        ])
        let text = try #require(String(data: data, encoding: .utf8))
        #expect(!text.contains(weather().locationKey))
    }

    @Test func undecodableEntryDropsOnlyThatEntry() throws {
        let widget = makeWidget(hours: 3)
        var object = try jsonObject(widget)
        var entries = try #require(object["entries"] as? [Any])
        var second = try #require(entries[1] as? [String: Any])
        second["scene"] = "aurora"  // 更新版本才有的情境
        entries[1] = second
        var third = try #require(entries[2] as? [String: Any])
        third.removeValue(forKey: "temperature")
        entries[2] = third
        entries.append(42)
        object["entries"] = entries
        let decoded = try decode(object)
        #expect(decoded.status == .available)
        #expect(decoded.entries == [widget.entries[0], widget.entries[3]])
    }

    @Test func unsupportedVersionReadsAsUnavailable() throws {
        var object = try jsonObject(makeWidget())
        object["version"] = WeatherWidgetSnapshot.currentVersion + 1
        let newer = try decode(object)
        #expect(newer.version == WeatherWidgetSnapshot.currentVersion + 1)
        #expect(newer.status == .unavailable)
        #expect(newer.entries.isEmpty)
        #expect(newer.legalPageURL == nil)
        #expect(newer.generatedAt == now)
        #expect(newer.timelineEntries(now: now).isEmpty)

        // 新格式连生成时间的写法都变了，也照样读成不可用
        object["generatedAt"] = "2026-11-17T14:20:00Z"
        #expect(try decode(object).status == .unavailable)
        // 不存在的版本 0 同样不可用
        object["version"] = 0
        #expect(try decode(object).status == .unavailable)
        // 没有版本号：不是这份文件，整份解码失败
        object.removeValue(forKey: "version")
        let data = try JSONSerialization.data(withJSONObject: object)
        #expect(throws: (any Error).self) { try WeatherWidgetSnapshot(jsonData: data) }
    }

    @Test func unknownStatusAndBadLegalURLAreTolerated() throws {
        var object = try jsonObject(makeWidget())
        object["status"] = "maintenance"
        object["legalPageURL"] = 42
        let decoded = try decode(object)
        #expect(decoded.status == .unavailable)
        #expect(decoded.legalPageURL == nil)
        #expect(decoded.entries == makeWidget().entries)
        #expect(decoded.timelineEntries(now: now).isEmpty)
    }

    // MARK: - 时间线

    @Test func timelineDropsPastEntriesButKeepsTheCurrentOne() {
        let widget = makeWidget()  // 14:20、15:00 … 第二天 02:00（第 26 小时）
        #expect(widget.timelineEntries(now: now) == widget.entries)
        #expect(widget.timelineEntries(now: at(14, minutes: 59)) == widget.entries)
        #expect(widget.timelineEntries(now: at(16)).map(\.date) == (16...26).map { at($0) })
        #expect(widget.timelineEntries(now: at(16, minutes: 30)).map(\.date) == (16...26).map { at($0) })
        #expect(widget.timelineEntries(now: at(26, minutes: 59)).map(\.date) == [at(26)])
        // 最晚的一条也已开始满 1 小时：数据太旧
        #expect(widget.timelineEntries(now: at(27)).isEmpty)
        #expect(widget.timelineEntries(now: at(40)).isEmpty)
        // 时钟被调回、全在 now 之后：原样返回
        #expect(widget.timelineEntries(now: at(13)) == widget.entries)
        // 顺序乱了也按时间排
        let shuffled = WeatherWidgetSnapshot(
            generatedAt: now, status: .available, entries: Array(widget.entries.reversed()), legalPageURL: nil
        )
        #expect(shuffled.timelineEntries(now: now) == widget.entries)
    }

    @Test func nextRefreshIsWhenTheLatestEntryExpires() {
        let widget = makeWidget()
        #expect(widget.nextRefreshDate(now: now) == at(27))
        #expect(widget.nextRefreshDate(now: at(26, minutes: 59)) == at(27))
        // 已经太旧：1 小时后再看
        #expect(widget.nextRefreshDate(now: at(27)) == at(28))
        #expect(widget.nextRefreshDate(now: at(40, minutes: 5)) == at(41, minutes: 5))
    }

    // MARK: - 文件

    @Test func fileLayoutInAppGroupContainer() {
        let container = URL(filePath: "/tmp/group", directoryHint: .isDirectory)
        func path(_ url: URL) -> String { url.path(percentEncoded: false) }
        #expect(path(WeatherWidgetSnapshot.fileURL(in: container)) == "/tmp/group/weather-widget.json")
        #expect(WeatherWidgetSnapshot.artworkFileName(for: "weather-clear-night") == "weather-clear-night.png")
        #expect(
            path(WeatherWidgetSnapshot.artworkFileURL(named: "weather-clear-night", in: container))
                == "/tmp/group/widget-artwork/weather-clear-night.png"
        )
        #expect(
            path(WeatherWidgetSnapshot.attributionMarkFileURL(darkAppearance: false, in: container))
                == "/tmp/group/widget-artwork/apple-weather-mark-light.png"
        )
        #expect(
            path(WeatherWidgetSnapshot.attributionMarkFileURL(darkAppearance: true, in: container))
                == "/tmp/group/widget-artwork/apple-weather-mark-dark.png"
        )
    }
}
