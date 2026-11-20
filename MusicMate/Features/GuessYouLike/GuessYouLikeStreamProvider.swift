import Foundation
import MusicMateCore

// MARK: - 提供者

/// “猜你喜欢”无限流与天气情境连续播放的挑歌提供者（`PlayerCoordinator.play(stream:)`，正在播放页显示“正在播放：猜你喜欢”
/// 或“正在播放：雨天”等）。两者是同一份代码：`scene` 为 nil 即“猜你喜欢”，带上情境即情境连续播放（PRD FR-WX-04）。
///
/// - 第一次要歌：收集偏好信号 → 主线程外建画像（整个资料库的信号）、在能直接播放的资料库歌曲里排“猜你喜欢”（最多 300 首；
///   资料库条目只按 libraryId 精确取，可播性与界面同一判断）→ 放进 `PersonalStreamSession`，不等曲库就交出第一首；
///   资料库里没有可推荐的才等第一批曲库结果。
/// - 曲库补充（已确认未订阅时完全不发请求）：第 0 轮（每日推荐的查询规划）在交出第一首的同时在后台开始；之后每当候选不足
///   （`needsMoreCandidates`）再补一轮，查询逐轮扩大（`GuessYouLikeStreamPlanner`）；同一时间只跑一轮；连续两轮一首也没补到
///   就不再补，候选用完后返回 nil（播放器提示没有更多）。只加入能直接播放的歌，曲库条目用查询时取到的 `TrackItem`。
/// - 交出前再按当时的可播性检查一次（例如中途确认未订阅后，池里的曲库歌曲不再交出）。
/// - 跨会话记忆（PRD FR-REC-05，`GuessYouLikeMemoryStore`）：建会话时读一次传给 `PersonalStreamSession`（第一首避开最近 5 次的
///   第一首，前 10 首避开最近交出过的歌）；每交出一首（`nextTrack()` 返回的，不含抽到却因不可播放丢掉的）就把本次已交出的歌
///   并入建会话时的记忆存回本机。本次保存过、文件却不见了（中途清除了收听日志），之前的记忆与本次已交出的都不再记。
///   情境连续播放每个情境各用一份（`GuessYouLikeMemoryStore.Scope`），与“猜你喜欢”的互不影响。
/// - 情境（`scene` 不为 nil）：资料库与曲库候选的分数按候选自己的流派名加情境偏置（`sceneWeather`：
///   `WeatherMappingConfig.sceneStream` 上限 ±40%，带上用户在这个情境下的习惯，记录不少于 30 条时以习惯为主）后再进会话；每一轮曲库补充（含第 0 轮）加上还没搜过的情境搜索词
///   （`GuessYouLikeStreamPlanner`）；标题为情境名，没有更多时提示 `PlayerError.sceneStreamExhausted`，队列页说明带上天气情境。
///   情境优先（F4b）：会话带上 `PersonalStreamScene`（同一份 `sceneWeather`，加上收听日志里这个情境下每首歌没跳过的播放次数；
///   复用建画像与习惯的同一份记录，日志关着时为空），由 Core 按强 / 中 / 无 / 负分级挑：任意连续 4 首至少 3 首强 / 中、强优先，
///   其余给不是负相关的喜好歌，第 1 首起就可以用曲库歌；情境搜索词搜来的曲库候选带 `sceneSearchTerm`（算强相关）。
///   资料库候选里没有强相关时，第一首先等第 0 轮曲库补充（含情境搜索词）进池，最多 `sceneFirstTrackWait`（默认 5 秒）；
///   超时、请求失败或已确认未订阅（不发请求）时照常先出资料库的歌。
/// - 推荐参考天气（PRD FR-WX-02，只在 `scene` 为 nil 即“猜你喜欢”时）：会话开始时读一次 `Sources.recommendationScene`
///   （App 里为 `WeatherStore.recommendationScene`；关掉“推荐参考天气”或没有天气时为 nil，结果与 1.3 完全相同），整个会话
///   固定用这个情境：候选分数经 `RecommendationWeather` 按流派调整（上限 ±20%），受天气影响较大的理由换成“适合雨天 · 原理由”
///   （正在播放页不显示理由，只存在候选上），第 0 轮曲库补充只多 1 个天气搜索词。情境连续播放是用户自己选的情境，不读这个开关。
/// - 反馈：一首结束时 `recordEnd`，只有 `.skipped` 算跳过；`.stopped`（按“上一首”离开、改播别的）不记录，免得被当成播完给该艺人升权；
///   快速跳过让该艺人 / 流派降权，播完小幅升权，只影响本次会话。
/// - 日志只记事件与数量，不记歌名（天气只记是否参考与情境 rawValue）。
@MainActor
final class GuessYouLikeStreamProvider: PlaybackStreamProvider {
    /// 各项输入（注入，便于单测）。
    struct Sources {
        var collect: @MainActor () async -> PreferenceSignals
        var isConfirmedNotSubscribed: @MainActor () -> Bool
        /// 资料库快照里同一个资料库条目（App 里只按 libraryId 精确取，`LibrarySnapshot.libraryItem(for:)`）；找不到为 nil。
        var libraryItem: @MainActor (TrackRef) -> TrackItem?
        /// 与界面相同的可播性判断（App 里为 `PlayerCoordinator.playability(of:)`）；只交出 `.playable` 的歌。
        var playability: @MainActor (TrackItem) -> Playability
        /// 在曲库执行查询（App 里为 `DailyMixQueryRunner`：并发 4、单条超时）。
        var runQueries: @MainActor ([DailyMixQuery]) async -> DailyMixFetchResult
        /// 推荐参考天气（PRD FR-WX-02）：当前天气情境（App 里为 `WeatherStore.recommendationScene`：关掉“推荐参考天气”或
        /// 没有天气时为 nil）。只有“猜你喜欢”在会话开始时读一次；情境连续播放不读。
        var recommendationScene: @MainActor () -> WeatherScene? = { nil }
    }

    /// “猜你喜欢”排几首资料库候选。
    nonisolated static let libraryCandidateLimit = 300
    /// 连续这么多轮一首也没补到就不再补。
    nonisolated static let maxEmptyRounds = 2
    /// 情境连续播放：资料库候选里没有强相关时，第一首最多等第 0 轮曲库补充这么久（超时先出资料库的歌，这一轮照常在后台跑完）。
    nonisolated static let defaultSceneFirstTrackWait: Duration = .seconds(5)

    /// 天气情境；nil 为“猜你喜欢”。
    let scene: WeatherScene?
    /// “猜你喜欢”或情境名（`WeatherScene.displayName`，如“雨天”）。
    let title: String

    /// 没有更多时的提示：情境连续播放为“暂时没有更多适合这个情境的歌”，“猜你喜欢”为“暂时没有更多可推荐的歌”。
    var exhaustedError: PlayerError { scene == nil ? .streamExhausted : .sceneStreamExhausted }

    /// 队列页的说明：情境连续播放带上天气情境；“猜你喜欢”用通用说法（nil）。
    var queueNote: String? {
        scene == nil ? nil : String(localized: "\(title)会根据天气情境和你的喜好实时挑选下一首")
    }

    /// 队列页标题上方的小字：情境连续播放如实写“根据天气”（PRD 9A），“猜你喜欢”用默认的“个性化推荐”（nil）。
    var queueCaption: String? {
        scene == nil ? nil : String(localized: "根据天气")
    }

    private let sources: Sources
    private let config: PersonalStreamConfig
    private let log: AppLog?
    private let now: @MainActor () -> Date
    /// 测试注入固定种子；nil 时用系统随机数。
    private var generator: SeededRandomNumberGenerator?

    private var preparation: Task<Void, Never>?
    private var session: PersonalStreamSession?
    /// 候选对应的 `TrackItem`（键为 `TrackRef.preferredKey`），资料库条目与曲库条目分开存。
    private var libraryTracks: [String: TrackItem] = [:]
    private var catalogTracks: [String: TrackItem] = [:]
    private var planner: GuessYouLikeStreamPlanner
    /// 进行中的一轮曲库补充（同一时间只有一轮）。
    private var refill: Task<Void, Never>?
    private var emptyRounds = 0
    /// 不再补充：已确认未订阅，或连续 maxEmptyRounds 轮没补到。
    private var catalogStopped = false
    /// 本会话里播完或听了 quickSkipSeconds 秒以上的艺人，最近的在前（扩大查询的种子）。
    private var sessionArtists: [String] = []
    /// 跨会话记忆的存取；nil 时不读不写（单测默认）。
    private let memoryStore: GuessYouLikeMemoryStore?
    /// 记忆的底：建会话时读到的记忆；会话中途记忆被清除后为空记忆。
    private var memoryBase = PersonalStreamMemory()
    /// 本次实际交出的歌（`nextTrack()` 返回的），按交出顺序；记忆被清除后从下一首重新记。
    private var delivered: [TrackRef] = []
    /// 本次会话已成功保存过记忆（之后文件不见了说明中途被清除）。
    private var hasSavedMemory = false
    /// 推荐参考天气：“猜你喜欢”会话开始时读到的情境（整个会话固定）；没有参考天气、情境连续播放为 nil。
    private(set) var weather: RecommendationWeather?
    /// 情境连续播放的情境偏置：该情境 + 用户在这个情境下的习惯，`WeatherMappingConfig.sceneStream`（上限 ±40%）；
    /// 会话开始收集信号后建；“猜你喜欢”为 nil。测试用。
    private(set) var sceneWeather: RecommendationWeather?
    /// 选这个情境的哪一个天气搜索词：测试的固定种子，否则每次会话随机。
    private let weatherTermVariant: UInt64
    /// 进了会话的候选（分数已含情境偏置或天气调整、理由已换上天气说法、情境搜索词搜来的带 `sceneSearchTerm`；
    /// 键为 `TrackRef.preferredKey`）。测试用。
    private(set) var preparedCandidates: [String: PersonalStreamCandidate] = [:]
    /// 情境连续播放第一首最多等第 0 轮曲库补充多久（`defaultSceneFirstTrackWait`，测试可缩短）。
    private let sceneFirstTrackWait: Duration
    /// 第一首要不要等曲库只在第一次 `nextTrack()` 时看一次。
    private var checkedFirstTrackWait = false
    /// 第一首在等第 0 轮补充时挂起的那次 `nextTrack()`：补充结束或超时先到的那个让它继续，只继续一次。
    private var firstTrackWait: CheckedContinuation<Void, Never>?
    /// 情境连续播放的第一首等过第 0 轮曲库补充（不论是否超时）。测试用。
    private(set) var firstTrackWaitedForCatalog = false

    init(
        sources: Sources,
        config: PersonalStreamConfig = PersonalStreamConfig(),
        scene: WeatherScene? = nil,
        memory: GuessYouLikeMemoryStore? = nil,
        seed: UInt64? = nil,
        sceneFirstTrackWait: Duration = GuessYouLikeStreamProvider.defaultSceneFirstTrackWait,
        log: AppLog? = nil,
        now: @escaping @MainActor () -> Date = { .now }
    ) {
        self.sources = sources
        self.config = config
        self.scene = scene
        title = scene?.displayName ?? String(localized: "猜你喜欢")
        memoryStore = memory
        generator = seed.map(SeededRandomNumberGenerator.init(seed:))
        weatherTermVariant = seed ?? UInt64.random(in: .min ... .max)
        self.sceneFirstTrackWait = sceneFirstTrackWait
        self.log = log
        self.now = now
        planner = GuessYouLikeStreamPlanner(
            ignoredGenreNames: config.ignoredGenreNames, sceneTerms: scene.map(WeatherMapping.searchTerms(for:)) ?? []
        )
    }

    /// App 用：信号来自 `env.signalsCollector`（收集时按当前数据仓库读好资料库快照），资料库条目从 `env.librarySnapshot` 精确取；
    /// `scene` 不为 nil 时为该情境的连续播放（跨会话记忆用该情境自己的一份）；推荐参考天气读 `env.weather.recommendationScene`。
    convenience init(environment: AppEnvironment, scene: WeatherScene? = nil) {
        let collector = environment.signalsCollector
        let snapshots = environment.librarySnapshot
        let auth = environment.auth
        let player = environment.player
        let weatherStore = environment.weather
        self.init(
            sources: Sources(
                collect: { await collector.collect() },
                isConfirmedNotSubscribed: { auth.isConfirmedNotSubscribed },
                libraryItem: { snapshots.snapshot?.libraryItem(for: $0) },
                playability: { player.playability(of: $0) },
                runQueries: { await DailyMixQueryRunner(repository: environment.repository).run($0) },
                recommendationScene: { weatherStore.recommendationScene }
            ),
            scene: scene,
            memory: GuessYouLikeMemoryStore(store: environment.store, log: environment.log, scope: .init(scene: scene)),
            log: environment.log
        )
    }

    /// 候选池里还剩几首（日志、测试用）。
    var remainingCount: Int { session?.remainingCount ?? 0 }

    /// 交给会话的情境（情境连续播放才有；“猜你喜欢”与会话还没建立时为 nil）。测试用。
    var sessionScene: PersonalStreamScene? { session?.scene }

    /// 等进行中的一轮补充完成（测试用）；没有在跑时立即返回。
    func waitForRefill() async {
        await refill?.value
    }

    // MARK: PlaybackStreamProvider

    func nextTrack() async -> TrackItem? {
        if preparation == nil { preparation = Task { await self.prepare() } }
        await preparation?.value
        await waitForSceneCatalogBeforeFirstTrack()
        while true {
            if let track = pickPlayable() {
                if session?.needsMoreCandidates == true { startRefill() }
                return track
            }
            // 候选池空了：有补充在跑就等它；还能补就开一轮（没有新查询时当场算一轮没补到）；都没有就到头了。
            if let running = refill {
                await running.value
            } else if canRefill {
                startRefill()
            } else {
                break
            }
        }
        log?.info(.music, "guessStream exhausted picked=\(session?.history.count ?? 0)")
        return nil
    }

    /// 挑歌时已记入会话历史，开始播放不需要额外处理。
    func trackDidStart(_ track: TrackItem) {}

    /// 本次会话里某位艺人的反馈系数（没有反馈时为 1；会话还没建立为 nil）。测试用。
    func sessionArtistFactor(for artistName: String) -> Double? {
        session?.artistFactor(for: artistName)
    }

    func trackDidEnd(_ track: TrackItem, playedSeconds: TimeInterval, reason: PlaybackStreamEndReason) {
        guard session != nil else { return }
        // `.stopped` 既不是播完也不是跳过：不记入会话反馈（`recordEnd(skipped: false)` 会按播完给该艺人升权）。
        if reason != .stopped {
            session?.recordEnd(track.ref, playedSeconds: playedSeconds, skipped: reason == .skipped)
        }
        if reason == .finished || playedSeconds >= config.quickSkipSeconds {
            let key = PreferenceProfile.nameKey(track.artistName)
            if !key.isEmpty {
                sessionArtists.removeAll { PreferenceProfile.nameKey($0) == key }
                sessionArtists.insert(track.artistName, at: 0)
            }
        }
        log?.info(.music, "guessStream end reason=\(reason) played=\(Int(playedSeconds)) remaining=\(remainingCount)")
    }

    // MARK: 准备与挑歌

    private func prepare() async {
        // 推荐参考天气（FR-WX-02）：只有“猜你喜欢”在会话开始时读一次当前情境，之后天气变了也不换；关掉开关或没有天气时
        // 为 nil，与 1.3 完全相同。情境连续播放是用户自己选的情境，不受这个开关影响。
        let recommendationScene = scene == nil ? sources.recommendationScene() : nil
        let signals = await sources.collect()
        // 情境从哪来（上面）与按情境建习惯分开：习惯用画像同一份收听记录与资料库（收听日志开启时才有记录），主线程外建；
        // 某情境的记录不少于 30 条时 Core 以习惯为主。情境连续播放用 `sceneStream`（±40%），推荐参考天气用默认（±20%）。
        // 情境优先（F4b）：交给会话的情境用同一份 `sceneWeather`（决定层内先后），播放次数来自同一份收听记录
        // （`signals.listeningEvents`，收听日志关着时为空，只按情境搜索词、歌名 / 专辑名、流派分级）。
        var streamScene: PersonalStreamScene?
        if let scene {
            let sceneWeather = await DailyMixPreparation.weather(for: scene, signals: signals, config: .sceneStream)
            self.sceneWeather = sceneWeather
            streamScene = PersonalStreamScene(
                weather: sceneWeather, playCounts: WeatherScenePlayCounts(scene: scene, events: signals.listeningEvents)
            )
        } else if let recommendationScene {
            let weather = await DailyMixPreparation.weather(for: recommendationScene, signals: signals)
            self.weather = weather
            planner = GuessYouLikeStreamPlanner(
                ignoredGenreNames: config.ignoredGenreNames, weatherQuery: weather.searchQuery(variant: weatherTermVariant)
            )
        }
        // 只在能直接播放的资料库条目里排（画像仍用整个资料库的信号）。
        let playable = signals.library.filter { track in
            sources.libraryItem(track.ref).map(isPlayable) ?? false
        }
        let prepared = await DailyMixPreparation.prepare(
            signals: signals, candidates: playable, now: now(), libraryLimit: Self.libraryCandidateLimit
        )
        // 记忆在建会话前一刻读（期间上一次会话可能刚存过）。
        memoryBase = memoryStore?.load() ?? PersonalStreamMemory()
        var session = PersonalStreamSession(
            profile: prepared.profile, config: config, memory: memoryBase, scene: streamScene
        )
        var candidates: [PersonalStreamCandidate] = []
        for item in prepared.local.items {
            guard let track = sources.libraryItem(item.track.ref), isPlayable(track) else { continue }
            libraryTracks[item.track.ref.preferredKey] = track
            let candidate = biased(.from(item))
            candidates.append(candidate)
            preparedCandidates[item.track.ref.preferredKey] = candidate
        }
        let added = session.addCandidates(candidates)
        self.session = session
        log?.info(
            .music,
            "guessStream prepared scene=\(scene?.rawValue ?? "none") weather=\(weather?.scene.rawValue ?? "none") "
                + "library=\(signals.library.count) playable=\(playable.count) candidates=\(added) "
                + "memoryFirsts=\(memoryBase.recentFirstTracks.count) memorySessions=\(memoryBase.recentSessions.count) "
                + "strong=\(session.remainingCount(of: .strong)) medium=\(session.remainingCount(of: .medium))"
        )
        // 第 0 轮在会话一开始就发、不等：资料库有候选时直接交出第一首，没有时 nextTrack 会等这一轮（情境连续播放资料库候选里
        // 没有强相关时也先等它，最多 sceneFirstTrackWait）；回来后曲库候选进入会话，由 Core 保证从第 catalogStartPick（3）首起
        // 才参与抽样（情境会话第 1 首起就可以）。
        startRefill()
    }

    /// 情境优先（F4b）的第一首：情境会话的资料库候选里没有强相关、第 0 轮曲库补充（含情境搜索词）还在跑时，先等它进池再挑，
    /// 让第一首就有机会是情境搜索词搜来的歌。最多等 `sceneFirstTrackWait`：补充结束（含网络失败、单条超时）或超时先到的为准，
    /// 超时后这一轮照常在后台跑完、进池。已确认未订阅（第 0 轮不发请求）、资料库里已有强相关、“猜你喜欢”都不等。只看一次。
    private func waitForSceneCatalogBeforeFirstTrack() async {
        guard !checkedFirstTrackWait else { return }
        checkedFirstTrackWait = true
        guard let session, session.scene != nil, session.history.isEmpty, let running = refill,
              session.remainingCount(of: .strong, source: .library) == 0
        else { return }
        firstTrackWaitedForCatalog = true
        let limit = sceneFirstTrackWait
        await withCheckedContinuation { continuation in
            firstTrackWait = continuation
            let timer = Task { @MainActor in
                do { try await Task.sleep(for: limit) } catch { return }
                self.resumeFirstTrackWait()
            }
            Task { @MainActor in
                await running.value
                timer.cancel()
                self.resumeFirstTrackWait()
            }
        }
        log?.info(
            .music,
            "guessStream sceneFirst waited timedOut=\(refill != nil) strong=\(self.session?.remainingCount(of: .strong) ?? 0)"
        )
    }

    private func resumeFirstTrackWait() {
        firstTrackWait?.resume()
        firstTrackWait = nil
    }

    /// 情境偏置或推荐参考天气：按候选自己的流派名（习惯够 30 条时还有艺人）调整分数。情境连续播放用 `sceneWeather`（上限 ±40%），
    /// `source` 是这个情境的搜索词（`isWeatherSearch`）时再填 `sceneSearchTerm`，会话把它算作强相关（流派搜歌等别的搜索词不算）；
    /// “猜你喜欢”参考天气时用 `RecommendationWeather`（±20%），受天气影响较大的理由换成“适合雨天 · 原理由”（`source` 为
    /// 天气搜索词时只写“适合雨天”），不填 `sceneSearchTerm`；两者都没有时原样返回。
    private func biased(_ candidate: PersonalStreamCandidate, source: DailyMixSource? = nil) -> PersonalStreamCandidate {
        var candidate = candidate
        if let sceneWeather {
            candidate.baseScore = sceneWeather.adjustedScore(candidate.baseScore, for: candidate.track)
            if let source, case let .searchTerm(term) = source, sceneWeather.isWeatherSearch(source) {
                candidate.sceneSearchTerm = term
            }
        } else if let weather {
            candidate.baseScore = weather.adjustedScore(candidate.baseScore, for: candidate.track)
            if let reason = weather.reason(for: candidate.track, source: source, baseReason: candidate.reason) {
                candidate.reason = reason
            }
        }
        return candidate
    }

    /// 抽到能播放的就交出（`nextTrack()` 随即返回它），并记入跨会话记忆；不可播放的丢掉，不记。
    private func pickPlayable() -> TrackItem? {
        while let candidate = drawCandidate() {
            let key = candidate.track.ref.preferredKey
            if let track = libraryTracks[key] ?? catalogTracks[key], isPlayable(track) {
                remember(candidate.track.ref)
                return track
            }
            log?.info(.music, "guessStream dropped unplayable remaining=\(remainingCount)")
        }
        return nil
    }

    /// 把本次实际交出的歌并入建会话时的记忆存回本机（总以那份记忆为底，每次只覆盖本次会话那一组）。
    /// 本次保存过、文件却不见了：期间清除了收听日志（记忆随之删除），之前的记忆与本次已交出的都不再记，从这一首重新记。
    private func remember(_ ref: TrackRef) {
        guard let memoryStore else { return }
        if hasSavedMemory, !memoryStore.isStored {
            memoryBase = PersonalStreamMemory()
            delivered = []
            log?.info(.music, "guessStream memory cleared during session")
        }
        delivered.append(ref)
        if memoryStore.save(memoryBase.recording(delivered, config: config)) { hasSavedMemory = true }
    }

    private func drawCandidate() -> PersonalStreamCandidate? {
        if generator != nil { return session?.next(using: &generator!) }
        return session?.next()
    }

    private func isPlayable(_ track: TrackItem) -> Bool {
        sources.playability(track) == .playable
    }

    // MARK: 曲库补充

    private var canRefill: Bool { session != nil && !catalogStopped }

    /// 开一轮曲库补充（已有一轮在跑时什么也不做）。已确认未订阅时不发请求并不再补充。
    private func startRefill() {
        guard refill == nil, canRefill, let session else { return }
        if sources.isConfirmedNotSubscribed() {
            catalogStopped = true
            log?.info(.music, "guessStream catalog off notSubscribed")
            return
        }
        let round = planner.plannedRounds
        let queries = planner.nextQueries(
            profile: session.profile, sessionArtists: sessionArtists, isDemoted: { session.artistFactor(for: $0) < 1 }
        )
        guard !queries.isEmpty else {
            log?.info(.music, "guessStream refill round=\(round) queries=0")
            finishRefill(added: 0, round: round)
            return
        }
        refill = Task {
            let fetched = await self.sources.runQueries(queries)
            let added = self.addCatalog(fetched)
            self.log?.info(
                .music,
                "guessStream refill round=\(round) queries=\(queries.count) ok=\(fetched.succeededCount) "
                    + "network=\(fetched.networkFailureCount) other=\(fetched.otherFailureCount) "
                    + "fetched=\(fetched.candidates.count) added=\(added) remaining=\(self.remainingCount)"
            )
            self.finishRefill(added: added, round: round)
        }
    }

    /// 加入能直接播放的曲库候选（与已进过候选池的同一首歌由会话去掉；先加情境偏置或天气调整），返回实际加入的首数。
    private func addCatalog(_ fetched: DailyMixFetchResult) -> Int {
        planner.noteDiscoveries(fetched.candidates)
        guard let profile = session?.profile else { return 0 }
        var added = 0
        for candidate in fetched.candidates {
            let key = candidate.track.ref.preferredKey
            guard let track = fetched.tracks[key], isPlayable(track) else { continue }
            let adjusted = biased(.from(candidate, profile: profile), source: candidate.source)
            if session?.addCandidates([adjusted]) == 1 {
                catalogTracks[key] = track
                preparedCandidates[key] = adjusted
                added += 1
            }
        }
        return added
    }

    private func finishRefill(added: Int, round: Int) {
        refill = nil
        emptyRounds = added > 0 ? 0 : emptyRounds + 1
        if emptyRounds >= Self.maxEmptyRounds {
            catalogStopped = true
            log?.info(.music, "guessStream catalog exhausted round=\(round)")
        }
    }
}

// MARK: - 曲库补充的逐轮扩大

/// “猜你喜欢”无限流的曲库查询规划：第 0 轮与每日推荐相同（`DailyMixPlanner.plan(profile:)`），之后每轮只发没发过的查询
/// （按“种类 + 艺人 / 词”去重，排行榜按 limit），逐轮扩大范围让候选续上。
///
/// 艺人顺序：本会话里播完或听了 30 秒以上的艺人（最近的在前）→ 画像偏好艺人（第 n 轮取前 5 + 5n 位）→ 识曲艺人 →
/// 前几轮相似艺人查询发现的艺人（先发现的在前，即沿相似艺人关系逐层向外）；本会话快速跳过而降过权的艺人不用。
/// 第 n 轮（n ≥ 1）：
/// 1. 相似艺人：按上面的顺序取 2 位没当过种子的，各取 min(2 + n, 8) 位相似艺人、每位 5 首热门歌；
/// 2. 艺人热门歌：再取 3 位没取过的，各 10 首；
/// 3. 流派搜歌：画像前 n + 1 个流派里第一个没搜过的（跳过“Music”这类笼统流派），曲库搜 15 首；
/// 4. 排行榜加大：前 min(25(n + 1), 100) 首（前几轮已有的由会话去重）。
///
/// 情境连续播放（`sceneTerms` 不为空）：每一轮（含第 0 轮）最后再加 `sceneTermsPerRound` 个还没发过的情境搜索词
/// （每个 `sceneSearchLimit` 首，与流派搜歌一起按“search:词”去重），用完就不再加。
///
/// 推荐参考天气（`weatherQuery` 不为 nil，只用于“猜你喜欢”）：只在第 0 轮最后多发这 1 个天气搜索词
/// （`RecommendationWeather.searchQuery`；用户自己搜过同一个词时不重复发），之后各轮不再加，不让天气盖过偏好。
///
/// 相似艺人关系在真实曲库里几乎走不完；某轮没有新查询时算一轮没补到（提供者连续两轮没补到就停）。
struct GuessYouLikeStreamPlanner {
    nonisolated static let similarSeedsPerRound = 2
    nonisolated static let maxSimilarArtists = 8
    nonisolated static let similarSongsLimit = 5
    nonisolated static let topArtistsPerRound = 3
    nonisolated static let artistTopSongsLimit = 10
    nonisolated static let genreSearchLimit = 15
    nonisolated static let chartsStep = 25
    /// 情境连续播放每轮加几个情境搜索词（每个情境 7 个：第 0、1 轮各 3 个，第 2 轮 1 个）。
    nonisolated static let sceneTermsPerRound = 3
    /// 每个情境搜索词在曲库搜几首。
    nonisolated static let sceneSearchLimit = 25

    /// 已规划的轮数（下一轮的轮次）。
    private(set) var plannedRounds = 0
    private var sentKeys: Set<String> = []
    private var discovered: [String] = []
    private var discoveredKeys: Set<String> = []
    private let ignoredGenreKeys: Set<String>
    /// 情境搜索词（`WeatherMapping.searchTerms(for:)`）；“猜你喜欢”为空。
    private let sceneTerms: [String]
    /// 推荐参考天气的天气搜索词（第 0 轮发出后清空）；没有参考天气为 nil。
    private var weatherQuery: DailyMixQuery?

    init(
        ignoredGenreNames: Set<String> = PersonalStreamConfig().ignoredGenreNames, sceneTerms: [String] = [],
        weatherQuery: DailyMixQuery? = nil
    ) {
        ignoredGenreKeys = Set(ignoredGenreNames.map(PreferenceProfile.nameKey))
        self.sceneTerms = sceneTerms
        self.weatherQuery = weatherQuery
    }

    /// 下一轮的查询；`isDemoted` 为 true 的艺人（本会话降过权）不用作种子、不取热门歌。
    mutating func nextQueries(
        profile: PreferenceProfile, sessionArtists: [String], isDemoted: (String) -> Bool
    ) -> [DailyMixQuery] {
        let round = plannedRounds
        plannedRounds += 1
        guard round > 0 else {
            let planned = DailyMixPlanner().plan(profile: profile)
            for query in planned { sentKeys.insert(Self.key(for: query)) }
            return planned + sceneQueries() + weatherQueries()
        }

        var queries: [DailyMixQuery] = []
        func add(_ kind: DailyMixQuery.Kind, limit: Int) -> Bool {
            let query = DailyMixQuery(kind: kind, limit: limit)
            guard sentKeys.insert(Self.key(for: query)).inserted else { return false }
            queries.append(query)
            return true
        }

        let names = sessionArtists + profile.topArtists(limit: 5 + 5 * round).map(\.name)
            + profile.recognizedArtists + discovered
        let artists = names
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !PreferenceProfile.nameKey($0).isEmpty && !isDemoted($0) }
        var seeds = 0
        for name in artists where seeds < Self.similarSeedsPerRound {
            let artistCount = min(2 + round, Self.maxSimilarArtists)
            if add(.similarArtists(seedArtistName: name, artistCount: artistCount), limit: Self.similarSongsLimit) {
                seeds += 1
            }
        }
        var tops = 0
        for name in artists where tops < Self.topArtistsPerRound {
            if add(.artistTopSongs(artistName: name), limit: Self.artistTopSongsLimit) { tops += 1 }
        }
        for genre in profile.topGenres(limit: round + 1)
        where !ignoredGenreKeys.contains(PreferenceProfile.nameKey(genre.name)) {
            if add(.searchTerm(term: genre.name), limit: Self.genreSearchLimit) { break }
        }
        _ = add(.charts, limit: min(Self.chartsStep * (round + 1), CatalogSongFetch.maxLimit))
        return queries + sceneQueries()
    }

    /// 情境搜索词里还没发过的前 `sceneTermsPerRound` 个（与流派搜歌共用去重，用完就不再加）。
    private mutating func sceneQueries() -> [DailyMixQuery] {
        var queries: [DailyMixQuery] = []
        for term in sceneTerms where queries.count < Self.sceneTermsPerRound {
            let query = DailyMixQuery(kind: .searchTerm(term: term), limit: Self.sceneSearchLimit)
            if sentKeys.insert(Self.key(for: query)).inserted { queries.append(query) }
        }
        return queries
    }

    /// 推荐参考天气只多 1 个天气搜索词：第 0 轮加一次（与已发的查询按“search:词”去重），之后不再加。
    private mutating func weatherQueries() -> [DailyMixQuery] {
        guard let query = weatherQuery else { return [] }
        weatherQuery = nil
        return sentKeys.insert(Self.key(for: query)).inserted ? [query] : []
    }

    /// 记下相似艺人查询发现的艺人（之后几轮的种子）。
    mutating func noteDiscoveries(_ candidates: [DailyMixCandidate]) {
        for candidate in candidates {
            guard case let .similarArtist(name, _) = candidate.source else { continue }
            if discoveredKeys.insert(PreferenceProfile.nameKey(name)).inserted { discovered.append(name) }
        }
    }

    /// 去重用的键：热门歌与识曲艺人是同一种请求；相似艺人只按种子；排行榜按 limit（加大后算新查询）。
    nonisolated static func key(for query: DailyMixQuery) -> String {
        switch query.kind {
        case let .artistTopSongs(name), let .recognizedArtist(name): "top:" + PreferenceProfile.nameKey(name)
        case let .similarArtists(seed, _): "similar:" + PreferenceProfile.nameKey(seed)
        case let .searchTerm(term): "search:" + PreferenceProfile.nameKey(term)
        case .appleMusicRecommendations: "recommendations"
        case .charts: "charts:\(query.limit)"
        }
    }
}

// MARK: - 开播入口

extension AppEnvironment {
    /// 开播“猜你喜欢”无限流（首页按钮、`-MMDemoScreen guessYouLikeStream` 调用）：每次新建提供者（新的挑歌会话）交给
    /// `player.play(stream:)`。需要等开播完成时 `await` 返回的 Task 的 `value`。
    @discardableResult
    func startGuessYouLikeStream() -> Task<Void, Never> {
        let provider = GuessYouLikeStreamProvider(environment: self)
        let player = player
        return Task { await player.play(stream: provider) }
    }

    /// 开播天气情境连续播放（首页天气卡片、“天气与音乐”页、`-MMDemoScreen weatherScene:<情境>` 调用）：同
    /// `startGuessYouLikeStream()`，提供者带上情境（标题为情境名、情境偏置与情境搜索词、该情境自己的跨会话记忆）；
    /// 按传入的情境挑歌，不看当前天气。
    @discardableResult
    func startWeatherSceneStream(_ scene: WeatherScene) -> Task<Void, Never> {
        let provider = GuessYouLikeStreamProvider(environment: self, scene: scene)
        let player = player
        return Task { await player.play(stream: provider) }
    }
}
