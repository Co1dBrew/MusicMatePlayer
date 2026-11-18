import Foundation
import MusicMateCore
import Observation

// MARK: - 结果

/// 一张可显示的本地推荐卡片：Core 的卡片 + 换成界面用 `TrackItem` 的曲目（保持 Core 给的顺序，快照里找不到的已丢弃）。
nonisolated struct LocalRecommendationDisplayCard: Sendable, Equatable, Identifiable {
    /// 卡片上预览几首（其余在详情页）。
    static let previewLimit = 4

    let card: LocalRecommendationCard
    /// 解析到的曲目（至少 1 首）。
    let items: [TrackItem]

    /// 每类最多一张（天气情境卡每个情境最多一张），类型即标识。
    var id: LocalRecommendationKind { card.id }
    var title: String { card.title }
    var reason: String { card.reason }
    var stats: LocalRecommendationStats { card.stats }
    /// 快照里找不到、没有列出的曲目数。
    var droppedCount: Int { max(0, card.tracks.count - items.count) }
    var previewItems: [TrackItem] { Array(items.prefix(Self.previewLimit)) }
}

/// 一次本地推荐计算的结果：有卡片，或者不生成的原因（Core 的 `LocalRecommendationUnavailableReason`，界面用它的 `message`）。
nonisolated enum LocalRecommendationsOutcome: Sendable, Equatable {
    case cards([LocalRecommendationDisplayCard])
    case unavailable(LocalRecommendationUnavailableReason)

    /// Core 的结果 → 界面用的卡片：曲目经 `resolve`（`snapshot.item(for:)`）换成 `TrackItem`，解析不到的丢弃，丢光的卡片不显示；
    /// 一张不剩时沿用 Core 给的原因（Core 有卡片但全被丢弃时为 `.noQualifiedCard`）。不编造卡片。
    init(result: LocalRecommendationResult, resolve: (TrackRef) -> TrackItem?) {
        let cards = result.cards.compactMap { card -> LocalRecommendationDisplayCard? in
            let items = card.tracks.compactMap(resolve)
            return items.isEmpty ? nil : LocalRecommendationDisplayCard(card: card, items: items)
        }
        self = cards.isEmpty ? .unavailable(result.unavailableReason ?? .noQualifiedCard) : .cards(cards)
    }
}

/// 本地推荐的计算（纯函数；`recommend` 在主线程外跑，资料库最多 20 000 首）。
nonisolated enum LocalRecommendationsComputation {
    /// 收听记录不到门槛时的原因，够了为 nil。判定与 `LocalRecommender` 一致（不含晚于 `now` 的记录，门槛至少 1 条），
    /// 用于先读日志：记录不足时不必为此拉全量资料库快照。
    static func insufficientEvents(
        in events: [ListeningEvent], now: Date, config: LocalRecommendationConfig
    ) -> LocalRecommendationUnavailableReason? {
        let required = max(1, config.minimumEventCount)
        let count = events.count(where: { $0.startAt <= now })
        return count < required ? .insufficientEvents(count: count, required: required) : nil
    }

    /// `currentScene`：推荐参考天气的当前情境（关掉“推荐参考天气”或没有天气时为 nil）；与某张天气情境卡（如“雨天常听”）
    /// 一致时那张排在所有卡片最前。为 nil 时情境卡照常显示、按 Core 的默认顺序（它们来自用户自己的收听记录）。
    @concurrent
    static func recommend(
        events: [ListeningEvent], snapshot: LibrarySnapshot, now: Date, currentScene: WeatherScene? = nil,
        config: LocalRecommendationConfig
    ) async -> LocalRecommendationsOutcome {
        let result = LocalRecommender.recommend(
            events: events, library: snapshot.ruleTracks, now: now, currentScene: currentScene, config: config
        )
        return LocalRecommendationsOutcome(result: result, resolve: snapshot.item(for:))
    }
}

// MARK: - 状态

/// “为你推荐”整页的“根据本地规则”部分（PRD FR-REC-01 / 02 / 03）。
///
/// - 不编造：收听日志未开启 / 不可用时不读取、不计算，只显示邀请（`ListeningLogInvite`，一次性）或一句说明；
///   数据不足、资料库为空、没有合格卡片时显示 Core 的原因（`message`）。这些情况下整页只有 Apple Music 推荐。
/// - 数据流：先读最近 365 天的收听日志（`recorder.events(since:)`）；不到 Core 门槛时直接给出 `.insufficientEvents`，
///   不拉全量资料库。够了再取资料库快照（`LibrarySnapshotProvider`：分页拉取、进度、可取消、10 分钟缓存）→
///   主线程外 `LocalRecommender.recommend`（`isListeningLogEnabled` = `recorder.isEnabled`；`currentScene` = 推荐参考天气的
///   当前情境：与天气情境卡一致时那张排最前；开关关掉时为 nil，情境卡照常显示，只是不前置）→ 曲目经 `snapshot.item(for:)` 换回。
/// - 与 Apple Music 的几块互不阻塞：页面在 Apple 推荐有结果（或失败）后才调 `loadIfNeeded`（见 `isReady(after:)`），
///   本块读取失败只影响本块。
@Observable
final class LocalRecommendationsModel {
    nonisolated enum Status: Equatable {
        /// 收听日志不可用（目录不可用）：一句说明。
        case logUnavailable
        /// 收听日志未开启、还没邀请过：邀请卡。
        case invite
        /// 收听日志未开启、已邀请过：一句说明 + 收听日志设置入口。
        case logDisabled
        /// 还没开始（等 Apple Music 推荐有结果）：不显示。
        case waiting
        /// 正在读取资料库，已读取 `loadedCount` 首（可取消）。
        case loadingLibrary(loadedCount: Int)
        /// 正在读收听日志 / 计算。
        case computing
        /// 读取资料库失败（可重试）。
        case failed(MusicDataError)
        /// 读取资料库被取消（可重新读取）。
        case cancelled
        /// 不生成卡片的原因（Core）。
        case unavailable(LocalRecommendationUnavailableReason)
        case cards([LocalRecommendationDisplayCard])
    }

    /// 读取收听日志的范围（与日志保留期一致）。
    nonisolated static let eventWindow: TimeInterval = 365 * 86_400

    /// 最近一次计算结果（属于 `outcomeSource` 那个数据仓库）；下拉刷新期间保留，直到新结果出来。
    private(set) var outcome: LocalRecommendationsOutcome?
    private(set) var isLoading = false
    /// 开始过读取（区分“还没开始”与“被取消”）。
    private(set) var hasStarted = false

    let provider: LibrarySnapshotProvider
    let recorder: ListeningRecorder
    let invite: ListeningLogInvite
    @ObservationIgnored private let config: LocalRecommendationConfig
    @ObservationIgnored private let now: () -> Date
    /// 推荐参考天气的当前情境（App 里为 `WeatherStore.recommendationScene`，关掉“推荐参考天气”或没有天气时为 nil）。
    @ObservationIgnored private let recommendationScene: @MainActor () -> WeatherScene?
    /// `outcome` 计算时用的当前情境；与现在的不同（天气更新、开关变化）时 `loadIfNeeded` 重算卡片顺序。
    @ObservationIgnored private var outcomeScene: WeatherScene?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var outcomeSource: ObjectIdentifier?
    /// 最近一次读取开始时记录器的 `changeToken`；与当前值不同说明日志变了（清空、开关、写入示例记录），要重读重算。
    @ObservationIgnored private var logToken: Int?

    init(
        provider: LibrarySnapshotProvider,
        recorder: ListeningRecorder,
        invite: ListeningLogInvite,
        recommendationScene: @escaping @MainActor () -> WeatherScene? = { nil },
        config: LocalRecommendationConfig = LocalRecommendationConfig(),
        now: @escaping () -> Date = { .now }
    ) {
        self.provider = provider
        self.recorder = recorder
        self.invite = invite
        self.recommendationScene = recommendationScene
        self.config = config
        self.now = now
    }

    convenience init(environment: AppEnvironment) {
        let weather = environment.weather
        self.init(
            provider: environment.librarySnapshot,
            recorder: environment.listening,
            invite: ListeningLogInvite(recorder: environment.listening, store: environment.store, log: environment.log),
            recommendationScene: { weather.recommendationScene }
        )
    }

    var status: Status {
        guard recorder.isAvailable else { return .logUnavailable }
        guard recorder.isEnabled else { return invite.isVisible ? .invite : .logDisabled }
        switch outcome {
        case let .cards(cards)?: return .cards(cards)
        case let .unavailable(reason)?: return .unavailable(reason)
        case nil: break
        }
        if isLoading {
            if case let .loading(count) = provider.phase { return .loadingLibrary(loadedCount: count) }
            return .computing
        }
        guard hasStarted else { return .waiting }
        if let failure = provider.failure { return .failed(failure) }
        return .cancelled
    }

    /// Apple Music 推荐有结果（内容、空态或失败）后才开始本地计算：不和它争抢，也不让全量快照拖慢首屏。
    nonisolated static func isReady(after applePhase: RecommendationPhase<[RecommendationShelf]>) -> Bool {
        switch applePhase {
        case .idle, .loading: false
        case .loaded, .empty, .failed: true
        }
    }

    /// 页面在 Apple 推荐有结果后调用（以及换数据仓库、日志开关或内容变化时）。日志未开启 / 不可用时不读取，并丢掉旧结果；
    /// 日志变了（`recorder.changeToken`，如清空收听记录）时作废旧结果与进行中的计算、重读重算；当前情境变了（天气更新、
    /// 开关“推荐参考天气”）时重算卡片顺序，已显示的结果保留到新结果出来；否则已有本仓库的结果或正在读取时什么也不做。
    func loadIfNeeded(from repository: any MusicRepository) async {
        guard canCompute else { return discardOutcome() }
        discardOutcome(ifNotFrom: repository)
        if logToken != recorder.changeToken { discardOutcome() }
        guard !isLoading, outcome == nil || outcomeScene != recommendationScene() else { return }
        await load(from: repository, refreshingSnapshot: false)
    }

    /// 下拉刷新：重读收听日志并重算（快照在 10 分钟有效期内沿用缓存）；已显示的结果保留到新结果出来。
    func refresh(from repository: any MusicRepository) async {
        guard canCompute else { return discardOutcome() }
        discardOutcome(ifNotFrom: repository)
        guard !isLoading else { return }
        await load(from: repository, refreshingSnapshot: false)
    }

    /// 读取资料库失败或被取消后的“重试”：重新拉取快照再计算。
    func retry(from repository: any MusicRepository) async {
        guard canCompute, !isLoading else { return }
        discardOutcome(ifNotFrom: repository)
        await load(from: repository, refreshingSnapshot: true)
    }

    /// 取消进行中的资料库读取。
    func cancel() {
        provider.cancel()
    }

    /// 邀请卡“开启”：打开收听日志（之后在本 App 的播放开始记录）并记为已邀请，随即计算一次——刚开启时记录不足，
    /// 显示还差多少条，整页仍只有 Apple Music 推荐。
    func acceptInvite(from repository: any MusicRepository) async {
        invite.accept()
        await loadIfNeeded(from: repository)
    }

    /// 邀请卡“暂不”：记为已邀请，之后只显示一句说明和设置入口。
    func declineInvite() {
        invite.decline()
    }

    private var canCompute: Bool { recorder.isAvailable && recorder.isEnabled }

    private func load(from repository: any MusicRepository, refreshingSnapshot: Bool) async {
        generation += 1
        let generation = generation
        hasStarted = true
        isLoading = true
        logToken = recorder.changeToken
        defer {
            if generation == self.generation { isLoading = false }
        }
        let source = ObjectIdentifier(repository)
        let now = self.now()
        let scene = recommendationScene()
        var config = config
        config.isListeningLogEnabled = recorder.isEnabled
        let events = await recorder.events(since: now.addingTimeInterval(-Self.eventWindow))
        guard generation == self.generation else { return }
        if let reason = LocalRecommendationsComputation.insufficientEvents(in: events, now: now, config: config) {
            return finish(.unavailable(reason), source: source, scene: scene)
        }
        let snapshot = refreshingSnapshot
            ? await provider.refresh(from: repository)
            : await provider.load(from: repository)
        // 失败或取消：没有结果时状态见 `provider`；已有结果（下拉刷新）时照常显示旧结果。
        guard let snapshot, generation == self.generation else { return }
        let outcome = await LocalRecommendationsComputation.recommend(
            events: events, snapshot: snapshot, now: now, currentScene: scene, config: config
        )
        guard generation == self.generation else { return }
        finish(outcome, source: source, scene: scene)
    }

    private func finish(_ outcome: LocalRecommendationsOutcome, source: ObjectIdentifier, scene: WeatherScene?) {
        self.outcome = outcome
        outcomeSource = source
        outcomeScene = scene
    }

    private func discardOutcome(ifNotFrom repository: any MusicRepository) {
        guard let outcomeSource, outcomeSource != ObjectIdentifier(repository) else { return }
        discardOutcome()
    }

    /// 丢掉结果并作废进行中的计算（日志关闭、换数据仓库）。
    private func discardOutcome() {
        generation += 1
        outcome = nil
        outcomeSource = nil
        hasStarted = false
        isLoading = false
    }
}

// MARK: - 文案

/// 本地推荐的文案（纯函数，可单测）。卡片的标题、推荐原因与不生成的原因都用 Core 给的中文，这里只补统计行与说明。
nonisolated enum LocalRecommendationsText {
    /// 卡片上的一行统计：从 `stats` 取 1–2 个关键数字。
    static func statsLine(_ stats: LocalRecommendationStats) -> String {
        switch stats {
        case let .recentArtist(value):
            return String(localized: "近 \(value.windowDays) 天播放 \(value.playCount) 次 · 资料库里共 \(value.libraryTrackCount) 首")
        case let .dormantFavorites(value):
            let matched = String(localized: "\(value.matchedCount) 首超过 \(value.days) 天没播放")
            guard value.unknownCount > 0 else { return matched }
            return matched + String(localized: " · 另有 \(value.unknownCount) 首缺少播放数据，未纳入")
        case let .highCompletionGenres(value):
            let genres = value.genres.prefix(2)
                .map { "\($0.name) \(percent($0.completionRate))" }
                .joined(separator: String(localized: "、"))
            guard !genres.isEmpty else { return String(localized: "近 \(value.windowDays) 天的播完率较高") }
            return String(localized: "近 \(value.windowDays) 天播完率：\(genres)")
        case let .exploration(value):
            return String(localized: "\(value.artistCount) 位很少听的艺人 · 共 \(value.candidateTrackCount) 首")
        case let .weatherScene(value):
            return String(localized: "\(value.scene.phraseName)听过 \(value.playCount) 次 · 播完率 \(percent(value.completionRate))")
        }
    }

    /// “80%”（四舍五入到整数）。
    static func percent(_ rate: Double) -> String {
        let value = rate.isFinite ? Int((min(max(rate, 0), 1) * 100).rounded()) : 0
        return "\(value)%"
    }

    /// 不生成卡片时的说明标题。
    static func title(for reason: LocalRecommendationUnavailableReason) -> String {
        switch reason {
        case let .insufficientEvents(count, _):
            count == 0 ? String(localized: "正在积累收听记录") : String(localized: "收听记录还不够")
        case .emptyLibrary: String(localized: "资料库里还没有歌曲")
        case .noQualifiedCard: String(localized: "暂时没有本地推荐")
        case .listeningLogDisabled: String(localized: "收听日志未开启")
        }
    }

    /// 不生成卡片时的说明：Core 的 `message`；记录不足时再说还差几条、在此之前只显示 Apple Music 推荐。
    static func message(for reason: LocalRecommendationUnavailableReason) -> String {
        guard case let .insufficientEvents(count, required) = reason else { return reason.message }
        return reason.message
            + String(localized: "还差 \(max(0, required - count)) 条。之后在本 App 里的播放会继续记录在这台设备上，够了以后这里会出现根据本地规则的推荐；在此之前只显示 Apple Music 推荐。")
    }

    static var disabledNote: String {
        String(localized: "收听日志未开启，这里只显示 Apple Music 推荐。开启后在本 App 里听歌，积累一段时间就会出现根据本地规则的推荐。")
    }

    static var unavailableNote: String {
        String(localized: "收听日志暂不可用，无法生成根据本地规则的推荐，这里只显示 Apple Music 推荐。")
    }

    /// “为你推荐”里的邀请说明：保留记录什么、存本机不上传给开发者（开启 iCloud 同步时同步）、可随时关闭或清除，再说明要积累一段时间、在此之前只有官方推荐。
    static var inviteMessage: String {
        String(localized: "开启后，本 App 会在这台设备上记录你在本 App 内播放的歌曲（歌曲 ID、开始时间、听了多久、怎样结束，不含歌名；有天气数据时还记当时的天气情境、白天或夜晚、冷热程度，不记位置）。积累一段时间后，这里会根据本地规则推荐歌曲并说明理由；在此之前只显示 Apple Music 推荐。记录保存在本机（开启 iCloud 同步时存到你自己的 iCloud），不会上传给开发者；可以随时关闭或清除。")
    }
}
