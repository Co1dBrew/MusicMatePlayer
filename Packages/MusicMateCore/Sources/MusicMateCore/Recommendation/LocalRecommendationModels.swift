import Foundation

// MARK: - 来源与类型

/// 推荐卡片的来源（PRD FR-REC-02）：官方推荐与本地规则推荐分开标注，两者不得混淆。
public enum RecommendationSource: String, Sendable, Hashable, Codable, CaseIterable {
    /// Apple Music 官方推荐（MusicKit 返回的结果）。
    case appleMusic
    /// 本 App 在端上按本地规则计算的推荐（``LocalRecommender``）。
    case localRules

    /// 卡片上的来源标注。
    public var label: String {
        switch self {
        case .appleMusic: "来自 Apple Music 推荐"
        case .localRules: "根据本地规则"
        }
    }
}

/// 本地推荐卡片的类型。每类最多一张，类型即卡片标识（天气情境按情境区分，每个情境最多一张）。
/// 卡片在 ``LocalRecommendationResult/cards`` 中的顺序见 ``LocalRecommender``。
///
/// 字符串形式（``rawValue``，也是编码格式）：前四类与加入天气情境之前相同（如 `recentArtist`），
/// 天气情境为 `weatherScene.<情境>`（如 `weatherScene.rainy`）。
public enum LocalRecommendationKind: Sendable, Hashable, Codable, RawRepresentable {
    /// 最近常听的艺人：统计窗口内播放次数（不含跳过）最多的资料库艺人，推荐其在资料库里的歌。
    case recentArtist
    /// 收藏但最近没播放：资料库播放次数已知且达到门槛、上次播放时间已知且早于窗口，
    /// 且本 App 收听日志在窗口内也没有这首歌的记录。字段未知的不纳入，单独计数。
    case dormantFavorites
    /// 听歌完成率较高的流派：按收听记录算各流派完成率（播完次数 / 收听次数），取前几名流派的资料库歌曲。
    case highCompletionGenres
    /// 探索：资料库里有、但收听日志里很少出现的艺人，加入资料库较新的优先。
    case exploration
    /// 天气情境（PRD FR-WX-11，如“雨天常听”）：这个情境下的收听记录不少于
    /// ``LocalRecommendationConfig/weatherSceneMinimumPlays`` 条时，推荐这个情境下完成率较高的歌，
    /// 不足时用这个情境下完成率较高的艺人的资料库歌补足。最多 ``LocalRecommendationConfig/weatherSceneMaxCards`` 张。
    case weatherScene(WeatherScene)

    /// 按规则逐类判断的四类（不含天气情境），也是它们在结果里的先后顺序。
    public static let ruleKinds: [LocalRecommendationKind] = [
        .recentArtist, .dormantFavorites, .highCompletionGenres, .exploration,
    ]

    private static let weatherScenePrefix = "weatherScene."

    public var rawValue: String {
        switch self {
        case .recentArtist: "recentArtist"
        case .dormantFavorites: "dormantFavorites"
        case .highCompletionGenres: "highCompletionGenres"
        case .exploration: "exploration"
        case let .weatherScene(scene): Self.weatherScenePrefix + scene.rawValue
        }
    }

    public init?(rawValue: String) {
        if let kind = Self.ruleKinds.first(where: { $0.rawValue == rawValue }) {
            self = kind
        } else if rawValue.hasPrefix(Self.weatherScenePrefix),
                  let scene = WeatherScene(rawValue: String(rawValue.dropFirst(Self.weatherScenePrefix.count))) {
            self = .weatherScene(scene)
        } else {
            return nil
        }
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        guard let kind = Self(rawValue: raw) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "未知的本地推荐类型：\(raw)")
        }
        self = kind
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

// MARK: - 参数

/// ``LocalRecommender`` 的参数。默认值即产品默认；界面通常只需按设置填 ``isListeningLogEnabled``。
///
/// 时间窗口 N 天指 `now − N×86400 秒 ≤ startAt ≤ now`（含边界）；
/// "超过 N 天没播放"指上次播放时间 `< now − N×86400 秒`（恰好 N 天前不算），与智能规则一致。
public struct LocalRecommendationConfig: Sendable, Hashable {
    /// 收听日志是否开启（调用方按设置传入）。关闭时不生成任何本地推荐，也不使用传入的记录。
    public var isListeningLogEnabled = true
    /// 生成本地推荐所需的最少收听记录条数（不含晚于 `now` 的记录）。小于 1 时按 1 处理：日志为空时一律不生成。
    public var minimumEventCount = 20
    /// 每张卡片最多几首歌（小于 1 时按 1 处理）。
    public var maxTracksPerCard = 20

    /// 「最近常听的艺人」统计窗口（天）。
    public var recentArtistWindowDays = 30
    /// 「最近常听的艺人」窗口内至少播放几次（不含跳过）才成卡。
    public var recentArtistMinimumPlays = 3

    /// 「收藏但最近 N 天没播放」的 N。
    public var dormantDays = 90
    /// 「收藏」的门槛：资料库播放次数（须已知）至少几次。
    public var dormantMinimumPlayCount = 5

    /// 「完成率较高的流派」统计窗口（天）。
    public var genreWindowDays = 90
    /// 流派在窗口内至少有几次收听才参与排名。
    public var genreMinimumSessions = 5
    /// 流派完成率（0...1）至少多少才算"较高"。
    public var genreMinimumCompletionRate = 0.5
    /// 取完成率前几名的流派。
    public var genreTopCount = 2
    /// 不参与流派统计的泛化流派名（忽略大小写与全半角），如几乎每首歌都带的 "Music"。
    public var ignoredGenreNames: Set<String> = ["Music", "音乐"]

    /// 「探索」：艺人的资料库歌曲在整份收听日志里的记录条数不超过此值，即算"很少听"。
    public var explorationMaximumEvents = 2
    /// 「探索」卡片里每位艺人最多几首，避免一位艺人占满整张卡片。
    public var explorationMaxTracksPerArtist = 3

    /// 「天气情境」卡片（如“雨天常听”）：这个情境下至少有几条收听记录（带这个情境的记录，含跳过、
    /// 对应不到资料库的）才成卡；小于 1 时按 1 处理。统计整份日志（不晚于 `now`），不设时间窗。
    public var weatherSceneMinimumPlays = 10
    /// 「天气情境」：歌、艺人在这个情境下的完成率（播完次数 / 收听次数，0...1）至少多少才算"较高"。
    public var weatherSceneMinimumCompletionRate = 0.5
    /// 「天气情境」卡片最多几张（小于 0 时按 0 处理，即不出天气情境卡片）。
    public var weatherSceneMaxCards = 2

    public init() {}
}

// MARK: - 卡片

/// 一张本地推荐卡片。
public struct LocalRecommendationCard: Sendable, Hashable, Identifiable {
    /// 卡片标题，如"最近常听的艺人：某某"。
    public var title: String
    /// 推荐原因（中文，写明依据的数字），界面应完整展示。
    public var reason: String
    /// 推荐的曲目（资料库曲目的引用，已排好序），最多 ``LocalRecommendationConfig/maxTracksPerCard`` 首。
    public var tracks: [TrackRef]
    /// 统计数据，供界面进一步解释。
    public var stats: LocalRecommendationStats

    public init(title: String, reason: String, tracks: [TrackRef], stats: LocalRecommendationStats) {
        self.title = title
        self.reason = reason
        self.tracks = tracks
        self.stats = stats
    }

    /// 卡片类型（由统计数据决定）。
    public var kind: LocalRecommendationKind { stats.kind }
    /// 每类最多一张卡片，类型即标识。
    public var id: LocalRecommendationKind { kind }
    /// 固定为 ``RecommendationSource/localRules``（"根据本地规则"）。
    public var source: RecommendationSource { .localRules }
}

/// 卡片的统计数据，供界面进一步解释推荐依据。
public enum LocalRecommendationStats: Sendable, Hashable {
    case recentArtist(RecentArtist)
    case dormantFavorites(DormantFavorites)
    case highCompletionGenres(GenreCompletion)
    case exploration(Exploration)
    case weatherScene(SceneHabit)

    /// 对应的卡片类型。
    public var kind: LocalRecommendationKind {
        switch self {
        case .recentArtist: .recentArtist
        case .dormantFavorites: .dormantFavorites
        case .highCompletionGenres: .highCompletionGenres
        case .exploration: .exploration
        case let .weatherScene(value): .weatherScene(value.scene)
        }
    }

    /// 「天气情境」（如“雨天常听”）的依据。
    public struct SceneHabit: Sendable, Hashable {
        /// 情境。
        public var scene: WeatherScene
        /// 这个情境下的收听记录条数（不晚于 `now`，含跳过、对应不到资料库的），即理由里的“听过 N 次”。
        public var playCount: Int
        /// 其中播完的条数。
        public var completedCount: Int
        /// 这个情境下完成率达到门槛的资料库歌曲数（卡片最多展示上限首）。
        public var trackCount: Int
        /// 这个情境下完成率达到门槛的艺人数；歌曲不足上限时用他们的其他资料库歌补足。
        public var artistCount: Int

        public init(scene: WeatherScene, playCount: Int, completedCount: Int, trackCount: Int, artistCount: Int) {
            self.scene = scene
            self.playCount = playCount
            self.completedCount = completedCount
            self.trackCount = trackCount
            self.artistCount = artistCount
        }

        /// 播完的比例（0...1）；没有记录时为 0。
        public var completionRate: Double {
            playCount > 0 ? Double(completedCount) / Double(playCount) : 0
        }
    }

    /// 「最近常听的艺人」的依据。
    public struct RecentArtist: Sendable, Hashable {
        /// 艺人名（资料库里的写法）。
        public var artistName: String
        /// 统计窗口（天）。
        public var windowDays: Int
        /// 窗口内的播放次数：对应到该艺人资料库歌曲、且不是跳过的收听记录条数。
        public var playCount: Int
        /// 窗口内播放过的不同歌曲数。
        public var distinctTrackCount: Int
        /// 该艺人在资料库里的歌曲总数（卡片最多展示上限首）。
        public var libraryTrackCount: Int

        public init(artistName: String, windowDays: Int, playCount: Int, distinctTrackCount: Int, libraryTrackCount: Int) {
            self.artistName = artistName
            self.windowDays = windowDays
            self.playCount = playCount
            self.distinctTrackCount = distinctTrackCount
            self.libraryTrackCount = libraryTrackCount
        }
    }

    /// 「收藏但最近没播放」的依据。
    public struct DormantFavorites: Sendable, Hashable {
        /// 多少天没播放。
        public var days: Int
        /// 资料库播放次数门槛。
        public var minimumPlayCount: Int
        /// 满足条件的歌曲总数（卡片最多展示上限首）。
        public var matchedCount: Int
        /// 因播放次数或上次播放时间未知而无法判断、未纳入的歌曲数（每首只计一次）。
        public var unknownCount: Int
        /// 其中缺少上次播放时间的歌曲数。
        public var missingLastPlayedCount: Int
        /// 其中缺少播放次数的歌曲数。
        public var missingPlayCountCount: Int

        public init(
            days: Int, minimumPlayCount: Int, matchedCount: Int,
            unknownCount: Int, missingLastPlayedCount: Int, missingPlayCountCount: Int
        ) {
            self.days = days
            self.minimumPlayCount = minimumPlayCount
            self.matchedCount = matchedCount
            self.unknownCount = unknownCount
            self.missingLastPlayedCount = missingLastPlayedCount
            self.missingPlayCountCount = missingPlayCountCount
        }
    }

    /// 「完成率较高的流派」的依据。
    public struct GenreCompletion: Sendable, Hashable {
        /// 一个入选流派的统计。
        public struct Genre: Sendable, Hashable {
            /// 流派名（资料库里的写法）。
            public var name: String
            /// 窗口内收听次数（对应到带该流派的资料库歌曲的记录条数）。
            public var sessionCount: Int
            /// 其中播完（`completed`）的次数。
            public var completedCount: Int
            /// 完成率 = 播完次数 / 收听次数。
            public var completionRate: Double {
                sessionCount > 0 ? Double(completedCount) / Double(sessionCount) : 0
            }

            public init(name: String, sessionCount: Int, completedCount: Int) {
                self.name = name
                self.sessionCount = sessionCount
                self.completedCount = completedCount
            }
        }

        /// 统计窗口（天）。
        public var windowDays: Int
        /// 参与排名的最少收听次数。
        public var minimumSessions: Int
        /// 入选的流派，按完成率从高到低。
        public var genres: [Genre]

        public init(windowDays: Int, minimumSessions: Int, genres: [Genre]) {
            self.windowDays = windowDays
            self.minimumSessions = minimumSessions
            self.genres = genres
        }
    }

    /// 「探索」的依据。
    public struct Exploration: Sendable, Hashable {
        /// 一位入选艺人的统计。
        public struct Artist: Sendable, Hashable {
            /// 艺人名（资料库里的写法）。
            public var name: String
            /// 其资料库歌曲在收听日志里的记录条数（含跳过）。
            public var eventCount: Int
            /// 其在资料库里的歌曲数。
            public var libraryTrackCount: Int

            public init(name: String, eventCount: Int, libraryTrackCount: Int) {
                self.name = name
                self.eventCount = eventCount
                self.libraryTrackCount = libraryTrackCount
            }
        }

        /// "很少听"的门槛：记录条数不超过此值。
        public var maximumEvents: Int
        /// 符合条件的艺人总数。
        public var artistCount: Int
        /// 这些艺人在资料库里的歌曲总数。
        public var candidateTrackCount: Int
        /// 卡片里出现的艺人，按卡片中首次出现的顺序。
        public var artists: [Artist]

        public init(maximumEvents: Int, artistCount: Int, candidateTrackCount: Int, artists: [Artist]) {
            self.maximumEvents = maximumEvents
            self.artistCount = artistCount
            self.candidateTrackCount = candidateTrackCount
            self.artists = artists
        }
    }
}

// MARK: - 结果

/// 不生成任何卡片时的原因。界面据此显示空态，只展示官方推荐。
public enum LocalRecommendationUnavailableReason: Sendable, Hashable {
    /// 收听日志未开启（调用方经 ``LocalRecommendationConfig/isListeningLogEnabled`` 传入）。
    case listeningLogDisabled
    /// 资料库为空。
    case emptyLibrary
    /// 收听记录不足：`count` 为参与计算的条数，`required` 为门槛。
    case insufficientEvents(count: Int, required: Int)
    /// 数据够，但没有任何一类卡片满足条件；各类原因见 ``LocalRecommendationResult/skipped``。
    case noQualifiedCard

    /// 中文说明。
    public var message: String {
        switch self {
        case .listeningLogDisabled:
            "收听日志未开启，不生成本地推荐。"
        case .emptyLibrary:
            "资料库里还没有歌曲，不生成本地推荐。"
        case let .insufficientEvents(count, required):
            "收听日志不足 \(required) 条（目前 \(count) 条），暂不生成本地推荐。"
        case .noQualifiedCard:
            "现有的收听日志和资料库数据还不满足任何一类本地推荐的条件。"
        }
    }
}

/// 某类卡片没有生成及其原因（中文，含依据的数字）。
public struct LocalRecommendationSkip: Sendable, Hashable {
    public var kind: LocalRecommendationKind
    public var reason: String

    public init(kind: LocalRecommendationKind, reason: String) {
        self.kind = kind
        self.reason = reason
    }
}

/// 输入数据概况。
public struct LocalRecommendationSummary: Sendable, Hashable {
    /// 参与计算的收听记录条数（不含晚于 `now` 的；日志关闭时为 0）。
    public var eventCount: Int
    /// 其中能对应到资料库曲目的条数。
    public var matchedEventCount: Int
    /// 资料库曲目数。
    public var libraryTrackCount: Int
    /// 对应不到资料库曲目的条数（这些记录不计入按艺人、流派的统计）。
    public var unmatchedEventCount: Int { eventCount - matchedEventCount }

    public init(eventCount: Int, matchedEventCount: Int, libraryTrackCount: Int) {
        self.eventCount = eventCount
        self.matchedEventCount = matchedEventCount
        self.libraryTrackCount = libraryTrackCount
    }
}

/// ``LocalRecommender/recommend(events:library:now:config:)`` 的结果。
public struct LocalRecommendationResult: Sendable, Hashable {
    /// 生成的卡片，按 ``LocalRecommendationKind`` 声明顺序；可能为空。
    public var cards: [LocalRecommendationCard]
    /// `cards` 为空时的原因；有卡片时为 `nil`。
    public var unavailableReason: LocalRecommendationUnavailableReason?
    /// 没有生成的卡片类型及原因（日志关闭、资料库为空、日志不足时为空数组，原因见 `unavailableReason`）。
    public var skipped: [LocalRecommendationSkip]
    /// 输入数据概况。
    public var summary: LocalRecommendationSummary

    public init(
        cards: [LocalRecommendationCard],
        unavailableReason: LocalRecommendationUnavailableReason?,
        skipped: [LocalRecommendationSkip],
        summary: LocalRecommendationSummary
    ) {
        self.cards = cards
        self.unavailableReason = unavailableReason
        self.skipped = skipped
        self.summary = summary
    }
}
