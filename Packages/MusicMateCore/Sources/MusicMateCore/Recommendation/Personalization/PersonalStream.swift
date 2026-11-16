import Foundation

// MARK: - 候选

/// "猜你喜欢"无限流的一首候选：资料库歌曲来自"猜你喜欢"的结果（``from(_:)``），
/// 曲库歌曲来自每日推荐的曲库查询（``from(_:profile:config:)``）。
public struct PersonalStreamCandidate: Sendable, Hashable {
    public var track: RuleTrack
    /// 基础分，越高越优先：资料库候选为"猜你喜欢"的分数，曲库候选为每日推荐给它的曲库分数。
    public var baseScore: Double
    /// 推荐理由：给界面 / 日志的一句中文。
    public var reason: String

    public init(track: RuleTrack, baseScore: Double, reason: String) {
        self.track = track
        self.baseScore = baseScore
        self.reason = reason
    }

    /// 资料库候选：沿用"猜你喜欢"的分数与理由（``RecommendationReason/message``）。
    public static func from(_ item: GuessYouLikeItem) -> PersonalStreamCandidate {
        PersonalStreamCandidate(track: item.track, baseScore: item.score, reason: item.reason.message)
    }

    /// 曲库候选：分数与每日推荐给同一候选的分数相同（``DailyMixComposer/catalogScore(_:profile:config:)``：
    /// 来源优先级 + 亲和度 − rank 扣分），理由为 ``DailyMixSource/message``。
    public static func from(
        _ candidate: DailyMixCandidate, profile: PreferenceProfile, config: DailyMixComposerConfig = DailyMixComposerConfig()
    ) -> PersonalStreamCandidate {
        PersonalStreamCandidate(
            track: candidate.track, baseScore: DailyMixComposer.catalogScore(candidate, profile: profile, config: config),
            reason: candidate.source.message
        )
    }
}

// MARK: - 参数

/// ``PersonalStreamSession`` 的参数。默认值即产品默认。
public struct PersonalStreamConfig: Sendable, Hashable {
    /// 最近选出的这么多首里出现过的艺人暂不选；除冷却中的艺人外别无候选时照选。不大于 0 时不冷却。
    public var artistCooldown = 3
    /// 播放不到这么多秒就跳过，算"快速跳过"。
    public var quickSkipSeconds: TimeInterval = 30
    /// 快速跳过后，该艺人本次会话的系数乘以此值。
    public var quickSkipArtistFactor = 0.5
    /// 快速跳过后，该曲每个流派本次会话的系数乘以此值。
    public var quickSkipGenreFactor = 0.8
    /// 播完（结束时未跳过）后，该艺人本次会话的系数乘以此值。
    public var completedArtistFactor = 1.1
    /// 会话系数的下限：多次快速跳过叠加也不低于此值（一首歌多个流派的系数之积同样不低于此值）。
    public var minimumFactor = 0.1
    /// 会话系数的上限：多次播完叠加也不高于此值。
    public var maximumFactor = 1.5
    /// 每次从调整后分数最高的这么多首里抽（小于 1 时按 1 处理）。
    public var topK = 8
    /// 抽样的 softmax 温度：权重 ∝ exp(调整后分数 / 温度)，越大越随机；不大于 0 时总选调整后分数最高的。
    public var temperature = 0.3
    /// 剩余候选少于此值时 ``PersonalStreamSession/needsMoreCandidates`` 为 `true`。
    public var refillThreshold = 10
    /// 不参与流派降权的笼统流派名（按 ``PreferenceProfile/nameKey(_:)`` 比较）：曲库歌曲几乎都带 "Music"，降它等于全体降权。
    public var ignoredGenreNames: Set<String> = ["Music", "音乐"]

    public init() {}
}

// MARK: - 会话

/// "猜你喜欢"无限流的挑歌会话：App 往候选池里补候选（资料库 + 曲库），要下一首时调 ``next(using:)``，
/// 一首歌放完或被跳过时调 ``recordEnd(_:playedSeconds:skipped:)``。反馈只影响本次会话。
///
/// - 去重：按 ``TrackRef/match(_:)``；进过候选池的（仍在池中或已选出的）不再加入。
/// - 选歌：调整后分数 = baseScore × 艺人系数 × 流派系数（各流派系数之积）；baseScore 为负时改为除以系数，
///   降权总让分数变低。先排除最近 ``PersonalStreamConfig/artistCooldown`` 首里的艺人（排除后为空就不排除），
///   按调整后分数降序（同分按加入顺序）取前 topK，按 softmax(分数 / 温度) 加权抽一首。
/// - 反馈：快速跳过 → 该艺人 × quickSkipArtistFactor、该曲各流派 × quickSkipGenreFactor；播完 → 该艺人 × completedArtistFactor；
///   都限制在 minimumFactor...maximumFactor。艺人、流派按 ``PreferenceProfile/nameKey(_:)`` 归并，艺人名为空的不冷却、不调系数。
///
/// 值类型；不依赖字典 / 集合的遍历顺序，同样的输入配同一种子的 ``SeededRandomNumberGenerator`` 总是选出同样的序列。
public struct PersonalStreamSession: Sendable {
    /// 建会话时的画像（App 把曲库候选转成 ``PersonalStreamCandidate`` 时用）。
    public let profile: PreferenceProfile
    public let config: PersonalStreamConfig

    /// 候选池，按加入顺序。
    private var pool: [Entry] = []
    /// 已选出的，按选出顺序。
    private var picked: [Entry] = []
    /// 进过候选池的所有引用（含已选出的）与按每种 ID 的键找它们的索引；只增不减。
    private var seenRefs: [TrackRef] = []
    private var seenIndex: [String: [Int]] = [:]
    /// 本会话的艺人 / 流派系数，键为 nameKey；没有记录即 1。
    private var artistFactors: [String: Double] = [:]
    private var genreFactors: [String: Double] = [:]
    private let ignoredGenreKeys: Set<String>

    public init(profile: PreferenceProfile, config: PersonalStreamConfig = PersonalStreamConfig()) {
        self.profile = profile
        self.config = config
        ignoredGenreKeys = Set(config.ignoredGenreNames.map(PreferenceProfile.nameKey))
    }

    /// 已选出的曲目，按选出顺序。
    public var history: [TrackRef] { picked.map(\.candidate.track.ref) }
    /// 候选池里还剩几首。
    public var remainingCount: Int { pool.count }
    /// 剩余候选少于 ``PersonalStreamConfig/refillThreshold``，该补候选了。
    public var needsMoreCandidates: Bool { pool.count < config.refillThreshold }

    /// 加入候选；与进过候选池的（仍在池中或已选出的）或本批前面的是同一首歌（`match` 为 `.same`）的不加入。
    /// - Returns: 实际加入的首数（为 0 说明这批全是重复的）。
    @discardableResult
    public mutating func addCandidates(_ candidates: [PersonalStreamCandidate]) -> Int {
        var added = 0
        for candidate in candidates where !hasSeen(candidate.track.ref) {
            markSeen(candidate.track.ref)
            pool.append(Entry(candidate, ignoredGenreKeys: ignoredGenreKeys))
            added += 1
        }
        return added
    }

    /// 选下一首：移出候选池并记入 ``history``；池空时返回 `nil`。
    public mutating func next<G: RandomNumberGenerator>(using generator: inout G) -> PersonalStreamCandidate? {
        guard !pool.isEmpty else { return nil }
        let cooling = coolingArtistKeys()
        var eligible = pool.indices.filter { !cooling.contains(pool[$0].artistKey) }
        if eligible.isEmpty { eligible = Array(pool.indices) }
        let ranked = eligible
            .map { (index: $0, score: adjustedScore(pool[$0])) }
            .sorted { $0.score != $1.score ? $0.score > $1.score : $0.index < $1.index }
            .prefix(max(1, config.topK))
        let chosen = pool.remove(at: Self.sample(Array(ranked), temperature: config.temperature, using: &generator))
        picked.append(chosen)
        return chosen.candidate
    }

    /// 用系统随机数选下一首（App 正常使用；测试用 ``next(using:)`` 注入固定种子）。
    public mutating func next() -> PersonalStreamCandidate? {
        var generator = SystemRandomNumberGenerator()
        return next(using: &generator)
    }

    /// 一首歌结束（放完或被跳过）。只认本会话选出过的曲目（按 `match`），其他忽略。
    ///
    /// - 跳过且播放不到 quickSkipSeconds 秒：该艺人与该曲各流派降权；
    /// - 未跳过（播完）：该艺人小幅升权；
    /// - 播了 quickSkipSeconds 秒以上才跳过：不变。
    public mutating func recordEnd(_ track: TrackRef, playedSeconds: Double, skipped: Bool) {
        guard let entry = picked.last(where: { $0.candidate.track.ref.match(track) == .same }) else { return }
        let artist = entry.artistKey
        if skipped {
            guard playedSeconds < config.quickSkipSeconds else { return }
            if !artist.isEmpty { artistFactors[artist] = clamped(artistFactor(key: artist) * config.quickSkipArtistFactor) }
            for genre in entry.genreKeys {
                genreFactors[genre] = clamped((genreFactors[genre] ?? 1) * config.quickSkipGenreFactor)
            }
        } else if !artist.isEmpty {
            artistFactors[artist] = clamped(artistFactor(key: artist) * config.completedArtistFactor)
        }
    }

    /// 本会话里某位艺人的系数（没有反馈时为 1）。
    public func artistFactor(for artistName: String) -> Double {
        artistFactor(key: PreferenceProfile.nameKey(artistName))
    }

    /// 本会话里某个流派的系数（没有反馈时为 1）。
    public func genreFactor(for genreName: String) -> Double {
        genreFactors[PreferenceProfile.nameKey(genreName)] ?? 1
    }

    /// 某个候选在本会话当前的调整后分数（排序与抽样所用的分数）。
    public func adjustedScore(of candidate: PersonalStreamCandidate) -> Double {
        adjustedScore(Entry(candidate, ignoredGenreKeys: ignoredGenreKeys))
    }
}

extension PersonalStreamSession {
    /// 候选与预先算好的艺人键（艺人名为空时为空串）、流派键（去重，去掉空的与笼统流派）。
    fileprivate struct Entry: Sendable {
        let candidate: PersonalStreamCandidate
        let artistKey: String
        let genreKeys: [String]

        init(_ candidate: PersonalStreamCandidate, ignoredGenreKeys: Set<String>) {
            self.candidate = candidate
            artistKey = PreferenceProfile.nameKey(candidate.track.artistName)
            var genres: [String] = []
            for name in candidate.track.genreNames {
                let key = PreferenceProfile.nameKey(name)
                if !key.isEmpty, !ignoredGenreKeys.contains(key), !genres.contains(key) { genres.append(key) }
            }
            genreKeys = genres
        }
    }

    /// 是否与进过候选池的某个引用 `match` 为 `.same`（`.same` 必有一种 ID 的键相同，按键找即可）。
    fileprivate func hasSeen(_ ref: TrackRef) -> Bool {
        DailyMixComposer.idKeys(ref).contains { key in
            seenIndex[key]?.contains { seenRefs[$0].match(ref) == .same } ?? false
        }
    }

    fileprivate mutating func markSeen(_ ref: TrackRef) {
        for key in DailyMixComposer.idKeys(ref) { seenIndex[key, default: []].append(seenRefs.count) }
        seenRefs.append(ref)
    }

    /// 最近 artistCooldown 首选出的艺人键（不含空串）。
    fileprivate func coolingArtistKeys() -> Set<String> {
        guard config.artistCooldown > 0 else { return [] }
        return Set(picked.suffix(config.artistCooldown).map(\.artistKey).filter { !$0.isEmpty })
    }

    fileprivate func artistFactor(key: String) -> Double {
        artistFactors[key] ?? 1
    }

    fileprivate func clamped(_ factor: Double) -> Double {
        min(config.maximumFactor, max(config.minimumFactor, factor))
    }

    /// baseScore × 艺人系数 × 流派系数（各流派系数之积，不低于 minimumFactor）；baseScore 为负时除以系数。
    fileprivate func adjustedScore(_ entry: Entry) -> Double {
        var genre = 1.0
        for key in entry.genreKeys { genre *= genreFactors[key] ?? 1 }
        let factor = artistFactor(key: entry.artistKey) * max(config.minimumFactor, genre)
        let base = entry.candidate.baseScore
        return base >= 0 ? base * factor : base / factor
    }

    /// 按 softmax(分数 / 温度) 加权抽一个，返回候选池下标。`ranked` 非空、按分数降序；只有一个或温度不大于 0 时取第一个。
    fileprivate static func sample<G: RandomNumberGenerator>(
        _ ranked: [(index: Int, score: Double)], temperature: Double, using generator: inout G
    ) -> Int {
        guard ranked.count > 1, temperature > 0 else { return ranked[0].index }
        // 先减去最高分再取指数，不会溢出；最高分的权重为 1，总权重不为 0。
        let top = ranked[0].score
        let weights = ranked.map { exp(($0.score - top) / temperature) }
        let target = generator.nextUnit() * weights.reduce(0, +)
        var cumulative = 0.0
        for (offset, weight) in weights.enumerated() {
            cumulative += weight
            if target < cumulative { return ranked[offset].index }
        }
        return ranked[0].index
    }
}
