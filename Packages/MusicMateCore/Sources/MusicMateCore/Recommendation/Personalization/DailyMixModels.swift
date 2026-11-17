import Foundation

// MARK: - 日键

/// 每日推荐的"日键"：本地日历的 `yyyy-MM-dd`。用来判断推荐是不是当天生成的，也是当天打散顺序的种子。
public enum DailyMixDay {
    /// `date` 在 `calendar`（含其时区）里的年、月、日，格式 `yyyy-MM-dd`（年补足 4 位，月、日补足 2 位）。
    ///
    /// 直接取日历的年月日组件拼接，不经 `DateFormatter`，不受系统的语言、地区与 12/24 小时制设置影响。
    /// 年份由日历的种类决定（佛历、和历的年份不同），App 应传公历并把时区设为当前时区。
    public static func key(for date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return padded(parts.year ?? 0, width: 4) + "-" + padded(parts.month ?? 0, width: 2) + "-"
            + padded(parts.day ?? 0, width: 2)
    }

    /// 日键的稳定种子：UTF-8 字节的 64 位 FNV-1a。
    ///
    /// 不用 `hashValue` / `Hasher`：它们的种子每次进程启动都不同，同一天重开 App 顺序就变了。
    static func seed(forKey key: String) -> UInt64 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in key.utf8 {
            hash ^= UInt64(byte)
            hash &*= 0x0000_0100_0000_01b3
        }
        return hash
    }

    private static func padded(_ value: Int, width: Int) -> String {
        let digits = String(value)
        return digits.count >= width ? digits : String(repeating: "0", count: width - digits.count) + digits
    }
}

/// SplitMix64 伪随机数：同一种子总是得到同一序列（跨进程、跨设备一致）。
///
/// 每日推荐用日键算出的种子打散顺序；``PersonalStreamSession`` 的测试用它注入固定种子（App 正常用系统随机数）。
public struct SeededRandomNumberGenerator: RandomNumberGenerator, Sendable {
    private var state: UInt64

    public init(seed: UInt64) {
        state = seed
    }

    public mutating func next() -> UInt64 {
        state &+= 0x9e37_79b9_7f4a_7c15
        var z = state
        z = (z ^ (z >> 30)) &* 0xbf58_476d_1ce4_e5b9
        z = (z ^ (z >> 27)) &* 0x94d0_49bb_1331_11eb
        return z ^ (z >> 31)
    }
}

extension RandomNumberGenerator {
    /// [0, 1) 上的均匀分布（53 位精度）。只用 ``next()`` 的输出，同一生成器状态总是得到同一个数。
    mutating func nextUnit() -> Double {
        Double(next() >> 11) * 0x1p-53
    }
}

// MARK: - 查询

/// 每日推荐的一条曲库查询：``DailyMixPlanner`` 生成，App 去曲库执行，把结果作为 ``DailyMixCandidate`` 交给
/// ``DailyMixComposer``。
public struct DailyMixQuery: Sendable, Hashable {
    /// 查询种类。每种注明 App 给结果标的来源。
    public enum Kind: Sendable, Hashable {
        /// 这位偏好艺人在曲库里的热门歌。来源 ``DailyMixSource/artistTopSongs(artistName:)``。
        case artistTopSongs(artistName: String)
        /// 与这位艺人相似的艺人（最多 `artistCount` 位），再取每位的热门歌。
        /// 来源 ``DailyMixSource/similarArtist(artistName:seedArtistName:)``。
        case similarArtists(seedArtistName: String, artistCount: Int)
        /// 用搜索词搜曲库歌曲。来源 ``DailyMixSource/searchTerm(term:)``。
        case searchTerm(term: String)
        /// 识曲识别到的艺人的热门歌。来源 ``DailyMixSource/recognizedArtist(artistName:)``。
        case recognizedArtist(artistName: String)
        /// 展开 Apple Music 个性化推荐里的专辑 / 歌单。来源 ``DailyMixSource/appleMusicRecommendation``。
        case appleMusicRecommendations
        /// Apple Music 热门榜单。来源 ``DailyMixSource/chart``。
        case charts
    }

    public var kind: Kind
    /// 最多取几首；``Kind/similarArtists(seedArtistName:artistCount:)`` 为每位相似艺人各取几首。
    public var limit: Int

    public init(kind: Kind, limit: Int) {
        self.kind = kind
        self.limit = limit
    }
}

// MARK: - 来源与候选

/// 每日推荐里一首歌的来源，附中文说明 ``message``。
public enum DailyMixSource: Sendable, Hashable, Codable {
    /// 资料库歌曲（来自"猜你喜欢"）；`reasonMessage` 是它的推荐理由原文（``RecommendationReason/message``）。
    case library(reasonMessage: String)
    /// 偏好艺人的热门歌。
    case artistTopSongs(artistName: String)
    /// 与偏好艺人 `seedArtistName` 风格相近的艺人 `artistName` 的热门歌。
    case similarArtist(artistName: String, seedArtistName: String)
    /// 用最近的搜索词搜到的曲库歌曲。
    case searchTerm(term: String)
    /// 识曲识别到的艺人的热门歌。
    case recognizedArtist(artistName: String)
    /// Apple Music 个性化推荐里的专辑 / 歌单。
    case appleMusicRecommendation
    /// Apple Music 热门榜单。
    case chart

    /// 中文说明；名字与中文之间的空格见 ``ReasonText``。
    public var message: String {
        switch self {
        case let .library(reasonMessage): reasonMessage
        case let .artistTopSongs(name): ReasonText.join(name, "的热门歌")
        case let .similarArtist(name, seed): ReasonText.join("和", seed, "风格相近：\(name)")
        case let .searchTerm(term): "你搜索过「\(term)」"
        case let .recognizedArtist(name): ReasonText.join("你识别过", name)
        case .appleMusicRecommendation: "来自 Apple Music 为你推荐"
        case .chart: "Apple Music 热门榜单"
        }
    }

    /// 是否来自曲库（除资料库外都是）。
    public var isCatalog: Bool {
        if case .library = self { return false }
        return true
    }
}

/// 曲库查询取到的一首歌。
public struct DailyMixCandidate: Sendable, Hashable {
    /// 曲库曲目（`libraryId` 通常为 `nil`，带 catalogId / ISRC）。
    public var track: RuleTrack
    /// 来源；不应为 ``DailyMixSource/library(reasonMessage:)``（资料库歌曲走"猜你喜欢"的结果，这里按优先级 0 打分）。
    public var source: DailyMixSource
    /// 在该查询结果里的位置，从 0 起。
    public var rank: Int

    public init(track: RuleTrack, source: DailyMixSource, rank: Int) {
        self.track = track
        self.source = source
        self.rank = rank
    }
}

// MARK: - 结果

/// 每日推荐附带的提示（App 按订阅、网络与画像状态决定，``DailyMixComposer`` 原样写入结果）。
public enum DailyMixNote: String, Sendable, Hashable, Codable, CaseIterable {
    /// 没有订阅 Apple Music：只推荐资料库。
    case libraryOnlyNotSubscribed
    /// 连不上 Apple Music：只推荐资料库。
    case libraryOnlyOffline
    /// 信号太少（冷启动）。
    case coldStart

    /// 中文说明。
    public var message: String {
        switch self {
        case .libraryOnlyNotSubscribed: "订阅 Apple Music 后，每日推荐会加入曲库里的新歌"
        case .libraryOnlyOffline: "暂时连不上 Apple Music，今天先从你的资料库推荐"
        case .coldStart: "多听、收藏或搜索一些歌后，每日推荐会更懂你"
        }
    }
}

/// 每日推荐里的一首歌。
public struct DailyMixItem: Sendable, Hashable, Codable, Identifiable {
    public var track: TrackRef
    public var title: String
    public var artistName: String
    /// 专辑名；`nil` 表示未知。
    public var albumTitle: String?
    /// 时长（秒）；`nil` 表示未知。
    public var duration: TimeInterval?
    /// 是否资料库歌曲（引用带 `libraryId`）。
    public var isInLibrary: Bool
    public var source: DailyMixSource
    /// 推荐参考天气（FR-WX-02，``RecommendationWeather/reason(for:source:baseReason:)``）：受天气影响较大时的推荐理由，
    /// 如“适合雨天 · 周杰伦的热门歌”，显示时代替来源的理由；没有参考天气或影响不大时为 nil（不写进缓存，旧缓存读出为 nil）。
    public var weatherReason: String?

    public init(
        track: TrackRef, title: String, artistName: String, albumTitle: String? = nil,
        duration: TimeInterval? = nil, isInLibrary: Bool, source: DailyMixSource, weatherReason: String? = nil
    ) {
        self.track = track
        self.title = title
        self.artistName = artistName
        self.albumTitle = albumTitle
        self.duration = duration
        self.isInLibrary = isInLibrary
        self.source = source
        self.weatherReason = weatherReason
    }

    /// 结果内唯一（已按 ``TrackRef/match(_:)`` 去重）。
    public var id: String { track.preferredKey }

    /// 显示用的推荐理由：``weatherReason``，没有时为来源的理由（``DailyMixSource/message``）。
    public var reasonMessage: String { weatherReason ?? source.message }
}

/// 每日推荐的当天天气（FR-WX-05，来自 ``DailyWeatherOutlook``），页顶说明 ``DailyMix/weatherHeadline`` 用。
public struct DailyMixWeather: Sendable, Hashable, Codable {
    /// 当天情境，也是这天推荐参考的情境（与条目的“适合雨天”一致）。
    public var scene: WeatherScene
    /// 当天天气的说明，如“今天小雨转阴”（``DailyWeatherOutlook/summary``）。
    public var summary: String

    public init(scene: WeatherScene, summary: String) {
        self.scene = scene
        self.summary = summary
    }
}

/// 一天的每日推荐（可持久化；App 用 ``isCurrent(day:)`` 判断要不要重新生成）。
public struct DailyMix: Sendable, Hashable, Codable {
    /// 日键（``DailyMixDay/key(for:calendar:)``）。
    public var day: String
    public var generatedAt: Date
    public var items: [DailyMixItem]
    public var note: DailyMixNote?
    /// 当天天气（FR-WX-05，``DailyMixComposer`` 写入）；没有参考天气时为 nil（不写进缓存，旧缓存读出为 nil，格式与 1.3 相同）。
    /// 生成后不随天气变化而更新（仍是“每天一次”）。
    public var weather: DailyMixWeather?

    public init(
        day: String, generatedAt: Date, items: [DailyMixItem], note: DailyMixNote? = nil, weather: DailyMixWeather? = nil
    ) {
        self.day = day
        self.generatedAt = generatedAt
        self.items = items
        self.note = note
        self.weather = weather
    }

    /// 是否就是 `day` 这天的推荐。
    public func isCurrent(day: String) -> Bool {
        self.day == day
    }

    /// 页顶的天气说明（App 在旁边附 Apple 天气标识）：这天至少有一首带天气理由（``DailyMixItem/weatherReason``）时为
    /// “今天小雨转阴 · 多了些适合雨天的歌”（情境用 ``WeatherScene/phraseName``），否则只有“今天小雨转阴”；
    /// 没有 ``weather`` 时为 nil（不显示这一行）。
    public var weatherHeadline: String? {
        guard let weather else { return nil }
        guard items.contains(where: { $0.weatherReason != nil }) else { return weather.summary }
        return "\(weather.summary) · 多了些适合\(weather.scene.phraseName)的歌"
    }
}

extension DailyMix {
    /// `weather` 解不开（例如以后新版本写的、这一版不认识的情境）时只当没有天气，不让当天的整份缓存失效。
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            day: try container.decode(String.self, forKey: .day),
            generatedAt: try container.decode(Date.self, forKey: .generatedAt),
            items: try container.decode([DailyMixItem].self, forKey: .items),
            note: try container.decodeIfPresent(DailyMixNote.self, forKey: .note),
            weather: (try? container.decodeIfPresent(DailyMixWeather.self, forKey: .weather)) ?? nil
        )
    }
}
