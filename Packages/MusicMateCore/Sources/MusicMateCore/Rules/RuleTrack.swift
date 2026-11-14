import Foundation

/// 规则求值的输入：一首**资料库**歌曲中可供规则判断的属性（PRD FR-LIB-02）。
///
/// - 规则只对用户资料库内的歌曲求值，曲库（catalog）内容不参与：``ref`` 没有 `libraryId` 的条目
///   会被 ``RuleEvaluator`` 跳过，只计入 ``RuleEvaluation/skippedNonLibraryCount``。
/// - 可空字段表示"未知"：条件用到它时得到 ``RuleOutcome/unknown``，绝不当作 0 或"从未播放"（PRD 15 R2）。
public struct RuleTrack: Sendable, Hashable {
    /// 曲目引用；资料库条目必须带 `libraryId`。
    public var ref: TrackRef
    /// 曲名（只用于展示样本，不参与条件）。
    public var title: String
    /// 艺人名；规范化后为空视为未知。
    public var artistName: String
    /// 专辑名；`nil` 表示未知（只用于展示）。
    public var albumTitle: String?
    /// 流派名；为空（或全是空白）视为未知。
    public var genreNames: [String]
    /// 加入资料库的时间；`nil` 表示未知。
    public var libraryAddedDate: Date?
    /// 上次播放时间；`nil` 表示未知，不等于"从未播放"。系统给出的值可能只反映本设备。
    public var lastPlayedDate: Date?
    /// 播放次数；`nil` 表示未知，不等于 0。
    public var playCount: Int?
    /// 时长（秒）；`nil` 表示未知（只用于展示）。
    public var duration: TimeInterval?

    public init(
        ref: TrackRef,
        title: String,
        artistName: String,
        albumTitle: String? = nil,
        genreNames: [String] = [],
        libraryAddedDate: Date? = nil,
        lastPlayedDate: Date? = nil,
        playCount: Int? = nil,
        duration: TimeInterval? = nil
    ) {
        self.ref = ref
        self.title = title
        self.artistName = artistName
        self.albumTitle = albumTitle
        self.genreNames = genreNames
        self.libraryAddedDate = libraryAddedDate
        self.lastPlayedDate = lastPlayedDate
        self.playCount = playCount
        self.duration = duration
    }

    /// 是否资料库条目（有 `libraryId`）。规则只对资料库条目求值。
    public var isLibraryItem: Bool { ref.libraryId != nil }
}

/// 一首歌对一个条件（或条件组合）的三值结果。
public enum RuleOutcome: Sendable, Hashable {
    /// 匹配。
    case match
    /// 不匹配。
    case noMatch
    /// 所需字段缺失或条件无法判断：单独列出，不当作匹配或不匹配。
    case unknown

    /// 三值 AND：任一不匹配 → 不匹配；否则任一未知 → 未知；否则匹配。
    public func and(_ other: RuleOutcome) -> RuleOutcome {
        switch (self, other) {
        case (.noMatch, _), (_, .noMatch): .noMatch
        case (.unknown, _), (_, .unknown): .unknown
        case (.match, .match): .match
        }
    }

    /// 多个结果的 AND；空序列为 ``match``（没有条件时全部命中）。
    public static func all(_ outcomes: some Sequence<RuleOutcome>) -> RuleOutcome {
        outcomes.reduce(.match) { $0.and($1) }
    }
}

/// 规则文本比较用的规范化：兼容分解（NFKC，含全角 → 半角、半角片假名 → 全角）、
/// 不区分大小写与全半角、去首尾空白并把连续空白合成一个空格。
///
/// 保留变音符号：日文浊音"ガ"与"カ"、"é"与"e"视为不同，避免误匹配。
enum RuleText {
    static func normalized(_ text: String) -> String {
        text.precomposedStringWithCompatibilityMapping
            .folding(options: [.caseInsensitive, .widthInsensitive], locale: nil)
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }
}

/// 一首歌规范化后的文本字段：按需计算，每首歌每个字段最多算一次。
struct RuleTrackText {
    private let artistName: String
    private let genreNames: [String]
    private var normalizedArtist: String?
    private var normalizedGenres: [String]?

    init(_ track: RuleTrack) {
        artistName = track.artistName
        genreNames = track.genreNames
    }

    /// 规范化后的艺人名；为空表示未知。
    mutating func artist() -> String {
        if let normalizedArtist { return normalizedArtist }
        let value = RuleText.normalized(artistName)
        normalizedArtist = value
        return value
    }

    /// 规范化后的非空流派名；为空表示未知。
    mutating func genres() -> [String] {
        if let normalizedGenres { return normalizedGenres }
        let value = genreNames.map(RuleText.normalized).filter { !$0.isEmpty }
        normalizedGenres = value
        return value
    }
}
