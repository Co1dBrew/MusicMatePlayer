import Foundation

// MARK: - 月份

/// 天气回顾（PRD FR-WX-12）统计的月份：`calendar` 里的某年某月。
///
/// 年、月直接取日历组件，不经 `DateFormatter`；App 应传公历、时区设为当前时区（同 ``DailyMixDay``）。
public struct WeatherRecapMonth: Sendable, Hashable {
    /// 年（`calendar` 的纪年）。
    public var year: Int
    /// 月，从 1 起。
    public var month: Int

    public init(year: Int, month: Int) {
        self.year = year
        self.month = month
    }

    /// `date` 在 `calendar`（含其时区）里所在的月；“本月”传当前时间。
    public init(containing date: Date, calendar: Calendar) {
        let parts = calendar.dateComponents([.year, .month], from: date)
        self.init(year: parts.year ?? 0, month: parts.month ?? 0)
    }

    /// 这个月在 `calendar` 里的范围：1 日 0 点到下月 1 日 0 点（判断记录是否在内时 `end` 不含）。
    /// 年月不存在（如 13 月）时为 `nil`。
    public func dateInterval(in calendar: Calendar) -> DateInterval? {
        guard let firstDay = calendar.date(from: DateComponents(year: year, month: month, day: 1)),
              WeatherRecapMonth(containing: firstDay, calendar: calendar) == self
        else { return nil }
        return calendar.dateInterval(of: .month, for: firstDay)
    }
}

// MARK: - 参数与结果

/// ``WeatherRecap/make(events:library:month:calendar:config:)`` 的参数。
public struct WeatherRecapConfig: Sendable, Hashable {
    /// 这个月至少要有几天有天气记录才出回顾（PRD FR-WX-12：5 天）。
    public var minimumDays: Int

    public init(minimumDays: Int = 5) {
        self.minimumDays = minimumDays
    }
}

/// 天气回顾的结果。
public enum WeatherRecapResult: Sendable, Hashable {
    /// 这个月有天气记录的天数（`daysWithWeather`）不足 `required` 天：界面写“还差 N 天”（N 即 ``missingDays``），
    /// 不编造回顾。
    case insufficient(daysWithWeather: Int, required: Int)
    /// 数据够了。
    case ready(WeatherRecap)

    /// 还差几天才能出回顾；``ready(_:)`` 时为 0。
    public var missingDays: Int {
        switch self {
        case let .insufficient(days, required): max(required - days, 0)
        case .ready: 0
        }
    }

    /// 回顾；数据不足时为 `nil`。
    public var recap: WeatherRecap? {
        switch self {
        case let .ready(recap): recap
        case .insufficient: nil
        }
    }
}

/// 一个月的天气回顾（PRD FR-WX-12，只在 App 内显示）：各情境下有收听的天数、收听次数、最常听的歌与艺人，
/// 以及“最热的那天你在听……”这类亮点。由 ``make(events:library:month:calendar:config:)`` 计算。
public struct WeatherRecap: Sendable, Hashable {
    /// 统计的月份。
    public var month: WeatherRecapMonth
    /// 这个月有天气记录的天数。
    public var daysWithWeather: Int
    /// 这个月出现过的情境：有收听的天数多的在前，同天数按收听次数多的在前，再按 ``WeatherScene`` 的声明顺序。
    public var scenes: [WeatherRecapScene]
    /// 亮点，依次为最热那天、最冷那天、下雨天最常听的艺人；没有数据的不出，可能为空。
    public var highlights: [WeatherRecapHighlight]

    public init(
        month: WeatherRecapMonth,
        daysWithWeather: Int,
        scenes: [WeatherRecapScene],
        highlights: [WeatherRecapHighlight]
    ) {
        self.month = month
        self.daysWithWeather = daysWithWeather
        self.scenes = scenes
        self.highlights = highlights
    }
}

/// 一种情境在这个月的统计。
public struct WeatherRecapScene: Sendable, Hashable, Identifiable {
    public var scene: WeatherScene
    /// 这个月在这个情境下有收听的天数（同一天在几种情境下都有收听时，各算一天）。
    public var days: Int
    /// 这个月在这个情境下的收听次数：全部记录条数，含跳过的、对应不到资料库的
    /// （同“雨天常听”卡片“你在雨天听过 N 次”的口径）。
    public var listenCount: Int
    /// 最常听的歌；这个情境的记录都被跳过或都对应不到资料库时为 `nil`。
    public var topTrack: WeatherRecapTrack?
    /// 最常听的艺人；同上，艺人名为空的歌也不计。
    public var topArtist: WeatherRecapArtist?

    public var id: WeatherScene { scene }

    public init(
        scene: WeatherScene,
        days: Int,
        listenCount: Int,
        topTrack: WeatherRecapTrack?,
        topArtist: WeatherRecapArtist?
    ) {
        self.scene = scene
        self.days = days
        self.listenCount = listenCount
        self.topTrack = topTrack
        self.topArtist = topArtist
    }
}

/// 回顾里的一首歌（资料库曲目）。
public struct WeatherRecapTrack: Sendable, Hashable {
    /// 资料库曲目的引用（记录所对应的那首，可直接用来播放）。
    public var ref: TrackRef
    public var title: String
    public var artistName: String
    /// 播放次数，不含跳过的。
    public var playCount: Int

    public init(ref: TrackRef, title: String, artistName: String, playCount: Int) {
        self.ref = ref
        self.title = title
        self.artistName = artistName
        self.playCount = playCount
    }
}

/// 回顾里的一位艺人。
public struct WeatherRecapArtist: Sendable, Hashable {
    /// 显示名：名字按 ``PreferenceProfile/nameKey(_:)`` 归并，取资料库里下标最小那首歌上的写法。
    public var name: String
    /// 播放次数，不含跳过的。
    public var playCount: Int

    public init(name: String, playCount: Int) {
        self.name = name
        self.playCount = playCount
    }
}

/// 一条亮点，如“最热的那天（11月3日）你在听《歌名》”。
public struct WeatherRecapHighlight: Sendable, Hashable {
    public enum Kind: Sendable, Hashable {
        /// 最热那天：`date` 为那天 0 点，`band` 为那天记录到的最高温度带，`track` 为那天最常听的歌。
        case hottestDay(date: Date, band: TemperatureBand, track: WeatherRecapTrack)
        /// 最冷那天：`band` 为那天记录到的最低温度带，其余同 ``hottestDay(date:band:track:)``。
        case coldestDay(date: Date, band: TemperatureBand, track: WeatherRecapTrack)
        /// 下雨天最常听的艺人（雨天情境的 ``WeatherRecapScene/topArtist``）。
        case rainyDayArtist(WeatherRecapArtist)
    }

    public var kind: Kind
    /// 界面直接显示的文案。
    public var text: String

    public init(kind: Kind, text: String) {
        self.kind = kind
        self.text = text
    }
}

// MARK: - 统计

extension WeatherRecap {
    /// `month` 的天气回顾（PRD FR-WX-12）。纯函数，只在端上计算；结果与 `events` 的先后顺序无关。
    ///
    /// - 只用 `startAt` 按 `calendar` 的本地日期落在这个月、且带天气的记录。没带天气的（旧记录、当时没有天气数据）
    ///   不计天数，也不属于任何情境。
    /// - 有天气记录的天数不足 ``WeatherRecapConfig/minimumDays`` 时为
    ///   ``WeatherRecapResult/insufficient(daysWithWeather:required:)``。
    /// - 天数、收听次数算全部记录，含跳过的、对应不到资料库的；“最常听”的歌与艺人只算没被跳过、能对应到资料库的
    ///   记录（对应规则同 ``LocalRecommender``，口径同 ``WeatherHabitBuilder``）：次数多的在前，并列按播完次数多的，
    ///   再按名字键（``PreferenceProfile/nameKey(_:)``）、资料库下标。
    /// - 最热那天：每天取当天记录到的最高温度带，取最高的那天；并列取当天记录（全部记录）多的，再取较晚的。
    ///   每天的最高温度带都一样时分不出哪天最热，不出这一条；那天没有可计的歌（都被跳过或对应不到资料库）也不出，
    ///   不改用别的天。最冷那天同理，取每天记录到的最低温度带。
    /// - 下雨天：雨天情境最常听的艺人；没有时不出。
    public static func make(
        events: [ListeningEvent],
        library: [RuleTrack],
        month: WeatherRecapMonth,
        calendar: Calendar,
        config: WeatherRecapConfig = .init()
    ) -> WeatherRecapResult {
        var sceneStats: [WeatherScene: SceneStats] = [:]
        var dayStats: [Int: DayStats] = [:]  // 键为几号
        if let interval = month.dateInterval(in: calendar) {
            var refIndex = LibraryRefIndex(library)
            for event in events {
                guard let weather = event.weather,
                      interval.start <= event.startAt, event.startAt < interval.end
                else { continue }
                let day = calendar.component(.day, from: event.startAt)
                // 跳过的不计入“最常听”，不用查资料库。
                let play: Play? = event.endReason == .skipped
                    ? nil
                    : refIndex.index(of: event.track).map { Play(index: $0, completed: event.endReason == .completed) }
                sceneStats[weather.scene, default: SceneStats()].add(day: day, play: play)
                dayStats[day, default: DayStats(anyTime: event.startAt, band: weather.temperatureBand)]
                    .add(band: weather.temperatureBand, play: play)
            }
        }
        guard dayStats.count >= config.minimumDays else {
            return .insufficient(daysWithWeather: dayStats.count, required: config.minimumDays)
        }

        let ranking = Ranking(library: library, indices: sceneStats.values.flatMap(\.tally.keys))
        let order = WeatherScene.allCases
        let scenes = sceneStats.map { scene, stats in
            WeatherRecapScene(
                scene: scene, days: stats.days.count, listenCount: stats.listens,
                topTrack: ranking.topTrack(stats.tally), topArtist: ranking.topArtist(stats.tally)
            )
        }.sorted { lhs, rhs in
            (-lhs.days, -lhs.listenCount, order.firstIndex(of: lhs.scene) ?? 0)
                < (-rhs.days, -rhs.listenCount, order.firstIndex(of: rhs.scene) ?? 0)
        }

        var highlights: [WeatherRecapHighlight] = []
        if let hottest = extremeDay(dayStats, score: { warmth($0.warmest) }),
           let track = ranking.topTrack(hottest.stats.tally) {
            highlights.append(WeatherRecapHighlight(
                kind: .hottestDay(
                    date: calendar.startOfDay(for: hottest.stats.anyTime), band: hottest.stats.warmest, track: track
                ),
                text: "最热的那天（\(month.month)月\(hottest.day)日）你在听《\(track.title)》"
            ))
        }
        if let coldest = extremeDay(dayStats, score: { -warmth($0.coldest) }),
           let track = ranking.topTrack(coldest.stats.tally) {
            highlights.append(WeatherRecapHighlight(
                kind: .coldestDay(
                    date: calendar.startOfDay(for: coldest.stats.anyTime), band: coldest.stats.coldest, track: track
                ),
                text: "最冷的那天（\(month.month)月\(coldest.day)日）你在听《\(track.title)》"
            ))
        }
        if let artist = scenes.first(where: { $0.scene == .rainy })?.topArtist {
            highlights.append(WeatherRecapHighlight(
                kind: .rainyDayArtist(artist),
                text: ReasonText.join("下雨天你最常听", artist.name.trimmingCharacters(in: .whitespaces))
            ))
        }
        return .ready(WeatherRecap(
            month: month, daysWithWeather: dayStats.count, scenes: scenes, highlights: highlights
        ))
    }

    /// 温度带的冷热顺序，越热越大。
    private static func warmth(_ band: TemperatureBand) -> Int {
        switch band {
        case .frigid: 0
        case .cold: 1
        case .comfortable: 2
        case .hot: 3
        case .scorching: 4
        }
    }

    /// `score` 最高的那天（键为几号）：并列取当天记录多的，再取较晚的。每天的 `score` 都一样时为 `nil`（分不出来）。
    private static func extremeDay(
        _ days: [Int: DayStats], score: (DayStats) -> Int
    ) -> (day: Int, stats: DayStats)? {
        guard let best = days.max(by: { lhs, rhs in
                  (score(lhs.value), lhs.value.records, lhs.key) < (score(rhs.value), rhs.value.records, rhs.key)
              }),
              days.values.contains(where: { score($0) < score(best.value) })
        else { return nil }
        return (best.key, best.value)
    }

    /// 计入“最常听”的一次播放：没被跳过、对应到资料库第 `index` 首。
    private struct Play {
        var index: Int
        var completed: Bool
    }

    /// 计入“最常听”的次数。
    private struct PlayCount {
        var plays = 0
        var completed = 0

        mutating func add(_ play: Play) {
            plays += 1
            if play.completed { completed += 1 }
        }
    }

    private struct SceneStats {
        var days: Set<Int> = []
        var listens = 0
        /// 资料库下标 → 次数。
        var tally: [Int: PlayCount] = [:]

        mutating func add(day: Int, play: Play?) {
            days.insert(day)
            listens += 1
            if let play { tally[play.index, default: PlayCount()].add(play) }
        }
    }

    private struct DayStats {
        /// 当天任一条记录的时间（只用来取当天 0 点）。
        var anyTime: Date
        /// 当天记录到的最高温度带。
        var warmest: TemperatureBand
        /// 当天记录到的最低温度带。
        var coldest: TemperatureBand
        /// 当天的记录条数（全部记录）。
        var records = 0
        /// 资料库下标 → 次数。
        var tally: [Int: PlayCount] = [:]

        init(anyTime: Date, band: TemperatureBand) {
            self.anyTime = anyTime
            warmest = band
            coldest = band
        }

        mutating func add(band: TemperatureBand, play: Play?) {
            records += 1
            if WeatherRecap.warmth(band) > WeatherRecap.warmth(warmest) { warmest = band }
            if WeatherRecap.warmth(band) < WeatherRecap.warmth(coldest) { coldest = band }
            if let play { tally[play.index, default: PlayCount()].add(play) }
        }
    }

    /// 选“最常听”：次数多的在前，并列按播完次数多的，再按名字键、资料库下标（全序，与记录顺序无关）。
    private struct Ranking {
        let library: [RuleTrack]
        /// 计入过的资料库下标 → 歌名键、艺人键。
        let keys: [Int: (title: String, artist: String)]

        init(library: [RuleTrack], indices: [Int]) {
            var keys: [Int: (title: String, artist: String)] = [:]
            for index in indices where keys[index] == nil {
                let track = library[index]
                keys[index] = (PreferenceProfile.nameKey(track.title), PreferenceProfile.nameKey(track.artistName))
            }
            self.library = library
            self.keys = keys
        }

        func topTrack(_ tally: [Int: PlayCount]) -> WeatherRecapTrack? {
            func rank(_ index: Int, _ count: PlayCount) -> (Int, Int, String, String, Int) {
                (-count.plays, -count.completed, keys[index]?.title ?? "", keys[index]?.artist ?? "", index)
            }
            guard let best = tally.min(by: { rank($0.key, $0.value) < rank($1.key, $1.value) }) else { return nil }
            let track = library[best.key]
            return WeatherRecapTrack(
                ref: track.ref, title: track.title, artistName: track.artistName, playCount: best.value.plays
            )
        }

        func topArtist(_ tally: [Int: PlayCount]) -> WeatherRecapArtist? {
            var artists: [String: (count: PlayCount, firstIndex: Int)] = [:]
            for (index, count) in tally {
                guard let key = keys[index]?.artist, !key.isEmpty else { continue }
                var entry = artists[key] ?? (count: PlayCount(), firstIndex: index)
                entry.count.plays += count.plays
                entry.count.completed += count.completed
                entry.firstIndex = min(entry.firstIndex, index)
                artists[key] = entry
            }
            guard let best = artists.min(by: { lhs, rhs in
                (-lhs.value.count.plays, -lhs.value.count.completed, lhs.key)
                    < (-rhs.value.count.plays, -rhs.value.count.completed, rhs.key)
            }) else { return nil }
            return WeatherRecapArtist(name: library[best.value.firstIndex].artistName, playCount: best.value.count.plays)
        }
    }
}
