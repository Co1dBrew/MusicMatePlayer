import Foundation

// MARK: - 偏好信号

/// 一条搜索记录（"猜你喜欢"的偏好信号）。只在用户开启 ``AppPreferences/recommendationSignalsEnabled`` 后保存，只存本机。
public struct SearchHistoryEntry: Sendable, Hashable, Codable {
    /// 用户输入的搜索词（原样保存，计算时再规范化）。
    public var query: String
    /// 搜索时间。
    public var date: Date
    /// 从这次搜索结果里打开或播放的条目；没有为 `nil`。
    public var selection: Selection?

    public init(query: String, date: Date, selection: Selection? = nil) {
        self.query = query
        self.date = date
        self.selection = selection
    }

    /// 从搜索结果打开或播放的条目。
    public struct Selection: Sendable, Hashable, Codable {
        /// 条目类型。
        public enum Kind: String, Sendable, Hashable, Codable, CaseIterable {
            case song, album, artist, playlist
        }

        public var kind: Kind
        /// 歌名、专辑名、艺人名或歌单名。
        public var title: String
        /// 艺人名。`artist` 条目为空时取 `title`；`playlist` 条目的这一项（策划者）不当作艺人。
        public var artistName: String?
        /// 歌曲条目的曲目引用（其他类型忽略）。
        public var track: TrackRef?

        public init(kind: Kind, title: String, artistName: String? = nil, track: TrackRef? = nil) {
            self.kind = kind
            self.title = title
            self.artistName = artistName
            self.track = track
        }
    }
}

/// 一条识曲记录（"猜你喜欢"的偏好信号），只存本机。
public struct RecognitionHistoryEntry: Sendable, Hashable, Codable {
    /// 识别到的歌名。
    public var title: String
    /// 识别到的艺人名。
    public var artistName: String
    /// 识别结果带的流派名。
    public var genreNames: [String]
    /// 识别结果的曲目引用（通常只有曲库 ID / ISRC）；没有为 `nil`。
    public var track: TrackRef?
    /// 识别时间。
    public var date: Date

    public init(title: String, artistName: String, genreNames: [String] = [], track: TrackRef? = nil, date: Date) {
        self.title = title
        self.artistName = artistName
        self.genreNames = genreNames
        self.track = track
        self.date = date
    }
}

/// 收藏或本机歌单里的一首歌（"猜你喜欢"的偏好信号）。
public struct SavedTrackSignal: Sendable, Hashable, Codable {
    public var track: TrackRef
    public var title: String
    public var artistName: String
    /// 专辑名；`nil` 表示未知。
    public var albumTitle: String?
    /// 收藏或加入歌单的时间；`nil` 表示未知（不做时间衰减）。
    public var addedAt: Date?
    /// `true` 为收藏，`false` 为本机歌单条目。同一首歌既收藏又在歌单里时传两条。
    public var isFavorite: Bool

    public init(
        track: TrackRef, title: String, artistName: String, albumTitle: String? = nil,
        addedAt: Date? = nil, isFavorite: Bool
    ) {
        self.track = track
        self.title = title
        self.artistName = artistName
        self.albumTitle = albumTitle
        self.addedAt = addedAt
        self.isFavorite = isFavorite
    }
}

/// ``PreferenceProfileBuilder/build(from:now:)`` 的输入：调用方按设置收集，未开启的信号传空数组。
///
/// 只是计算时的输入聚合，不持久化（``RuleTrack`` 不是 `Codable`）；要保存的是各条记录本身。
public struct PreferenceSignals: Sendable, Hashable {
    /// 资料库曲目（同时作为艺人、流派、专辑的对照表）。
    public var library: [RuleTrack]
    /// 本 App 的收听日志。
    public var listeningEvents: [ListeningEvent]
    /// 收藏与本机歌单条目。
    public var savedTracks: [SavedTrackSignal]
    /// 搜索记录。
    public var searches: [SearchHistoryEntry]
    /// 识曲记录。
    public var recognitions: [RecognitionHistoryEntry]

    public init(
        library: [RuleTrack] = [],
        listeningEvents: [ListeningEvent] = [],
        savedTracks: [SavedTrackSignal] = [],
        searches: [SearchHistoryEntry] = [],
        recognitions: [RecognitionHistoryEntry] = []
    ) {
        self.library = library
        self.listeningEvents = listeningEvents
        self.savedTracks = savedTracks
        self.searches = searches
        self.recognitions = recognitions
    }
}

/// 偏好信号的来源。
public enum PreferenceSource: String, Sendable, Hashable, Codable, CaseIterable {
    /// 本 App 的收听日志（``ListeningEvent``）。
    case listening
    /// 收藏。
    case favorite
    /// 本机歌单条目。
    case playlist
    /// 搜索：从结果里选中的条目，或名字与搜索词互相包含的资料库艺人、流派。
    case search
    /// 识曲。
    case recognition
    /// 资料库统计（播放次数、最近加入）：弱信号，总是使用。
    case libraryStats

    /// 中文名称。
    public var label: String {
        switch self {
        case .listening: "收听"
        case .favorite: "收藏"
        case .playlist: "歌单"
        case .search: "搜索"
        case .recognition: "识曲"
        case .libraryStats: "资料库统计"
        }
    }
}

// MARK: - 参数

/// ``PreferenceProfileBuilder`` 的参数。默认值即产品默认。
///
/// 每条信号的权重都乘时间衰减 0.5^(距 `now` 的天数 / ``halfLifeDays``)；晚于 `now` 的按 `now` 算，没有日期的不衰减。
public struct PreferenceProfileConfig: Sendable, Hashable {
    /// 时间衰减的半衰期（天）。不大于 0 时不衰减。
    public var halfLifeDays = 30.0

    /// 收听播完（`completed`）：艺人、流派、专辑、曲目各加。
    public var completedWeight = 1.0
    /// 切歌 / 中断但听得够久（不少于 ``partialListenMinimumSeconds`` 秒，或不少于时长的 ``partialListenMinimumFraction``）。
    public var partialListenWeight = 0.5
    public var partialListenMinimumSeconds: TimeInterval = 60
    public var partialListenMinimumFraction = 0.5
    /// 跳过且已播不足此秒数才扣分；跳过但听得更久的不加也不扣。
    public var skipMaximumSeconds: TimeInterval = 30
    /// 跳过对曲目的扣分（正数）。
    public var skipTrackPenalty = 0.7
    /// 跳过对艺人的扣分（正数）。
    public var skipArtistPenalty = 0.2

    /// 收藏：艺人、流派、专辑、曲目各加。
    public var favoriteWeight = 3.0
    /// 本机歌单条目：艺人、流派、专辑、曲目各加。
    public var playlistWeight = 1.5

    /// 从搜索结果选中条目：加给艺人，选中的是歌时再加给曲目。
    public var searchSelectionWeight = 2.0
    /// 搜索词：加给名字与搜索词互相包含（规范化后）的资料库艺人与流派。
    public var searchQueryWeight = 0.8
    /// 搜索词与名字互相包含时，被包含的一方至少几个字符（两者完全相同不受此限），避免一个字母命中一大片。
    public var searchQueryMinimumMatchLength = 2

    /// 识曲：加给艺人与流派；对得上资料库曲目时再加给专辑与曲目。
    public var recognitionWeight = 2.5

    /// 资料库播放次数：艺人 += 此值 × log1p(播放次数)，按上次播放时间衰减（未知不衰减）。
    public var playCountWeight = 0.3
    /// 最近 ``recentlyAddedDays`` 天内加入资料库：艺人与专辑各加（按加入时间衰减）。
    public var recentlyAddedWeight = 0.5
    public var recentlyAddedDays = 30

    /// ``PreferenceProfile/searchTerms`` 最多几个。
    public var maxSearchTerms = 5
    /// ``PreferenceProfile/recognizedArtists`` 最多几个。
    public var maxRecognizedArtists = 5
    /// 不参与流派偏好的泛化流派名（忽略大小写与全半角），如几乎每首歌都带的 "Music"。
    public var ignoredGenreNames: Set<String> = ["Music", "音乐"]

    public init() {}
}

// MARK: - 偏好画像

/// 偏好画像：各维度的亲和度（越大越喜欢，可为负）与辅助信息，由 ``PreferenceProfileBuilder`` 生成。
///
/// 键的约定：艺人、流派为规范化名字（``nameKey(_:)``）；专辑为 ``albumKey(artistName:albumTitle:)``；
/// 曲目为 ``TrackRef/preferredKey``（对得上资料库时取资料库曲目的）。
public struct PreferenceProfile: Sendable, Hashable {
    /// 艺人亲和度；跳过会扣分，可为负。
    public let artistAffinity: [String: Double]
    /// 流派亲和度（不含泛化流派）。
    public let genreAffinity: [String: Double]
    /// 专辑亲和度。
    public let albumAffinity: [String: Double]
    /// 曲目亲和度，已扣除跳过（只被跳过的曲目为负）。
    public let trackAffinity: [String: Double]
    /// 艺人键 → 展示名（第一次出现的写法，资料库优先）。
    public let artistNames: [String: String]
    /// 流派键 → 展示名。
    public let genreNames: [String: String]
    /// 专辑键 → 专辑名。
    public let albumNames: [String: String]
    /// 被跳过（已播不足 ``PreferenceProfileConfig/skipMaximumSeconds`` 秒）的曲目 → 衰减后的累计扣分（正数），
    /// 已计入 ``trackAffinity``。
    public let skippedTracks: [String: Double]
    /// 曲目 → 最近一次播放时间（收听日志的开始时间与资料库上次播放时间取较晚者）。
    public let recentlyPlayed: [String: Date]
    /// 最近的搜索词（按规范化去重，新的在前），供每日推荐做曲库搜索。
    public let searchTerms: [String]
    /// 最近识曲识别到的艺人（展示名，去重，新的在前）。
    public let recognizedArtists: [String]
    /// 各来源起作用的信号条数：收听只计有加减分的记录，资料库统计计有贡献的曲目数。
    public let signalCounts: [PreferenceSource: Int]

    /// 按来源拆开的艺人 / 专辑 / 曲目亲和度（曲目只含加分，跳过见 `skippedTracks`），供推荐理由使用。
    let artistSources: [String: SourceWeights]
    let albumSources: [String: SourceWeights]
    let trackSources: [String: SourceWeights]
    /// 艺人 / 曲目 → 带来搜索加分的最近一次搜索词（展示用写法）。
    let searchQueryByArtist: [String: String]
    let searchQueryByTrack: [String: String]
    /// 艺人 / 曲目 → 最近一次识曲的歌名。
    let recognitionByArtist: [String: String]
    let recognitionByTrack: [String: String]

    /// 除资料库统计外是否有任一信号（收听、收藏、歌单、搜索、识曲）。
    public var hasExplicitSignals: Bool {
        PreferenceSource.allCases.contains { $0 != .libraryStats && (signalCounts[$0] ?? 0) > 0 }
    }

    /// 亲和度为正的艺人，按亲和度降序（同分按键），最多 `limit` 个。
    public func topArtists(limit: Int) -> [TopArtist] {
        Self.ranked(artistAffinity, limit: limit).map { entry in
            TopArtist(
                key: entry.key, name: artistNames[entry.key] ?? entry.key, score: entry.value,
                primarySource: artistSources[entry.key]?.primarySource ?? .listening
            )
        }
    }

    /// 亲和度为正的流派，按亲和度降序（同分按键），最多 `limit` 个。
    public func topGenres(limit: Int) -> [TopGenre] {
        Self.ranked(genreAffinity, limit: limit).map { entry in
            TopGenre(key: entry.key, name: genreNames[entry.key] ?? entry.key, score: entry.value)
        }
    }

    /// 艺人、流派名的键：NFKC、不区分大小写与全半角、合并空白（与智能规则相同）。
    public static func nameKey(_ name: String) -> String {
        RuleText.normalized(name)
    }

    /// 专辑的键：艺人键 + U+001F + 专辑名键（不同艺人的同名专辑不合并）。
    public static func albumKey(artistName: String, albumTitle: String) -> String {
        PreferenceNames.albumKey(artist: RuleText.normalized(artistName), album: RuleText.normalized(albumTitle))
    }

    private static func ranked(_ affinity: [String: Double], limit: Int) -> [(key: String, value: Double)] {
        guard limit > 0 else { return [] }
        return Array(
            affinity.filter { $0.value > 0 }
                .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
                .prefix(limit)
        )
    }

    /// ``topArtists(limit:)`` 的一项。
    public struct TopArtist: Sendable, Hashable {
        /// 艺人键。
        public var key: String
        /// 展示名。
        public var name: String
        /// 亲和度（> 0）。
        public var score: Double
        /// 贡献最大的来源。
        public var primarySource: PreferenceSource

        public init(key: String, name: String, score: Double, primarySource: PreferenceSource) {
            self.key = key
            self.name = name
            self.score = score
            self.primarySource = primarySource
        }
    }

    /// ``topGenres(limit:)`` 的一项。
    public struct TopGenre: Sendable, Hashable {
        public var key: String
        public var name: String
        public var score: Double

        public init(key: String, name: String, score: Double) {
            self.key = key
            self.name = name
            self.score = score
        }
    }
}

// MARK: - 内部工具

/// 按来源拆开的权重（固定 6 个字段，避免为每个键分配字典）。
struct SourceWeights: Sendable, Hashable {
    var listening = 0.0
    var favorite = 0.0
    var playlist = 0.0
    var search = 0.0
    var recognition = 0.0
    var libraryStats = 0.0

    subscript(source: PreferenceSource) -> Double {
        get {
            switch source {
            case .listening: listening
            case .favorite: favorite
            case .playlist: playlist
            case .search: search
            case .recognition: recognition
            case .libraryStats: libraryStats
            }
        }
        set {
            switch source {
            case .listening: listening = newValue
            case .favorite: favorite = newValue
            case .playlist: playlist = newValue
            case .search: search = newValue
            case .recognition: recognition = newValue
            case .libraryStats: libraryStats = newValue
            }
        }
    }

    /// 合计（固定的相加顺序，结果确定）。
    var total: Double { listening + favorite + playlist + search + recognition + libraryStats }

    /// 加分最多的来源；并列取声明顺序靠前的；没有正值时为 `nil`。
    var primarySource: PreferenceSource? {
        var best: PreferenceSource?
        var bestValue = 0.0
        for source in PreferenceSource.allCases where self[source] > bestValue {
            best = source
            bestValue = self[source]
        }
        return best
    }
}

/// 名字归并（``RuleText/normalized(_:)``），同一原始字符串只规范化一次。画像与排序共用，保证键一致。
struct PreferenceNames {
    private var cache: [String: String] = [:]

    init() {}

    /// 规范化后的键；为空返回 `nil`。
    mutating func key(_ raw: String) -> String? {
        if let hit = cache[raw] { return hit.isEmpty ? nil : hit }
        let key = RuleText.normalized(raw)
        cache[raw] = key
        return key.isEmpty ? nil : key
    }

    /// 一首曲目的各个键；`ignoredGenres` 为已规范化的泛化流派。
    mutating func keys(for track: RuleTrack, ignoredGenres: Set<String>) -> PreferenceTrackKeys {
        let artist = key(track.artistName)
        var genres: [String] = []
        for name in track.genreNames {
            guard let genre = key(name), !ignoredGenres.contains(genre), !genres.contains(genre) else { continue }
            genres.append(genre)
        }
        var album: String?
        if let title = track.albumTitle, let albumName = key(title) {
            album = Self.albumKey(artist: artist, album: albumName)
        }
        return PreferenceTrackKeys(track: track.ref.preferredKey, artist: artist, genres: genres, album: album)
    }

    /// 展示名：去首尾空白。
    static func display(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 专辑键：艺人键 + U+001F + 专辑名键。
    static func albumKey(artist: String?, album: String) -> String {
        (artist ?? "") + "\u{1F}" + album
    }
}

/// 一首曲目的各个键。
struct PreferenceTrackKeys: Sendable, Hashable {
    /// ``TrackRef/preferredKey``。
    let track: String
    /// 艺人键；艺人名为空时为 `nil`。
    let artist: String?
    /// 流派键（已去重）。
    let genres: [String]
    /// 专辑键；专辑名未知或为空时为 `nil`。
    let album: String?
}
