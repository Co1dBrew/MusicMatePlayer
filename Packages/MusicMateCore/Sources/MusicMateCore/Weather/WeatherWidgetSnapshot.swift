import Foundation

/// 小组件共用的天气（FR-WX-13）：App 拿到新天气时用 ``make(from:now:hours:availableArtwork:legalPageURL:)`` 生成，
/// 连同缩小好的插图写进 App Group 容器（布局见“文件”一节）；小组件只读这些，自己不取天气。
///
/// 只放显示要用的值，**不含**坐标、城市名、``WeatherSnapshot/locationKey``。中尺寸显示温度、情境、Apple 天气标识与
/// 法律链接；小尺寸与锁屏放不下法律链接，只显示情境名 / 图标，不显示温度等数值（PRD 风险 R14）。
///
/// 解码容错（``init(from:)``）：
/// - 单条 ``Entry`` 解不开（如以后的新情境、新天气类别）只丢这一条；
/// - ``version`` 不在 `1...currentVersion`（更新版本的 App 写的）时整份当作 ``Status/unavailable``，其余字段不读；
/// - 不认识的 ``status`` 当作 ``Status/unavailable``，``legalPageURL`` 解不开当作 nil；
/// - 缺 ``version``、或支持的版本缺 ``generatedAt`` 时整份解码失败（小组件按“打开 App 更新天气”显示）。
public struct WeatherWidgetSnapshot: Codable, Sendable, Equatable {
    /// 天气状态。
    public enum Status: String, Codable, Sendable {
        /// 有天气。
        case available
        /// 还没有位置（没选手动位置，也没有定位权限）：小组件提示到 App 里设置。
        case noLocation
        /// 取不到天气，或文件是更新版本的格式：小组件显示通用图（``WeatherArtwork/unavailableImageName``）。
        case unavailable
    }

    /// 时间线上的一条：从 ``date`` 起显示，到下一条为止（最多 ``WeatherWidgetSnapshot/entryValidity``）。
    public struct Entry: Codable, Sendable, Equatable {
        /// 开始显示的时间：第一条是生成时间（当前天气），其余是逐小时预报那一小时的开始。
        public var date: Date
        /// 天气类别。
        public var category: WeatherCategory
        /// 是否白天（WeatherKit 的白天标记）。
        public var isDaylight: Bool
        /// 气温（°C）。只有中尺寸显示（R14）。
        public var temperature: Double
        /// 这一时刻的情境：显示的情境名，也是点按开播的情境（``MusicMateDeepLink/playScene(_:)``）。
        public var scene: WeatherScene
        /// 插图名，已按“夜间缺图用白天版、都没有用通用图”解析好；文件见
        /// ``WeatherWidgetSnapshot/artworkFileURL(named:in:)``。
        public var artworkName: String

        public init(
            date: Date, category: WeatherCategory, isDaylight: Bool, temperature: Double, scene: WeatherScene,
            artworkName: String
        ) {
            self.date = date
            self.category = category
            self.isDaylight = isDaylight
            self.temperature = temperature
            self.scene = scene
            self.artworkName = artworkName
        }
    }

    /// 本版本写的格式版本。改了字段的含义或结构时加一（旧版本读到时当作不可用）。
    public static let currentVersion = 1
    /// 一条最多代表多久（逐小时预报一条管一小时）。最晚的一条开始满这么久，数据算太旧。
    public static let entryValidity: TimeInterval = 60 * 60
    /// 数据太旧或没有天气时，隔多久再重载时间线。App 写入新文件时会主动刷新小组件，这只是兜底。
    public static let retryInterval: TimeInterval = 60 * 60

    /// 格式版本，从 1 开始。
    public var version: Int
    /// 生成时间。
    public var generatedAt: Date
    public var status: Status
    /// 按时间先后：第一条是当前天气，之后是逐小时预报。``status`` 不是 ``Status/available`` 时为空。
    public var entries: [Entry]
    /// Apple 天气的法律说明页（WeatherKit `WeatherAttribution.legalPageURL`），中尺寸的法律链接；没有天气时为 nil。
    public var legalPageURL: URL?

    public init(
        version: Int = WeatherWidgetSnapshot.currentVersion,
        generatedAt: Date,
        status: Status,
        entries: [Entry],
        legalPageURL: URL?
    ) {
        self.version = version
        self.generatedAt = generatedAt
        self.status = status
        self.entries = entries
        self.legalPageURL = legalPageURL
    }

    /// 还没有位置时写的文件。
    public static func noLocation(generatedAt: Date) -> WeatherWidgetSnapshot {
        WeatherWidgetSnapshot(generatedAt: generatedAt, status: .noLocation, entries: [], legalPageURL: nil)
    }

    /// 取不到天气时写的文件。
    public static func unavailable(generatedAt: Date) -> WeatherWidgetSnapshot {
        WeatherWidgetSnapshot(generatedAt: generatedAt, status: .unavailable, entries: [], legalPageURL: nil)
    }

    private enum CodingKeys: String, CodingKey {
        case version, generatedAt, status, entries, legalPageURL
    }
}

// MARK: - 生成

extension WeatherWidgetSnapshot {
    /// 由 App 手上的天气生成：第一条是当前天气（`date` 为 `now`），之后是 `now` 之后开始的逐小时预报，最多 `hours` 条。
    ///
    /// 每条的情境与 App 的当前情境同一种算法：那条的天气（类别、昼夜、体感温度）加包含那一时刻的那天的日出日落，交给
    /// ``WeatherSceneMatcher/primaryScene(for:now:sunrise:sunset:config:)``，所以第一条与 App 首页卡片
    /// （`WeatherStore.scene(at: now)`）一致。“包含”的规则也同 App（`WeatherStore.dailyForecast(containing:in:)`）：
    /// 开始不晚于该时刻、相差不到 24 小时的最后一天——逐日预报从所在地 0 点开始，不按本机时区算，所以不需要 Calendar。
    /// 插图取 ``WeatherArtwork/candidateImageNames(category:isDaylight:)`` 里第一个在 `availableArtwork` 中的，
    /// 都没有时用 ``WeatherArtwork/unavailableImageName``。
    ///
    /// - Parameters:
    ///   - snapshot: App 缓存的天气。坐标、城市名、``WeatherSnapshot/locationKey`` 都不会带进结果。
    ///   - now: 生成时间，即第一条的时间。
    ///   - hours: 最多取几条逐小时预报；负数当 0。
    ///   - availableArtwork: App 已写进插图目录的插图名（不带扩展名）。
    ///   - legalPageURL: WeatherKit 的法律说明页；取不到时 nil。
    public static func make(
        from snapshot: WeatherSnapshot,
        now: Date,
        hours: Int = 12,
        availableArtwork: Set<String>,
        legalPageURL: URL?
    ) -> WeatherWidgetSnapshot {
        var entries = [
            entry(for: snapshot.current, at: now, daily: snapshot.daily, availableArtwork: availableArtwork),
        ]
        let upcoming = snapshot.hourly.filter { $0.date > now }.sorted { $0.date < $1.date }.prefix(max(0, hours))
        for hour in upcoming {
            let weather = WeatherCurrent(
                date: hour.date, condition: hour.condition, category: hour.category, isDaylight: hour.isDaylight,
                temperature: hour.temperature, apparentTemperature: hour.apparentTemperature
            )
            entries.append(entry(for: weather, at: hour.date, daily: snapshot.daily, availableArtwork: availableArtwork))
        }
        return WeatherWidgetSnapshot(generatedAt: now, status: .available, entries: entries, legalPageURL: legalPageURL)
    }

    private static func entry(
        for weather: WeatherCurrent, at date: Date, daily: [WeatherDailyForecast], availableArtwork: Set<String>
    ) -> Entry {
        let day = dailyForecast(containing: date, in: daily)
        let scene = WeatherSceneMatcher.primaryScene(for: weather, now: date, sunrise: day?.sunrise, sunset: day?.sunset)
        let candidates = WeatherArtwork.candidateImageNames(category: weather.category, isDaylight: weather.isDaylight)
        let artworkName = candidates.first(where: { availableArtwork.contains($0) }) ?? WeatherArtwork.unavailableImageName
        return Entry(
            date: date, category: weather.category, isDaylight: weather.isDaylight, temperature: weather.temperature,
            scene: scene, artworkName: artworkName
        )
    }

    /// `daily` 里包含 `date` 的那天，规则同 App 的 `WeatherStore.dailyForecast(containing:in:)`。
    static func dailyForecast(containing date: Date, in daily: [WeatherDailyForecast]) -> WeatherDailyForecast? {
        daily.last { $0.date <= date && date.timeIntervalSince($0.date) < 24 * 60 * 60 }
    }
}

// MARK: - 时间线

extension WeatherWidgetSnapshot {
    /// 小组件时间线要排的条目，按时间先后：丢掉已过去的条目，但保留开始时间不晚于 `now` 的最后一条作为当前条目。
    ///
    /// 为空（小组件显示“打开 App 更新天气”，或按 ``status`` 提示）的情况：``status`` 不是 ``Status/available``；
    /// 或数据太旧——最晚的一条也已开始满 ``entryValidity``，没有哪条还能代表 `now`。
    /// 全部条目都在 `now` 之后（时钟被调回）时原样返回。
    public func timelineEntries(now: Date) -> [Entry] {
        guard status == .available else { return [] }
        let sorted = entries.sorted { $0.date < $1.date }
        guard let latest = sorted.last, now < latest.date.addingTimeInterval(Self.entryValidity) else { return [] }
        guard let current = sorted.lastIndex(where: { $0.date <= now }) else { return sorted }
        return Array(sorted[current...])
    }

    /// 时间线的下次重载时间（WidgetKit `TimelineReloadPolicy.after(_:)`），总晚于 `now`：最晚一条过期
    /// （开始后 ``entryValidity``）的时刻——那时 ``timelineEntries(now:)`` 为空，小组件换成“打开 App 更新天气”；
    /// 已经过期、或没有天气时为 `now` 之后 ``retryInterval``。
    public func nextRefreshDate(now: Date) -> Date {
        if status == .available, let latest = entries.map(\.date).max() {
            let expiry = latest.addingTimeInterval(Self.entryValidity)
            if expiry > now { return expiry }
        }
        return now.addingTimeInterval(Self.retryInterval)
    }
}

// MARK: - 文件

// App Group 容器（`FileManager.containerURL(forSecurityApplicationGroupIdentifier:)`）里的布局：
//   weather-widget.json                                本类型的 JSON（jsonData()）
//   widget-artwork/<插图名>.png                         App 缩小好的插图；至少要有 weather-unavailable
//   widget-artwork/apple-weather-mark-{light,dark}.png  Apple 天气标识（浅色 / 深色外观用）
extension WeatherWidgetSnapshot {
    /// JSON 文件名，放在容器根目录。
    public static let fileName = "weather-widget.json"
    /// 插图与 Apple 天气标识图所在的子目录。
    public static let artworkDirectoryName = "widget-artwork"
    /// 插图文件扩展名：App 把插图缩小后存成 PNG。
    public static let artworkFileExtension = "png"
    /// Apple 天气标识，浅色外观用（WeatherKit `WeatherAttribution.combinedMarkLightURL` 的图），放在插图目录里。
    public static let attributionMarkLightFileName = "apple-weather-mark-light.png"
    /// Apple 天气标识，深色外观用（WeatherKit `WeatherAttribution.combinedMarkDarkURL` 的图），放在插图目录里。
    public static let attributionMarkDarkFileName = "apple-weather-mark-dark.png"

    /// 插图文件名：`<artworkName>.png`。
    public static func artworkFileName(for artworkName: String) -> String {
        "\(artworkName).\(artworkFileExtension)"
    }

    /// JSON 文件的位置。
    public static func fileURL(in containerURL: URL) -> URL {
        containerURL.appending(path: fileName, directoryHint: .notDirectory)
    }

    /// 插图目录的位置。
    public static func artworkDirectoryURL(in containerURL: URL) -> URL {
        containerURL.appending(path: artworkDirectoryName, directoryHint: .isDirectory)
    }

    /// 某张插图（``Entry/artworkName``）的位置。
    public static func artworkFileURL(named artworkName: String, in containerURL: URL) -> URL {
        artworkDirectoryURL(in: containerURL).appending(path: artworkFileName(for: artworkName), directoryHint: .notDirectory)
    }

    /// Apple 天气标识图的位置。
    public static func attributionMarkFileURL(darkAppearance: Bool, in containerURL: URL) -> URL {
        let name = darkAppearance ? attributionMarkDarkFileName : attributionMarkLightFileName
        return artworkDirectoryURL(in: containerURL).appending(path: name, directoryHint: .notDirectory)
    }
}

// MARK: - JSON

extension WeatherWidgetSnapshot {
    /// 写文件用的 JSON：键排序；日期用 `Date` 的默认编码（参考时间以来的秒数，往返无损）。
    /// 数值必须是有限数（JSON 不能表示 NaN、无穷），否则抛错。
    public func jsonData() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .deferredToDate
        return try encoder.encode(self)
    }

    /// 读 ``jsonData()`` 写的文件。整份解不开时抛错；坏条目、更新版本的处理见类型说明。
    public init(jsonData: Data) throws {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .deferredToDate
        self = try decoder.decode(WeatherWidgetSnapshot.self, from: jsonData)
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decode(Int.self, forKey: .version)
        guard (1...Self.currentVersion).contains(version) else {
            // 更新版本的格式：其余字段的含义可能变了，一概不读。
            generatedAt = (try? container.decode(Date.self, forKey: .generatedAt)) ?? .distantPast
            status = .unavailable
            entries = []
            legalPageURL = nil
            return
        }
        generatedAt = try container.decode(Date.self, forKey: .generatedAt)
        status = (try? container.decode(Status.self, forKey: .status)) ?? .unavailable
        entries = try container.decodeIfPresent([LossyEntry].self, forKey: .entries)?.compactMap(\.entry) ?? []
        legalPageURL = try? container.decodeIfPresent(URL.self, forKey: .legalPageURL)
    }

    /// 解不开时为 nil 的一条，只丢这一条。
    private struct LossyEntry: Decodable {
        let entry: Entry?

        init(from decoder: any Decoder) throws {
            entry = try? Entry(from: decoder)
        }
    }
}
