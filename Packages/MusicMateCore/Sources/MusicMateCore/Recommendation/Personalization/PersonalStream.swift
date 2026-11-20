import Foundation

// MARK: - 候选

/// "猜你喜欢"无限流的一首候选：资料库歌曲来自"猜你喜欢"的结果（``from(_:)``），
/// 曲库歌曲来自每日推荐的曲库查询（``from(_:profile:config:)``）。
public struct PersonalStreamCandidate: Sendable, Hashable {
    /// 候选来源。两类候选的分数尺度不同（"猜你喜欢"分数 / 每日推荐的曲库分数），会话按来源各自排名、归一后再合并。
    public enum Source: String, Sendable, Hashable, CaseIterable {
        /// 资料库歌曲（"猜你喜欢"的结果）。
        case library
        /// 曲库歌曲（每日推荐的曲库查询）。
        case catalog
    }

    public var track: RuleTrack
    /// 基础分，越高越优先：资料库候选为"猜你喜欢"的分数，曲库候选为每日推荐给它的曲库分数。
    public var baseScore: Double
    /// 推荐理由：给界面 / 日志的一句中文。
    public var reason: String
    /// 来源：第 ``PersonalStreamConfig/catalogStartPick`` 首之前只挑资料库候选（情境会话除外）。
    public var source: Source
    /// 用情境连续播放所选情境的搜索词（``WeatherMapping/searchTerms(for:)``）从曲库搜来时为那个搜索词，由 App 填；
    /// 情境会话据此把它算作强相关（``WeatherSceneRelevance/strong``）。其余为 nil。
    public var sceneSearchTerm: String?

    public init(
        track: RuleTrack, baseScore: Double, reason: String, source: Source = .library, sceneSearchTerm: String? = nil
    ) {
        self.track = track
        self.baseScore = baseScore
        self.reason = reason
        self.source = source
        self.sceneSearchTerm = sceneSearchTerm
    }

    /// 资料库候选：沿用"猜你喜欢"的分数与理由（``RecommendationReason/message``）。
    public static func from(_ item: GuessYouLikeItem) -> PersonalStreamCandidate {
        PersonalStreamCandidate(track: item.track, baseScore: item.score, reason: item.reason.message, source: .library)
    }

    /// 曲库候选：分数与每日推荐给同一候选的分数相同（``DailyMixComposer/catalogScore(_:profile:config:)``：
    /// 来源优先级 + 亲和度 − rank 扣分），理由为 ``DailyMixSource/message``。
    public static func from(
        _ candidate: DailyMixCandidate, profile: PreferenceProfile, config: DailyMixComposerConfig = DailyMixComposerConfig()
    ) -> PersonalStreamCandidate {
        PersonalStreamCandidate(
            track: candidate.track, baseScore: DailyMixComposer.catalogScore(candidate, profile: profile, config: config),
            reason: candidate.source.message, source: .catalog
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
    /// 偏好前段的最少首数：每次只在可选候选按偏好排名的前 max(topK, ⌈topFraction × 可选首数⌉) 名里抽
    /// （PRD FR-REC-05 第 3 条"前 30 首或前 20%，取较多者"；小于 1 时按 1 处理）。
    public var topK = 30
    /// 偏好前段占可选候选的比例（见 ``topK``）。
    public var topFraction = 0.2
    /// 抽样温度：前段里每个来源各自把调整后分数线性归一到 0…1（与分数的绝对大小无关），权重 ∝ exp(归一后分数 / 温度)，
    /// 同一来源内最高与最低的权重之比为 e^(1/温度)；越大越随机。不大于 0 时总选排名最前的（不看记忆降权）。
    public var temperature = 0.5
    /// 从第几首起曲库候选进入抽样（从 1 数）：之前只从资料库候选里挑，没有可选的资料库候选时照选曲库。
    public var catalogStartPick = 3
    /// 每次会话的前这么多首避开最近交出过的歌：按 ``recentDeliveryWeights`` 降权，上一次会话的歌最多 ``maxRepeatsFromLastSession`` 首。
    public var freshPicks = 10
    /// 前 ``freshPicks`` 首里，记忆中最近第 1、2、3… 次会话（按最近交出它的那次算）交出过的歌的抽样权重系数；没列到的不降权。
    public var recentDeliveryWeights: [Double] = [0.1, 0.25, 0.5]
    /// 前 ``freshPicks`` 首里，上一次会话交出过的歌最多选这么多首，够了就不再选（别无候选时照选）。
    public var maxRepeatsFromLastSession = 2
    /// 第一首的可选候选不少于这么多首时，避开记忆里最近几次会话的第一首；更少时允许重复（PRD 第 8 条）。
    public var varietyMinimumCandidates = 10
    /// 记忆里留最近这么多次会话的第一首。
    public var rememberedFirstTracks = 5
    /// 记忆里留最近这么多次会话交出过的歌，合计最多 ``rememberedTrackLimit`` 首。
    public var rememberedSessions = 3
    /// 记忆里交出过的歌合计最多这么多首：超出时先丢最旧会话的，同一次会话留开头的。
    public var rememberedTrackLimit = 200
    /// 剩余候选少于此值时 ``PersonalStreamSession/needsMoreCandidates`` 为 `true`。
    public var refillThreshold = 10
    /// 不参与流派降权的笼统流派名（按 ``PreferenceProfile/nameKey(_:)`` 比较）：曲库歌曲几乎都带 "Music"，降它等于全体降权。
    public var ignoredGenreNames: Set<String> = ["Music", "音乐"]

    public init() {}
}

// MARK: - 情境

/// 情境连续播放的情境（F4a 情境优先），交给 ``PersonalStreamSession/init(profile:config:memory:scene:)``；"猜你喜欢"不传。
public struct PersonalStreamScene: Sendable {
    /// 情境与习惯：传 App 给候选分数加情境偏置的那一份（``WeatherMappingConfig/sceneStream``），
    /// 中 / 负按它的 ``RecommendationWeather/affinity(of:)`` 分。
    public var weather: RecommendationWeather
    /// 每首歌在这个情境下的播放次数（``WeatherScenePlayCounts/init(scene:events:within:)``）。
    public var playCounts: WeatherScenePlayCounts
    public var config: WeatherSceneStreamConfig

    public init(
        weather: RecommendationWeather, playCounts: WeatherScenePlayCounts = WeatherScenePlayCounts(),
        config: WeatherSceneStreamConfig = WeatherSceneStreamConfig()
    ) {
        self.weather = weather
        self.playCounts = playCounts
        self.config = config
    }

    /// 候选的相关度（``WeatherSceneRelevance/classify(_:scene:affinity:sceneSearchTerm:scenePlayCount:config:)``）。
    public func relevance(of candidate: PersonalStreamCandidate) -> WeatherSceneRelevance {
        WeatherSceneRelevance.classify(
            candidate.track, scene: weather.scene, affinity: weather.affinity(of: candidate.track),
            sceneSearchTerm: candidate.sceneSearchTerm, scenePlayCount: playCounts.count(for: candidate.track.ref),
            config: config
        )
    }
}

// MARK: - 跨会话记忆

/// "猜你喜欢"的跨会话记忆（PRD FR-REC-05 第 4 条）：最近几次会话的第一首，与最近几次会话交出过的歌。
///
/// 新会话（``PersonalStreamSession/init(profile:config:memory:)``）据此让第一首避开最近几次的第一首、前几首避开最近交出过的歌；
/// 交出歌后用 ``PersonalStreamSession/updatedMemory``（或 ``recording(_:config:)``）得到并入本次结果的记忆，由 App 存在本机。
/// 同一首歌按 ``TrackRef/match(_:)`` 认（与会话内去重相同）。
public struct PersonalStreamMemory: Sendable, Codable, Equatable {
    /// 最近几次会话的第一首，最近的在前。
    public private(set) var recentFirstTracks: [TrackRef] = []
    /// 最近几次会话交出过的歌：一次会话一组（按交出顺序），最近的会话在前。
    public private(set) var recentSessions: [[TrackRef]] = []

    public init() {}

    /// 没有任何记录。
    public var isEmpty: Bool { recentFirstTracks.isEmpty && recentSessions.isEmpty }

    /// 并入一次会话交出的歌（按交出顺序）：它的第一首成为最近的第一首，整组成为最近一次会话，超出上限时挤掉最旧的
    /// （``PersonalStreamConfig/rememberedFirstTracks``、``PersonalStreamConfig/rememberedSessions``、
    /// ``PersonalStreamConfig/rememberedTrackLimit``）。一首也没交出的会话不改变记忆。纯函数。
    public func recording(_ delivered: [TrackRef], config: PersonalStreamConfig = PersonalStreamConfig()) -> PersonalStreamMemory {
        guard let first = delivered.first else { return self }
        var memory = PersonalStreamMemory()
        memory.recentFirstTracks = Array(([first] + recentFirstTracks).prefix(max(0, config.rememberedFirstTracks)))
        var budget = max(0, config.rememberedTrackLimit)
        for group in ([delivered] + recentSessions).prefix(max(0, config.rememberedSessions)) where budget > 0 && !group.isEmpty {
            let kept = Array(group.prefix(budget))
            memory.recentSessions.append(kept)
            budget -= kept.count
        }
        return memory
    }
}

// MARK: - 会话

/// "猜你喜欢"无限流的挑歌会话：App 往候选池里补候选（资料库 + 曲库），要下一首时调 ``next(using:)``，
/// 一首歌放完或被跳过时调 ``recordEnd(_:playedSeconds:skipped:)``。反馈只影响本次会话；跨会话只经 ``PersonalStreamMemory``。
///
/// - 去重：按 ``TrackRef/match(_:)``；进过候选池的（仍在池中或已选出的）不再加入。
/// - 调整后分数 = baseScore × 艺人系数 × 流派系数（各流派系数之积）；baseScore 为负时改为除以系数，降权总让分数变低。
/// - 选歌，依次收窄可选候选（每一步收窄后为空就不收窄这一步）：
///   1. 排除最近 ``PersonalStreamConfig/artistCooldown`` 首里的艺人；
///   2. 第 ``PersonalStreamConfig/catalogStartPick`` 首之前只留资料库候选；
///   3. 前 ``PersonalStreamConfig/freshPicks`` 首里已选够 ``PersonalStreamConfig/maxRepeatsFromLastSession`` 首上一次会话的歌后，
///      不再留上一次会话的歌；
///   4. 偏好前段：两个来源各自按调整后分数降序排（同分按加入顺序），名次 ÷ 该来源首数为相对名次，合并后按相对名次升序
///      （相同时资料库在前）取前 max(topK, ⌈topFraction × 首数⌉) 首——两个来源在前段里的首数与各自的可选首数成正比，
///      曲库分数普遍偏低也进得了前段；
///   5. 第一首（可选候选不少于 ``PersonalStreamConfig/varietyMinimumCandidates`` 首时）不选记忆里最近几次会话的第一首。
/// - 抽样（与分数的绝对大小无关）：前段里每个来源各自把调整后分数线性归一到 0…1（全同分时都为 1），权重 ∝ exp(归一后分数 / 温度)，
///   再缩放到每个来源的权重之和等于它在前段里的首数；前 freshPicks 首再乘记忆降权系数（``PersonalStreamConfig/recentDeliveryWeights``）。
/// - 反馈：快速跳过 → 该艺人 × quickSkipArtistFactor、该曲各流派 × quickSkipGenreFactor；播完 → 该艺人 × completedArtistFactor；
///   都限制在 minimumFactor...maximumFactor。艺人、流派按 ``PreferenceProfile/nameKey(_:)`` 归并，艺人名为空的不冷却、不调系数。
/// - 情境会话（建会话时传 ``PersonalStreamScene``，F4a 情境优先；不传时以上规则完全不变）：候选加入时按
///   ``WeatherSceneRelevance`` 分级，第 1、2 步换成按相关度分层（曲库从第一首起就能选）：
///   - 第一首与配额要的那些首（前 ``WeatherSceneStreamConfig/quotaMinimumRelated`` 首都要，之后保证每连续
///     ``WeatherSceneStreamConfig/quotaWindow`` 首里至少 quotaMinimumRelated 首强 / 中）依次从 强 → 中 → 无 里挑：
///     某层的候选全选完或艺人都在冷却中才用下一层；其余各首从 强 / 中 / 无 合起来的一层里按偏好挑。
///   - 负只在非负的一首不剩时才选。每一组层先找不在冷却中的，都在冷却中才照选（同第 1 步让步）。
///   - 第一首在选中的那一层里先挑资料库的，没有才挑曲库的。层内照常走第 3–5 步与抽样（跳过降权、记忆降权都在）。
///
/// 值类型；不依赖字典 / 集合的遍历顺序，同样的输入、记忆配同一种子的 ``SeededRandomNumberGenerator`` 总是选出同样的序列。
public struct PersonalStreamSession: Sendable {
    /// 建会话时的画像（App 把曲库候选转成 ``PersonalStreamCandidate`` 时用）。
    public let profile: PreferenceProfile
    public let config: PersonalStreamConfig
    /// 建会话时的跨会话记忆（``updatedMemory`` 以它为底）。
    public let memory: PersonalStreamMemory
    /// 情境连续播放的情境（情境优先）；"猜你喜欢"为 nil。
    public let scene: PersonalStreamScene?

    /// 候选池，按加入顺序。
    private var pool: [Entry] = []
    /// 已选出的，按选出顺序。
    private var picked: [Entry] = []
    /// 进过候选池的所有引用（含已选出的）；只增不减。
    private var seen = TrackRefLookup<Bool>()
    /// 记忆里交出过的歌 → 最近交出它的是最近第几次会话（0 为上一次）。
    private let deliveredAges: TrackRefLookup<Int>
    /// 记忆里最近几次会话的第一首。
    private let recentFirsts: TrackRefLookup<Bool>
    /// 本会话的艺人 / 流派系数，键为 nameKey；没有记录即 1。
    private var artistFactors: [String: Double] = [:]
    private var genreFactors: [String: Double] = [:]
    private let ignoredGenreKeys: Set<String>

    public init(
        profile: PreferenceProfile, config: PersonalStreamConfig = PersonalStreamConfig(),
        memory: PersonalStreamMemory = PersonalStreamMemory(), scene: PersonalStreamScene? = nil
    ) {
        self.profile = profile
        self.config = config
        self.memory = memory
        self.scene = scene
        ignoredGenreKeys = Set(config.ignoredGenreNames.map(PreferenceProfile.nameKey))
        var ages = TrackRefLookup<Int>()
        for (age, group) in memory.recentSessions.prefix(max(0, config.rememberedSessions)).enumerated() {
            for ref in group { ages.insert(ref, value: age) }
        }
        deliveredAges = ages
        var firsts = TrackRefLookup<Bool>()
        for ref in memory.recentFirstTracks.prefix(max(0, config.rememberedFirstTracks)) { firsts.insert(ref, value: true) }
        recentFirsts = firsts
    }

    /// 已选出的曲目，按选出顺序（即本次会话交出的歌）。
    public var history: [TrackRef] { picked.map(\.candidate.track.ref) }
    /// 本次会话的第一首；还没选出时为 `nil`。
    public var firstTrack: TrackRef? { picked.first?.candidate.track.ref }
    /// 建会话时的记忆并入本次会话已交出的歌（``history``）后的记忆，供 App 存回本机。总以建会话时的记忆为底，
    /// 交出几首后保存、之后再保存都只覆盖本次会话那一组；还没交出时等于 ``memory``。
    public var updatedMemory: PersonalStreamMemory { memory.recording(history, config: config) }
    /// 候选池里还剩几首。
    public var remainingCount: Int { pool.count }
    /// 剩余候选少于 ``PersonalStreamConfig/refillThreshold``，该补候选了。
    public var needsMoreCandidates: Bool { pool.count < config.refillThreshold }

    /// 加入候选；与进过候选池的（仍在池中或已选出的）或本批前面的是同一首歌（`match` 为 `.same`）的不加入。
    /// - Returns: 实际加入的首数（为 0 说明这批全是重复的）。
    @discardableResult
    public mutating func addCandidates(_ candidates: [PersonalStreamCandidate]) -> Int {
        var added = 0
        for candidate in candidates where seen.value(matching: candidate.track.ref) == nil {
            let ref = candidate.track.ref
            seen.insert(ref, value: true)
            var entry = Entry(candidate, ignoredGenreKeys: ignoredGenreKeys)
            entry.memoryAge = deliveredAges.value(matching: ref)
            entry.wasRecentFirst = recentFirsts.value(matching: ref) != nil
            entry.relevance = scene?.relevance(of: candidate)
            pool.append(entry)
            added += 1
        }
        return added
    }

    /// 选下一首（规则见类型说明）：移出候选池并记入 ``history``；池空时返回 `nil`。
    public mutating func next<G: RandomNumberGenerator>(using generator: inout G) -> PersonalStreamCandidate? {
        guard !pool.isEmpty else { return nil }
        let pick = picked.count + 1
        let fresh = pick <= config.freshPicks
        let cooling = coolingArtistKeys()
        var eligible: [Int]
        if let scene {
            eligible = sceneEligible(scene.config, cooling: cooling)
            if pick == 1 { eligible = Self.narrowed(eligible) { pool[$0].candidate.source == .library } }
        } else {
            eligible = Self.narrowed(Array(pool.indices)) { !cooling.contains(pool[$0].artistKey) }
            if pick < config.catalogStartPick {
                eligible = Self.narrowed(eligible) { pool[$0].candidate.source == .library }
            }
        }
        if fresh, picked.filter({ $0.memoryAge == 0 }).count >= config.maxRepeatsFromLastSession {
            eligible = Self.narrowed(eligible) { pool[$0].memoryAge != 0 }
        }
        var segment = preferenceSegment(eligible)
        if pick == 1, eligible.count >= config.varietyMinimumCandidates {
            segment = Self.narrowed(segment) { !pool[$0.index].wasRecentFirst }
        }
        let chosen = pool.remove(at: sample(segment, demoting: fresh, using: &generator))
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

    /// 某个候选在本会话当前的调整后分数（排名与抽样所用的分数）。
    public func adjustedScore(of candidate: PersonalStreamCandidate) -> Double {
        adjustedScore(Entry(candidate, ignoredGenreKeys: ignoredGenreKeys))
    }

    /// 候选在本会话情境下的相关度；不是情境会话时为 nil。
    public func relevance(of candidate: PersonalStreamCandidate) -> WeatherSceneRelevance? {
        scene?.relevance(of: candidate)
    }

    /// 候选池里某个相关度（`source` 不为 nil 时再限定来源）还剩几首；不是情境会话时为 0。
    /// App 可据此决定情境会话的第一首要不要等曲库（资料库里没有强相关的时候）。
    public func remainingCount(of relevance: WeatherSceneRelevance, source: PersonalStreamCandidate.Source? = nil) -> Int {
        pool.filter { $0.relevance == relevance && (source == nil || $0.candidate.source == source) }.count
    }
}

extension PersonalStreamSession {
    /// 候选与预先算好的艺人键（艺人名为空时为空串）、流派键（去重，去掉空的与笼统流派）、记忆里的情况。
    fileprivate struct Entry: Sendable {
        let candidate: PersonalStreamCandidate
        let artistKey: String
        let genreKeys: [String]
        /// 记忆里最近交出它的是最近第几次会话（0 为上一次）；没交出过为 nil。
        var memoryAge: Int?
        /// 是否为记忆里最近几次会话的第一首。
        var wasRecentFirst = false
        /// 情境会话里的相关度；不是情境会话时为 nil。
        var relevance: WeatherSceneRelevance?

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

    /// 前段里的一首：候选池下标、调整后分数、来源。
    fileprivate struct Ranked {
        let index: Int
        let score: Double
        let source: PersonalStreamCandidate.Source
    }

    /// 只留满足条件的；一个也不剩时原样返回（每条规则都在别无候选时让步）。
    fileprivate static func narrowed<T>(_ items: [T], _ keep: (T) -> Bool) -> [T] {
        let kept = items.filter(keep)
        return kept.isEmpty ? items : kept
    }

    /// 最近 artistCooldown 首选出的艺人键（不含空串）。
    fileprivate func coolingArtistKeys() -> Set<String> {
        guard config.artistCooldown > 0 else { return [] }
        return Set(picked.suffix(config.artistCooldown).map(\.artistKey).filter { !$0.isEmpty })
    }

    /// 情境会话这一首的可选候选（见类型说明"情境会话"），池非空时结果非空。配额要这一首强 / 中时按 强 → 中 → 无 分层，
    /// 否则 强、中、无 合为一层；负单独一组排在最后。每组先依次找各层不在冷却中的，没有再取第一个非空的层。
    fileprivate func sceneEligible(_ sceneConfig: WeatherSceneStreamConfig, cooling: Set<String>) -> [Int] {
        func members(_ levels: Set<WeatherSceneRelevance>) -> [Int] {
            pool.indices.filter { levels.contains(pool[$0].relevance ?? .neutral) }
        }
        let preferred = sceneSlotIsFree(sceneConfig)
            ? [members([.strong, .medium, .neutral])]
            : [members([.strong]), members([.medium]), members([.neutral])]
        for tiers in [preferred, [members([.negative])]] {
            for tier in tiers {
                let open = tier.filter { !cooling.contains(pool[$0].artistKey) }
                if !open.isEmpty { return open }
            }
            if let tier = tiers.first(where: { !$0.isEmpty }) { return tier }
        }
        return Array(pool.indices)
    }

    /// 配额是否允许这一首不论相关度（只排除负）：第一首与前 quotaMinimumRelated 首总要按相关度挑；之后最近
    /// quotaWindow − 1 首里不是强 / 中的少于 quotaWindow − quotaMinimumRelated 首时允许，于是任意连续 quotaWindow 首里
    /// 不是强 / 中的不超过 quotaWindow − quotaMinimumRelated 首（强 / 中已经没有时除外）。不设配额时第二首起都允许。
    fileprivate func sceneSlotIsFree(_ sceneConfig: WeatherSceneStreamConfig) -> Bool {
        guard !picked.isEmpty else { return false }
        let window = sceneConfig.quotaWindow
        let minimum = min(sceneConfig.quotaMinimumRelated, window)
        guard window > 0, minimum > 0 else { return true }
        guard picked.count >= minimum else { return false }
        let misses = picked.suffix(window - 1).filter { !($0.relevance?.isSceneRelated ?? false) }.count
        return misses < window - minimum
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

    /// 偏好前段（见类型说明第 4 步），按合并后的排名排好；`eligible` 非空时结果非空。
    fileprivate func preferenceSegment(_ eligible: [Int]) -> [Ranked] {
        var merged: [(ranked: Ranked, relativeRank: Double)] = []
        for source in PersonalStreamCandidate.Source.allCases {
            let members = eligible
                .filter { pool[$0].candidate.source == source }
                .map { Ranked(index: $0, score: adjustedScore(pool[$0]), source: source) }
                .sorted { $0.score != $1.score ? $0.score > $1.score : $0.index < $1.index }
            for (position, member) in members.enumerated() {
                merged.append((member, Double(position) / Double(members.count)))
            }
        }
        merged.sort { a, b in
            if a.relativeRank != b.relativeRank { return a.relativeRank < b.relativeRank }
            if a.ranked.source != b.ranked.source { return a.ranked.source == .library }
            return a.ranked.index < b.ranked.index
        }
        // 减一点再向上取整：比例 × 首数恰为整数时不因浮点误差多算一名。
        let byFraction = Int((config.topFraction * Double(merged.count) - 1e-9).rounded(.up))
        return merged.prefix(max(1, config.topK, byFraction)).map(\.ranked)
    }

    /// 在前段里抽一首（见类型说明"抽样"），返回候选池下标。只有一首或温度不大于 0 时取排名最前的。
    fileprivate func sample<G: RandomNumberGenerator>(
        _ segment: [Ranked], demoting: Bool, using generator: inout G
    ) -> Int {
        guard segment.count > 1, config.temperature > 0 else { return segment[0].index }
        var weights = [Double](repeating: 0, count: segment.count)
        for source in PersonalStreamCandidate.Source.allCases {
            let members = segment.indices.filter { segment[$0].source == source }
            let scores = members.map { segment[$0].score }
            guard let low = scores.min(), let high = scores.max() else { continue }
            // exp((u − 1) / 温度) ∈ (0, 1]：最高分为 1，总和不为 0，也不会溢出。
            let raw = scores.map { score in
                exp(((high > low ? (score - low) / (high - low) : 1) - 1) / config.temperature)
            }
            let scale = Double(members.count) / raw.reduce(0, +)
            for (offset, weight) in zip(members, raw) {
                weights[offset] = weight * scale * (demoting ? demotion(pool[segment[offset].index]) : 1)
            }
        }
        return segment[Self.weightedOffset(weights, using: &generator)].index
    }

    /// 记忆降权系数：记忆里最近第 n 次会话交出过的取 recentDeliveryWeights[n]（不小于 0），其余为 1。
    fileprivate func demotion(_ entry: Entry) -> Double {
        guard let age = entry.memoryAge, age < config.recentDeliveryWeights.count else { return 1 }
        return max(0, config.recentDeliveryWeights[age])
    }

    /// 按权重抽一个下标；总权重不大于 0 时取 0。
    fileprivate static func weightedOffset<G: RandomNumberGenerator>(_ weights: [Double], using generator: inout G) -> Int {
        let total = weights.reduce(0, +)
        guard total > 0 else { return 0 }
        let target = generator.nextUnit() * total
        var cumulative = 0.0
        for (offset, weight) in weights.enumerated() {
            cumulative += weight
            if target < cumulative { return offset }
        }
        return weights.lastIndex { $0 > 0 } ?? 0
    }
}

// MARK: - 按"同一首歌"查找

/// 按 ``TrackRef/match(_:)`` 为 `.same` 查找的引用表：`.same` 必有一种 ID 的键相同（``DailyMixComposer/idKeys(_:)``），
/// 按键找即可。会话内去重、跨会话记忆、情境播放次数（``WeatherScenePlayCounts``）用同一套判断。
struct TrackRefLookup<Value: Sendable>: Sendable {
    private var refs: [TrackRef] = []
    private var values: [Value] = []
    private var index: [String: [Int]] = [:]

    mutating func insert(_ ref: TrackRef, value: Value) {
        for key in DailyMixComposer.idKeys(ref) { index[key, default: []].append(refs.count) }
        refs.append(ref)
        values.append(value)
    }

    /// 最早插入的、与 `ref` 是同一首歌的那一条的值；没有时为 `nil`。
    func value(matching ref: TrackRef) -> Value? {
        var earliest: Int?
        for key in DailyMixComposer.idKeys(ref) {
            guard let found = index[key]?.first(where: { refs[$0].match(ref) == .same }) else { continue }
            earliest = min(earliest ?? found, found)
        }
        return earliest.map { values[$0] }
    }

    /// 与 `ref` 是同一首歌的所有条目的值，按插入顺序（同一首歌因 ID 种类不同而分开记下时会有多条）。
    func values(matching ref: TrackRef) -> [Value] {
        var positions = Set<Int>()
        for key in DailyMixComposer.idKeys(ref) {
            for position in index[key] ?? [] where refs[position].match(ref) == .same { positions.insert(position) }
        }
        return positions.sorted().map { values[$0] }
    }
}
