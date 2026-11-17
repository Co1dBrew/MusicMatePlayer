import Foundation
import MusicMateCore
import Observation

/// 每日推荐的一首：显示 / 播放用的 `TrackItem` + Core 的条目（来源、是否在资料库）。
nonisolated struct DailyRecommendationEntry: Sendable, Hashable, Identifiable {
    var track: TrackItem
    var item: DailyMixItem
    /// 换到了真正的曲目。模型只给出换到了、是这一首、且能直接播放的条目（总为 true）；为 false 的占位
    /// （`placeholder(for:)`，不可播放）只剩界面层的兼容处理与测试在用。
    var isResolved: Bool

    var id: String { item.id }
    /// 推荐理由（中文）：受天气影响较大时为“适合雨天 · 原理由”这类说法（`DailyMixItem.weatherReason`），否则为 `DailyMixSource.message`。
    var reason: String { item.reasonMessage }
}

/// 每日推荐的状态。已显示当天的内容时，重试 / 解析期间保留内容（`isWorking` 为 true），不回到 loading。
nonisolated enum DailyRecommendationsPhase: Sendable, Equatable {
    case idle
    /// 正在生成或从缓存恢复（文案 `DailyRecommendationsModel.loadingMessage`）。
    case loading
    /// 当天的推荐（非空）；`note` 为资料库兜底 / 冷启动的说明（`DailyMixNote.message`）。
    case loaded(entries: [DailyRecommendationEntry], day: String, note: DailyMixNote?)
    /// 没有可推荐的歌（资料库与曲库都没有候选）：一句中文说明。
    case unavailable(String)
    /// 读取资料库失败：中文原因（可重试）。
    case failed(String)
}

/// 生成每日推荐的两步纯计算（资料库可能上万首，放在主线程外）。
nonisolated struct DailyMixPreparation: Sendable {
    var profile: PreferenceProfile
    /// “猜你喜欢”的排序结果（资料库部分从中挑）。
    var local: GuessYouLikeResult
    var queries: [DailyMixQuery]

    /// 画像（整个资料库的信号）→ 在 `candidates`（默认整个资料库；生成时为能直接播放的那些）里排“猜你喜欢”
    /// （最多 `libraryLimit` 首）→ 查询规划。
    @concurrent
    static func prepare(
        signals: PreferenceSignals, candidates: [RuleTrack]? = nil, now: Date, libraryLimit: Int
    ) async -> DailyMixPreparation {
        let profile = PreferenceProfileBuilder().build(from: signals, now: now)
        let local = GuessYouLikeRanker().rank(
            profile: profile, library: candidates ?? signals.library, now: now, limit: libraryLimit
        )
        return DailyMixPreparation(profile: profile, local: local, queries: DailyMixPlanner().plan(profile: profile))
    }

    /// `weather`：推荐参考天气（候选分数按情境调整 ±20%、受影响较大的写“适合雨天”）；nil 时与 1.3 相同。
    /// `outlook`：当天天气（FR-WX-05）；与 `weather` 同一情境时写进 `DailyMix.weather`（页顶说明 `weatherHeadline`），否则不写。
    @concurrent
    static func compose(
        _ prepared: DailyMixPreparation, day: String, catalog: [DailyMixCandidate], previousDay: [TrackRef],
        catalogAllowed: Bool, note: DailyMixNote?, now: Date, targetCount: Int, weather: RecommendationWeather? = nil,
        outlook: DailyWeatherOutlook? = nil
    ) async -> DailyMix {
        DailyMixComposer().compose(
            day: day, local: prepared.local, catalog: catalog, profile: prepared.profile, previousDay: previousDay,
            catalogAllowed: catalogAllowed, note: note, now: now, targetCount: targetCount, weather: weather, outlook: outlook
        )
    }

    /// 推荐参考天气（FR-WX-02）：`scene`（情境从哪来由调用方决定）+ 用户自己在这个情境下的习惯（`WeatherHabitBuilder`，FR-WX-10；
    /// 记录不少于 `WeatherMappingConfig.habitMinimumRecords`（30）条时 Core 以习惯为主、对照表为辅，不足时只按对照表）。
    /// 收听记录与资料库用建画像的同一份信号：`signals.listeningEvents` 只在收听日志开启时才有（最近 365 天），门槛与画像一致。
    /// 资料库可能上万首，与 `prepare` 一样放在主线程外。
    @concurrent
    static func weather(
        for scene: WeatherScene, signals: PreferenceSignals, config: WeatherMappingConfig = .recommendation
    ) async -> RecommendationWeather {
        let habit = WeatherHabitBuilder.habit(for: scene, events: signals.listeningEvents, library: signals.library)
        return RecommendationWeather(scene: scene, habit: habit, config: config)
    }
}

/// 每日推荐：每天（公历日键）生成一次并缓存（`DailyRecommendationsCache`），当天再进入直接用缓存、不发曲库请求。
///
/// 生成：收集偏好信号 → 主线程外建画像、排“猜你喜欢”（最多 100 首，资料库部分从中挑）、规划查询 → 曲库执行查询
/// （`DailyMixQueryRunner`：并发 4、单条 10 秒超时；已确认未订阅时不发曲库请求）→ 合并（`DailyMixComposer`，
/// 排除前一天的歌）→ 存缓存（新的为 current，原来不是今天的 current 移为 previous）→ 换成 `TrackItem` 显示。
/// - note：确认未订阅 `.libraryOnlyNotSubscribed`；没有一条查询成功且有网络类失败 `.libraryOnlyOffline`
///   （也保存、显示，但当天下次 `load()` 会重新生成）；否则没有明确信号时 `.coldStart`。
/// - 只推荐能直接播放的歌：生成时资料库候选与曲库候选都先按界面同一可播性判断（`Sources.playability`，App 里即
///   `PlayerCoordinator.playability(of:)`）过滤再交给 composer（不够 30 首照常从剩下的补，候选不够就少于 30）。
/// - 显示：资料库条目只认同一个资料库条目（快照按 libraryId 精确取，取不到再只按 libraryId `resolveTracks`；不按 catalogId /
///   ISRC——iTunes Match 匹配上的上传歌曲可能带着另一首曲库歌的 catalogId），曲库条目用生成时取到的 `TrackItem`，冷启动时
///   一次 `resolveTracks`。换不到、不是这一首或不可播放的不显示（没有占位行）；解析请求失败（离线）时下次 `load()` 再试。
///   冷启动后能显示的少于 `minimumShownCount` 首时当天重新生成一次（同一进程只一次）。
/// - 生成在模型自己的 Task 里进行：页面消失不会打断（生成完照常缓存）；同一天进行中的 `load()` 会等它完成而不重复发起；
///   跨天或（调试）重新生成时取消旧的，generation 丢弃过期结果。
///
/// 界面：`.task(id: model.currentDayKey) { await model.load() }`，回前台（scenePhase 变为 active）时也调 `load()`；
/// 当天已显示完整内容时 `load()` 只读一次缓存文件，什么也不做。
@MainActor
@Observable
final class DailyRecommendationsModel {
    /// 各项输入（注入，便于单测）。
    struct Sources {
        var collect: @MainActor () async -> PreferenceSignals
        var repository: @MainActor () -> any MusicRepository
        var isConfirmedNotSubscribed: @MainActor () -> Bool
        /// 资料库快照里同一个资料库条目（App 里按 libraryId 精确取，见 `LibrarySnapshot.libraryItem(for:)`）；找不到（或快照还没读）为 nil。
        var libraryItem: @MainActor (TrackRef) -> TrackItem?
        /// 资料库读取失败的说明；没失败为 nil。
        var libraryFailure: @MainActor () -> String?
        /// 与界面相同的可播性判断（App 里为 `PlayerCoordinator.playability(of:)`）；只推荐、只显示 `.playable` 的歌。
        var playability: @MainActor (TrackItem) -> Playability = { $0.isPlayable ? .playable : .unavailable }
        /// 推荐参考天气（PRD FR-WX-02）：生成时的天气情境（App 里为 `WeatherStore.recommendationScene`：关掉“推荐参考天气”或
        /// 没有天气时为 nil，结果与 1.3 完全相同）。
        var recommendationScene: @MainActor () -> WeatherScene? = { nil }
        /// 当天天气用的逐小时预报（PRD FR-WX-05，App 里为 `WeatherStore.snapshot?.hourlyIncludingEarlierToday`：含今天已过去的几个小时）；没有天气为 nil。
        /// 只在 `recommendationScene` 不为 nil（开着“推荐参考天气”且有天气）时才读。
        var recommendationHourly: @MainActor () -> [WeatherHourlyForecast]? = { nil }
        /// 天气还没取到、值得等一会儿（App 里为 `isAwaitingWeather(state:settings:)`）：首次生成前最多等 `weatherWaitTimeout`。
        var isWeatherPending: @MainActor () -> Bool = { false }
        /// 取天气（App 里为 `WeatherStore.refresh()`：缓存新鲜时直接用、正在取时排在它后面）；等天气时调用。
        var refreshWeather: @MainActor () async -> Void = {}
    }

    /// 最近一次生成用的推荐参考天气（情境 + 用户在这个情境下的习惯；没有参考天气为 nil）。测试用。
    @ObservationIgnored private(set) var generatedWeather: RecommendationWeather?

    /// 首次生成前等天气的上限（FR-WX-05）：已设位置、天气还没取到时最多等这么久，超时按没有天气生成
    /// （天气回来后当天也不重新生成，仍是“每天一次”）。
    nonisolated static let weatherWaitTimeout: Duration = .seconds(3)

    /// 生成前要不要等天气：开着“推荐参考天气”、已设位置，天气还没取到（还没取过 idle 或正在取 loading）。
    /// 已有快照（含从磁盘缓存读出的）、没有位置、取不到（unavailable）都不等。
    static func isAwaitingWeather(state: WeatherState, settings: WeatherSettings) -> Bool {
        guard settings.recommendationUsesWeather, settings.location != .none else { return false }
        switch state {
        case .idle, .loading: return true
        case .available, .unavailable: return false
        }
    }

    /// 曲库查询清单：有天气时在规划好的查询后加 1 个天气搜索词（按日键选这个情境的哪一个，同一天总是同一个；用户自己搜过
    /// 同一个词时不加，见 `RecommendationWeather.searchQuery(forDay:excluding:)`）；没有天气时原样返回。
    nonisolated static func queries(planned: [DailyMixQuery], weather: RecommendationWeather?, day: String) -> [DailyMixQuery] {
        guard let query = weather?.searchQuery(forDay: day, excluding: planned) else { return planned }
        return planned + [query]
    }

    /// 每天推荐几首。
    nonisolated static let targetCount = 30
    /// “猜你喜欢”排几首给资料库部分挑。
    nonisolated static let libraryCandidateLimit = 100
    /// 冷启动从缓存恢复后能显示的少于这么多首（有条目换不到或不可播放）时，当天重新生成一次。
    nonisolated static let minimumShownCount = 20

    private(set) var phase: DailyRecommendationsPhase = .idle
    /// 正在生成或解析：已显示当天的内容时 phase 不变，界面可据此显示小的进度。
    private(set) var isWorking = false
    /// 正在显示的那份推荐的页顶天气说明（`DailyMix.weatherHeadline`）。
    private var shownWeatherHeadline: String?

    /// 页顶的天气说明（FR-WX-05），如“今天小雨转阴 · 多了些适合雨天的歌”：只在显示着当天推荐、且这份推荐参考了当天天气时有，
    /// 否则为 nil（不显示这一行，同 1.3）。来自缓存里的这份推荐，当天不随天气变化。
    var weatherHeadline: String? {
        guard case .loaded = phase else { return nil }
        return shownWeatherHeadline
    }

    @ObservationIgnored private let sources: Sources
    @ObservationIgnored private let store: JSONFileStore
    @ObservationIgnored private let log: AppLog?
    @ObservationIgnored private let queryTimeout: Duration
    @ObservationIgnored private let weatherWaitTimeout: Duration
    @ObservationIgnored private let now: @MainActor () -> Date
    @ObservationIgnored private let currentCalendar: @MainActor () -> Calendar
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var inFlight: InFlight?
    /// 正在显示的那份推荐；没有内容为 nil。
    @ObservationIgnored private var shown: Shown?
    /// 已换到的曲目（键为 `DailyMixItem.id`）：同一份推荐再显示时不再解析。
    @ObservationIgnored private var knownTracks: [String: TrackItem] = [:]
    /// 因冷启动能显示的太少而重新生成过的日键：同一进程里同一天只重新生成一次。
    @ObservationIgnored private var regeneratedDay: String?

    private struct InFlight {
        var day: String
        var generation: Int
        var task: Task<Void, Never>
    }

    private struct Shown {
        var day: String
        var itemIDs: [String]
        var note: DailyMixNote?
        var weather: DailyMixWeather?
        var isComplete: Bool

        func represents(_ mix: DailyMix) -> Bool {
            day == mix.day && note == mix.note && weather == mix.weather && itemIDs == mix.items.map(\.id)
        }
    }

    /// - Parameters:
    ///   - currentCalendar: 用户当前的日历（只取时区；日键总是公历，见 `dayKey(for:currentCalendar:)`）。
    ///   - weatherWaitTimeout: 首次生成前等天气的上限（默认 `weatherWaitTimeout`，单测缩短）。
    init(
        sources: Sources,
        store: JSONFileStore,
        log: AppLog? = nil,
        queryTimeout: Duration = DailyMixQueryRunner.defaultTimeout,
        weatherWaitTimeout: Duration = DailyRecommendationsModel.weatherWaitTimeout,
        now: @escaping @MainActor () -> Date = { .now },
        currentCalendar: @escaping @MainActor () -> Calendar = { .autoupdatingCurrent }
    ) {
        self.sources = sources
        self.store = store
        self.log = log
        self.queryTimeout = queryTimeout
        self.weatherWaitTimeout = weatherWaitTimeout
        self.now = now
        self.currentCalendar = currentCalendar
    }

    /// App 用：信号来自 `env.signalsCollector`（收集时按当前数据仓库读好资料库快照），曲目从 `env.librarySnapshot` 换回。
    convenience init(environment: AppEnvironment) {
        let collector = environment.signalsCollector
        let snapshots = environment.librarySnapshot
        let auth = environment.auth
        let weather = environment.weather
        self.init(
            sources: Sources(
                collect: { await collector.collect() },
                repository: { environment.repository },
                isConfirmedNotSubscribed: { auth.isConfirmedNotSubscribed },
                libraryItem: { snapshots.snapshot?.libraryItem(for: $0) },
                libraryFailure: { snapshots.failure?.errorDescription },
                playability: { environment.player.playability(of: $0) },
                recommendationScene: { weather.recommendationScene },
                recommendationHourly: { weather.snapshot?.hourlyIncludingEarlierToday },
                isWeatherPending: {
                    DailyRecommendationsModel.isAwaitingWeather(state: weather.state, settings: weather.settings)
                },
                refreshWeather: { await weather.refresh() }
            ),
            store: environment.store,
            log: environment.log
        )
    }

    // MARK: 读取

    /// 已加载的推荐；没有时为空。
    var entries: [DailyRecommendationEntry] {
        if case let .loaded(entries, _, _) = phase { entries } else { [] }
    }

    /// 已加载的推荐的说明；没有时为 nil。
    var note: DailyMixNote? {
        if case let .loaded(_, _, note) = phase { note } else { nil }
    }

    /// 现在的日键（公历 `yyyy-MM-dd`，当前时区）。界面拿它做 `.task(id:)`：跨天后重新求值即变，触发 `load()`。
    var currentDayKey: String {
        Self.dayKey(for: now(), currentCalendar: currentCalendar())
    }

    /// 日键总用公历、时区取 `currentCalendar` 的：用户把系统日历设成佛历 / 和历时 `Calendar.current` 的年份不同。
    nonisolated static func dayKey(for date: Date, currentCalendar: Calendar) -> String {
        DailyMixDay.key(for: date, calendar: dayCalendar(currentCalendar: currentCalendar))
    }

    /// 日键与当天天气（FR-WX-05，“当天”与几点）共用的日历：公历，时区取 `currentCalendar` 的。
    nonisolated static func dayCalendar(currentCalendar: Calendar) -> Calendar {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = currentCalendar.timeZone
        return gregorian
    }

    nonisolated static var loadingMessage: String {
        String(localized: "正在为你挑选今天的歌…")
    }

    nonisolated static var emptyMessage: String {
        String(localized: "资料库和曲库里暂时都没有可推荐的歌，稍后再试试。")
    }

    // MARK: 加载

    /// 进入页面、回前台、跨天时调用：当天的缓存可用就直接显示（不发曲库请求），否则生成。
    /// 当天已显示完整内容时什么也不做；同一天的生成正在进行时等它完成。
    func load() async {
        let date = now()
        let day = Self.dayKey(for: date, currentCalendar: currentCalendar())
        if let inFlight, inFlight.day == day {
            await inFlight.task.value
            return
        }
        let cache = readCache()
        if let mix = cache.usableMix(for: day), let shown, shown.represents(mix), shown.isComplete { return }
        await start(day: day, now: date, cache: cache, forceGenerate: false)
    }

    #if DEBUG_PANEL
    /// 调试用：忽略缓存重新生成今天的推荐（替换缓存里今天的那份，previous 不变）。
    func regenerate() async {
        let date = now()
        let day = Self.dayKey(for: date, currentCalendar: currentCalendar())
        await start(day: day, now: date, cache: readCache(), forceGenerate: true)
    }
    #endif

    private func start(day: String, now date: Date, cache: DailyRecommendationsCache, forceGenerate: Bool) async {
        inFlight?.task.cancel()
        generation += 1
        let current = generation
        if !isShowingContent(for: day) { phase = .loading }
        isWorking = true
        let task = Task {
            if !forceGenerate, let mix = cache.usableMix(for: day) {
                guard let resolved = await self.resolve(mix, generated: [:], generation: current) else { return }
                if self.shouldRegenerate(resolved, mix: mix, day: day) {
                    // 冷启动能显示的太少：先显示能显示的（一首也没有就保持 loading），当天重新生成一次。
                    self.regeneratedDay = day
                    self.log?.info(.music, "dailyMix regenerate shown=\(resolved.entries.count)/\(mix.items.count)")
                    if !resolved.entries.isEmpty { self.show(mix, resolved) }
                    await self.generate(day: day, now: date, cache: cache, generation: current)
                } else {
                    self.show(mix, resolved)
                }
            } else {
                await self.generate(day: day, now: date, cache: cache, generation: current)
            }
        }
        inFlight = InFlight(day: day, generation: current, task: task)
        await task.value
        if inFlight?.generation == current {
            inFlight = nil
            isWorking = false
        }
    }

    private func generate(day: String, now date: Date, cache: DailyRecommendationsCache, generation current: Int) async {
        // 已设位置但天气还没取到（还没取过或正在取）：与收集信号、建画像同时等天气，最多 `weatherWaitTimeout`（FR-WX-05），
        // 免得首次生成“抢跑”成没有天气的；已有快照（含磁盘缓存）不等。超时按没有天气生成。
        let weatherWait: Task<Void, Never>? = sources.isWeatherPending() ? Task { await self.waitForWeather() } : nil
        let signals = await sources.collect()
        guard current == generation else { return }
        if signals.library.isEmpty, let failure = sources.libraryFailure() {
            log?.error(.music, "dailyMix library unavailable")
            if !isShowingContent(for: day) {
                shown = nil
                phase = .failed(failure)
            }
            return
        }

        // 只把能直接播放的歌交给 composer（与界面同一判断：不可播放、需要订阅而已确认未订阅的都去掉）；画像仍用整个资料库。
        let playableLibrary = signals.library.filter { track in
            guard let item = sources.libraryItem(track.ref) else { return false }
            return isPlayable(item)
        }
        let prepared = await DailyMixPreparation.prepare(
            signals: signals, candidates: playableLibrary, now: date, libraryLimit: Self.libraryCandidateLimit
        )
        guard current == generation else { return }
        await weatherWait?.value
        guard current == generation else { return }

        // 推荐参考天气（FR-WX-02 / FR-WX-05）：生成时读一次（关掉“推荐参考天气”或没有天气为 nil，查询与合并都与 1.3 完全相同）。
        // 有逐小时预报时按当天 8–20 点归纳当天天气（`DailyWeatherOutlook`，“当天”用与日键相同的日历），情境用当天的，并把它交给
        // composer 写进这份推荐（页顶说明）；没有逐小时预报（或当天可用的不足 3 小时）时退回生成时的当前情境，不写说明。
        // 有天气时只多 1 个天气搜索词，资料库与曲库候选在 composer 里按情境调分（±20%）。当天已生成的不因天气变化重新生成。
        // 情境从哪来与按情境建习惯（`DailyMixPreparation.weather`：画像同一份收听记录与资料库）分开。
        let currentScene = sources.recommendationScene()
        let outlook = currentScene == nil ? nil : sources.recommendationHourly().flatMap { hourly in
            DailyWeatherOutlook.make(hourly: hourly, day: date, calendar: Self.dayCalendar(currentCalendar: currentCalendar()))
        }
        var weather: RecommendationWeather?
        if let scene = outlook?.scene ?? currentScene {
            weather = await DailyMixPreparation.weather(for: scene, signals: signals)
            guard current == generation else { return }
        }
        generatedWeather = weather
        let queries = Self.queries(planned: prepared.queries, weather: weather, day: day)
        let notSubscribed = sources.isConfirmedNotSubscribed()
        let fetched = notSubscribed
            ? DailyMixFetchResult.empty
            : await DailyMixQueryRunner(repository: sources.repository(), timeout: queryTimeout).run(queries)
        guard current == generation else { return }

        let note = Self.note(notSubscribed: notSubscribed, fetched: fetched, hasExplicitSignals: prepared.profile.hasExplicitSignals)
        let catalog = fetched.candidates.filter { candidate in
            guard let track = fetched.tracks[candidate.track.ref.preferredKey] else { return false }
            return isPlayable(track)
        }
        let mix = await DailyMixPreparation.compose(
            prepared, day: day, catalog: catalog, previousDay: cache.previousDayTracks(for: day),
            catalogAllowed: !notSubscribed && fetched.succeededCount > 0, note: note, now: date, targetCount: Self.targetCount,
            weather: weather, outlook: outlook
        )
        guard current == generation else { return }

        log?.info(
            .music,
            "dailyMix generated items=\(mix.items.count) queries=\(queries.count) weather=\(weather?.scene.rawValue ?? "none") "
                + "outlook=\(outlook == nil ? "none" : "day") headline=\(mix.weather != nil) "
                + "ok=\(fetched.succeededCount) "
                + "network=\(fetched.networkFailureCount) other=\(fetched.otherFailureCount) note=\(note?.rawValue ?? "none")"
        )
        // 空的不存：资料库加了歌、恢复联网后当天还能再生成。
        if !mix.items.isEmpty { save(mix) }
        await present(mix, generated: fetched.tracks, generation: current)
    }

    /// 确认未订阅 → 只用资料库；没有一条查询成功、且有网络类失败 → 离线兜底；否则没有明确信号 → 冷启动说明。
    nonisolated static func note(notSubscribed: Bool, fetched: DailyMixFetchResult, hasExplicitSignals: Bool) -> DailyMixNote? {
        if notSubscribed { return .libraryOnlyNotSubscribed }
        if fetched.succeededCount == 0, fetched.networkFailureCount > 0 { return .libraryOnlyOffline }
        return hasExplicitSignals ? nil : .coldStart
    }

    /// 冷启动解析的结果：能显示的条目（换到了、是这一首、可播放）与解析请求是否失败（离线等，下次 `load()` 再试）。
    private struct Resolved {
        var entries: [DailyRecommendationEntry]
        var resolveFailed: Bool
    }

    /// 生成完：换成 `TrackItem` 并显示（生成时已只留能直接播放的候选）。
    private func present(_ mix: DailyMix, generated: [String: TrackItem], generation current: Int) async {
        guard let resolved = await resolve(mix, generated: generated, generation: current) else { return }
        show(mix, resolved)
    }

    /// 把条目换成能直接播放的 `TrackItem`；换不到、换到的不是这一首（`isSameTrack`）或不可播放的都丢掉（不显示占位）。
    /// ref 带 libraryId 的（资料库条目）用快照里同一个资料库条目 / 已换到的，其余用生成时取到的 / 已换到的；
    /// 还缺的一次 `resolveTracks`（资料库条目只带 libraryId 去解析，见 `resolveRef(for:)`）。过期（generation 变了）为 nil。
    private func resolve(_ mix: DailyMix, generated: [String: TrackItem], generation current: Int) async -> Resolved? {
        var tracks: [TrackItem?] = mix.items.map { item in
            let found = item.track.libraryId != nil
                ? sources.libraryItem(item.track) ?? knownTracks[item.id]
                : generated[item.id] ?? knownTracks[item.id]
            return found.flatMap { Self.isSameTrack($0, as: item) ? $0 : nil }
        }
        let missing = tracks.indices.filter { tracks[$0] == nil }
        var resolveFailed = false
        if !missing.isEmpty {
            let refs = missing.map { Self.resolveRef(for: mix.items[$0]) }
            let resolved = try? await sources.repository().resolveTracks(refs)
            guard current == generation else { return nil }
            if let resolved, resolved.count == refs.count {
                for (offset, index) in missing.enumerated() {
                    tracks[index] = resolved[offset].flatMap { Self.isSameTrack($0, as: mix.items[index]) ? $0 : nil }
                }
            } else {
                resolveFailed = true
                log?.error(.music, "dailyMix resolve failed count=\(refs.count)")
            }
        }
        let entries = zip(mix.items, tracks).compactMap { item, track -> DailyRecommendationEntry? in
            guard let track, isPlayable(track) else { return nil }
            return DailyRecommendationEntry(track: track, item: item, isResolved: true)
        }
        if entries.count < mix.items.count {
            log?.info(.music, "dailyMix hidden=\(mix.items.count - entries.count)/\(mix.items.count) resolveFailed=\(resolveFailed)")
        }
        return Resolved(entries: entries, resolveFailed: resolveFailed)
    }

    private func show(_ mix: DailyMix, _ resolved: Resolved) {
        let entries = resolved.entries
        knownTracks = Dictionary(entries.map { ($0.id, $0.track) }, uniquingKeysWith: { first, _ in first })
        if entries.isEmpty {
            shown = nil
            shownWeatherHeadline = nil
            phase = .unavailable(Self.emptyMessage)
        } else {
            shown = Shown(
                day: mix.day, itemIDs: mix.items.map(\.id), note: mix.note, weather: mix.weather, isComplete: !resolved.resolveFailed
            )
            shownWeatherHeadline = mix.weatherHeadline
            phase = .loaded(entries: entries, day: mix.day, note: mix.note)
        }
    }

    /// 等天气（FR-WX-05）：`sources.refreshWeather()` 完成或过了 `weatherWaitTimeout` 就返回，先到为准。
    /// 超时不取消刷新（天气回来照常更新 `WeatherStore`），只是这次生成不再等它。
    private func waitForWeather() async {
        let first = FirstOutcome()
        Task {
            await self.sources.refreshWeather()
            first.settle(true)
        }
        let timeout = weatherWaitTimeout
        let timer = Task {
            try? await Task.sleep(for: timeout)
            first.settle(false)
        }
        let arrived = await first.value()
        timer.cancel()
        log?.info(.music, "dailyMix weather wait \(arrived ? "done" : "timeout")")
    }

    /// 冷启动后能显示的少于 `minimumShownCount` 首（有条目换不到或不可播放）时当天重新生成一次（同一进程同一天只一次）。
    /// 解析请求失败（离线）时先显示能显示的、下次 `load()` 再解析，一首都显示不了才重新生成。
    private func shouldRegenerate(_ resolved: Resolved, mix: DailyMix, day: String) -> Bool {
        let count = resolved.entries.count
        guard regeneratedDay != day, count < mix.items.count, count < Self.minimumShownCount else { return false }
        return !resolved.resolveFailed || count == 0
    }

    private func isPlayable(_ track: TrackItem) -> Bool {
        sources.playability(track) == .playable
    }

    /// 换到的曲目是不是条目本身那一首：ref 带 libraryId（资料库条目）的要同一个 libraryId——iTunes Match 匹配上的上传歌曲
    /// 可能带着另一首曲库歌的 catalogId / ISRC，按它们找会换成别的歌；其余（曲库条目）要同一 catalogId 或同一 ISRC。
    nonisolated static func isSameTrack(_ track: TrackItem, as item: DailyMixItem) -> Bool {
        let ref = item.track
        if let libraryId = ref.libraryId { return track.ref.libraryId == libraryId }
        if let catalogId = ref.catalogId, track.ref.catalogId == catalogId { return true }
        if let isrc = ref.isrc, track.ref.isrc == isrc { return true }
        return false
    }

    /// 解析用的 ref：资料库条目只带 libraryId（带着 catalogId / ISRC，仓库会解析成曲库里的另一首）。
    nonisolated static func resolveRef(for item: DailyMixItem) -> TrackRef {
        item.track.libraryId.flatMap { TrackRef(libraryId: $0) } ?? item.track
    }

    /// 换不到曲目时的占位：条目里的标题 / 艺人 / 专辑 / 时长，渐变占位封面，不可播放。
    nonisolated static func placeholder(for item: DailyMixItem) -> TrackItem {
        let ref = item.track
        let id = (item.isInLibrary ? ref.libraryId : ref.catalogId) ?? ref.catalogId ?? ref.libraryId ?? item.id
        return TrackItem(
            id: id, ref: ref, title: item.title, artistName: item.artistName, albumTitle: item.albumTitle,
            duration: item.duration, artwork: .placeholder(seed: item.id), isPlayable: false,
            source: item.isInLibrary ? .library : .catalog
        )
    }

    private func isShowingContent(for day: String) -> Bool {
        guard case .loaded = phase, let shown else { return false }
        return shown.day == day
    }

    // MARK: 缓存

    private func readCache() -> DailyRecommendationsCache {
        store.load(DailyRecommendationsCache.self, forKey: .dailyRecommendations) ?? DailyRecommendationsCache()
    }

    /// 存入时重读一次文件（另一个实例可能刚存过），按 `DailyRecommendationsCache.storing` 更新。
    private func save(_ mix: DailyMix) {
        do {
            try store.save(readCache().storing(mix), forKey: .dailyRecommendations, excludedFromBackup: true)
        } catch {
            log?.error(.music, "dailyMix save failed")
        }
    }
}

/// 两件事谁先到（`waitForWeather()`：天气取完 / 超时）：第一个 `settle(_:)` 的值为结果，之后的忽略。
@MainActor
private final class FirstOutcome {
    private var outcome: Bool?
    private var continuation: CheckedContinuation<Bool, Never>?

    func settle(_ value: Bool) {
        guard outcome == nil else { return }
        outcome = value
        continuation?.resume(returning: value)
        continuation = nil
    }

    func value() async -> Bool {
        if let outcome { return outcome }
        return await withCheckedContinuation { continuation = $0 }
    }
}
