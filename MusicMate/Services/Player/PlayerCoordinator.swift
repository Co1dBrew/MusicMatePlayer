import Foundation
import MusicKit
import MusicMateCore
import Observation

// MARK: - 公开类型

/// 播放队列里的一项。
nonisolated struct QueueItem: Identifiable, Hashable, Sendable {
    /// 队列条目 id：队列内唯一（同一首歌出现两次时不同），删除、移动条目都用它。
    let entryID: String
    let track: TrackItem

    var id: String { entryID }
}

/// 界面展示的播放状态，由 `PlayerCoordinator` 根据引擎状态与进行中的命令推导。
nonisolated enum PlayerStatus: Hashable, Sendable {
    /// 没有播放队列。
    case idle
    /// 正在准备播放（解析曲目、建立队列）。
    case loading
    case playing
    /// 暂停（含冷启动恢复后、播完队列后）。
    case paused
    /// 被来电、Siri、闹钟等打断。
    case interrupted
    /// 上一次开播失败；界面按 `PlayerError.recoveryAction` 提供下一步操作。
    case failed(PlayerError)

    var isPlaying: Bool { self == .playing }
}

/// 一首歌对当前账户是否可播。
nonisolated enum Playability: Hashable, Sendable {
    case playable
    /// Apple Music 曲库内容，需要订阅。
    case requiresSubscription
    /// 无法播放：未授权、已下架或当前地区不可用。
    case unavailable
}

/// 协调器观察到的播放活动（`PlayerCoordinator.onPlaybackActivity`），供收听日志折算会话；只反映本 App 播放器里的播放。
///
/// - 由引擎状态变化推断：锁屏、控制中心、耳机线控、打断、拔耳机、播完自动下一首都会发出。
///   锁屏 / 控制中心的"下一首"与自然播完在引擎层分不开，都按 ``advanced(to:duration:)`` 发出。
/// - 本 App 内的"下一首 / 上一首"在交给引擎之前发出（结束当前条目），之后在播放的条目另发 ``started(_:duration:)``。
/// - 冷启动恢复的队列在开始播放之前不发出任何活动。同一条目从头重播（单曲循环）引擎不报换曲，不另发活动。
/// - `duration` 优先取引擎条目的时长，没有时用曲目自带的；未知为 nil。
nonisolated enum PlaybackActivity: Hashable, Sendable {
    /// 开始播放一个条目，且不是接着播之前的条目：开播新队列（= 切歌）、本 App 内切歌后、暂停或停止期间换过条目后开播。
    case started(TrackItem, duration: TimeInterval?)
    /// 之前在播的条目暂停或被打断后继续播放。
    case resumed(TrackItem, duration: TimeInterval?)
    /// 播放中暂停（用户、锁屏 / 控制中心、耳机拔出、蓝牙断开）。
    case paused
    /// 本 App 内的"下一首"，以及在队列里点歌跳转（`playEntry(id:)`，同样是用户切歌，收听日志记为跳过）。
    case skippedToNext
    /// 本 App 内的"上一首"，含已播超过 `restartThreshold` 时从头重播当前曲。
    case skippedToPrevious
    /// 播放中换到另一个条目，且不是本 App 的命令引起的：自然播完接下一首，或锁屏、控制中心切歌。
    case advanced(to: TrackItem, duration: TimeInterval?)
    /// 在播的条目停止（队列播完）。
    case stopped
    /// 播放中被系统打断（来电、Siri、闹钟等），或继续播放失败。
    case interrupted
}

// MARK: - 计时

/// 协调器用的计时器（进度刷新、去抖保存）。默认用 `Task.sleep`，单测注入手动推进的实现。
@MainActor
protocol PlayerScheduler: AnyObject {
    /// `delay` 之后在主线程执行 `action`。
    func schedule(after delay: Duration, _ action: @escaping @MainActor () -> Void) -> PlayerScheduledTask
}

/// 已安排的计时任务。
struct PlayerScheduledTask {
    /// 取消（还没执行时不再执行）。
    let cancel: @MainActor () -> Void
}

/// 默认计时器：每个任务一个 `Task.sleep`。
final class TaskPlayerScheduler: PlayerScheduler {
    func schedule(after delay: Duration, _ action: @escaping @MainActor () -> Void) -> PlayerScheduledTask {
        let task = Task {
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            action()
        }
        return PlayerScheduledTask { task.cancel() }
    }
}

// MARK: - PlayerCoordinator

/// 唯一的播放状态源：界面只读它的状态、只调用它的命令，不直接碰播放引擎。
///
/// - 状态由引擎回调（`onStateChange`）同步：锁屏、控制中心、耳机线控、来电打断、耳机拔出、播完自动下一首
///   都会反映到这里。播放中每 0.5 s 读一次进度，每 5 s 让引擎重新读取底层状态校准；不在播放时停表。
/// - 只有用户调用的 `play`、`togglePlayPause`、`retry`、`playEntry`（队列里点歌）会开始播放。冷启动恢复只准备队列，保持暂停。
/// - 冷启动恢复（`restoreFromSnapshot()`）先用快照里的显示信息填好队列，再在后台解析曲目、交给引擎准备。
///   交给引擎之前，切歌、跳转、队列编辑都只改本地的待恢复队列；用户点播放时（必要时重新解析）再开播。
/// - 队列或当前曲目变化（去抖 1 s）、暂停、跳转、播放中每 10 s、进入后台（`persistNow()`）时保存 `QueueSnapshot`；
///   队列清空时删除快照。
/// - 只读授权与订阅状态（`MusicAuthService`），不读取 Pro 状态。
/// - 播放活动（开始、暂停、继续、切歌、播完、打断）经 `onPlaybackActivity` 发给收听日志，见 `PlaybackActivity`。
/// - 电台（`play(station:)`）：队列由 Apple Music 推送，期间 `currentStation` 非 nil、不能插队；电台队列不写快照，
///   引擎换成电台队列时删除已保存的快照（冷启动没有可恢复的队列）。
/// - 个性化流（`play(stream:)`）：下一首由 `PlaybackStreamProvider` 现场挑选，引擎里只放当前一首 + 预取的一首；
///   期间 `currentStream` 非 nil（与 `currentStation` 互斥），不能插队、编辑队列、随机、重复、点歌跳转。
@MainActor
@Observable
final class PlayerCoordinator {
    // MARK: 状态

    /// 当前播放顺序下的队列（随机播放时为打乱后的顺序）。
    private(set) var queue: [QueueItem] = []
    /// 当前曲目在 `queue` 中的位置。
    private(set) var currentIndex: Int?
    private(set) var nowPlaying: TrackItem?
    private(set) var status: PlayerStatus = .idle
    /// 当前曲目的播放进度（秒）。
    private(set) var position: TimeInterval = 0
    /// 当前曲目的时长（秒）；未知时为 nil。
    private(set) var duration: TimeInterval?
    private(set) var repeatMode: RepeatMode = .off
    private(set) var shuffle = false
    /// 最近一次命令失败的原因；界面据 `recoveryAction` 提供去设置、订阅页、重试。下一条用户命令开始时清空。
    private(set) var lastError: PlayerError?
    /// `lastError` 来自播放电台的命令（`play(station:)` 或重试它）时为该电台，其余为 nil；随 `lastError` 一起清空。
    /// 界面据此给电台专用的文案（`PlayerErrorMessage`，如“播放电台需要 Apple Music 订阅”），`recoveryAction` 不变。
    private(set) var lastErrorStation: StationItem?
    /// 队列来自冷启动恢复、且用户还没操作过时为 true（界面可标注"上次播放"）。
    private(set) var isRestoredSnapshot = false
    /// 引擎队列是电台时为该电台（界面显示"正在播放电台"），播歌曲列表时为 nil。跟随引擎状态（`EngineState.station`）。
    private(set) var currentStation: StationItem?
    /// 正在播放个性化流（`play(stream:)`）时为它的名称与是否正在挑下一首（界面显示“正在播放：猜你喜欢”），否则为 nil。
    /// 与 `currentStation` 互斥（流的队列是普通歌曲）；改播别的（列表、电台、另一个流）或流播完没有更多时变回 nil。
    private(set) var currentStream: PlaybackStreamInfo?

    /// 播放活动观察者（收听日志用，见 `PlaybackActivity`），默认 nil，只有一个槽。
    /// 挂在协调器上（引擎的 `onStateChange` 归协调器自己用），换引擎（`replaceEngine`）后照常发出。
    @ObservationIgnored var onPlaybackActivity: ((PlaybackActivity) -> Void)?

    // MARK: 常量

    /// 播放中刷新进度的间隔。
    nonisolated static let progressInterval: Duration = .milliseconds(500)
    /// 每这么多次进度刷新（5 s）让引擎重新读取底层状态。
    nonisolated static let calibrationTicks = 10
    /// seek 后引擎报告的进度与目标相差在这个范围内即视为已生效（UI1）。
    nonisolated static let seekTolerance: TimeInterval = 1.5
    /// 播放中 seek 后最多等这么多次进度刷新（2 s）让引擎追上目标：没追上就重发一次，再等这么多次仍没追上就改用引擎的进度。
    /// 引擎还有没发出的目标（`hasPendingSeek`，连续 seek 被合并，SEEK2）时不计入，最多不计 `seekConfirmTicks * 2` 次。
    nonisolated static let seekConfirmTicks = 4
    /// `progressInterval` 的秒数。
    nonisolated static var progressSeconds: TimeInterval {
        let parts = progressInterval.components
        return TimeInterval(parts.seconds) + TimeInterval(parts.attoseconds) / 1e18
    }
    /// 每这么多次进度刷新（10 s）保存一次快照。
    nonisolated static let persistTicks = 20
    /// 队列变化后保存快照的去抖时间。
    nonisolated static let persistDelay: Duration = .seconds(1)
    /// "上一首"：已播超过这么多秒时从头重播当前曲目，否则切到上一首。
    nonisolated static let restartThreshold: TimeInterval = 3
    /// 引擎认不出来源的条目（系统改动产生）用它的显示信息构造曲目，id 带这个前缀，不写入快照。
    nonisolated static let unknownTrackPrefix = "engine-entry:"
    /// 待恢复队列（还没交给引擎）里条目 id 的前缀。
    nonisolated static let pendingEntryPrefix = "restored-"
    /// 个性化流一次预取最多向提供者要这么多次（返回的曲目不可播放、加入引擎失败时再要）。
    nonisolated static let streamFetchAttempts = 3

    // MARK: 依赖

    @ObservationIgnored private var engine: any PlaybackEngine
    @ObservationIgnored private var repository: any MusicRepository
    @ObservationIgnored private let auth: MusicAuthService
    @ObservationIgnored private let store: JSONFileStore
    @ObservationIgnored private let log: AppLog
    @ObservationIgnored private let scheduler: any PlayerScheduler

    // MARK: 内部状态

    /// `TrackItem.id` → 曲目：把引擎条目映射回完整的 `TrackItem`。
    @ObservationIgnored private var knownTracks: [String: TrackItem] = [:]
    /// 冷启动恢复、还没交给引擎的队列。非 nil 时引擎队列为空，界面显示它。
    @ObservationIgnored private var pendingRestore: PendingRestore?
    @ObservationIgnored private var pendingSerial = 0
    /// 每次开始或放弃恢复准备加一；进行中的准备发现它变了就放弃。
    @ObservationIgnored private var restoreGeneration = 0
    /// 进行中的恢复准备（解析曲目 + `setQueue`）。单测可等待它完成。
    @ObservationIgnored private(set) var restorePreparation: Task<Void, any Error>?
    /// 每条开播 / 暂停命令加一；进行中的开播命令发现它变了就放弃（不再开播）。
    @ObservationIgnored private var commandGeneration = 0
    /// 正在进行的开播命令（status 显示 loading）。
    @ObservationIgnored private var loadingGeneration: Int?
    /// 上一次开播失败的原因（引擎没在播放时 status 显示 failed）。
    @ObservationIgnored private var playbackFailure: PlayerError?
    /// 上一次失败的开播命令，供 `retry()` 重做。
    @ObservationIgnored private var failedRequest: PlayRequest?
    @ObservationIgnored private var lastEngineStatus: EngineStatus?
    @ObservationIgnored private var lastEngineEntryID: String?
    @ObservationIgnored private var progressTick: PlayerScheduledTask?
    @ObservationIgnored private var tickCount = 0
    /// 等待引擎确认的 seek（UI1）：引擎报告的进度追上目标之前，界面显示目标而不是读回的旧值（见 `adoptEngineTime`）。
    @ObservationIgnored private var seekHold: SeekHold?
    /// 用户最近一次 seek（UI1）：冷启动恢复的 `setQueue` 进行中拖过进度时，队列交给引擎后补一次（见 `prepareRestore`）。
    @ObservationIgnored private var lastUserSeek: UserSeek?
    @ObservationIgnored private var userSeekSerial = 0
    @ObservationIgnored private var persistDebounce: PlayerScheduledTask?
    @ObservationIgnored private var lastPersistKey = PersistKey()
    /// 本次运行是否已接管快照（恢复过或保存过）。接管前不删除快照，免得启动早期把上次的队列删掉。
    @ObservationIgnored private var ownsSnapshot = false
    /// 在播的引擎条目：发出过 started / resumed，之后没有停止、也没有被本 App 的切歌命令结束。区分继续与换曲用。
    @ObservationIgnored private var activityEntryID: String?
    /// 个性化流的会话（`play(stream:)`）；nil 时不在流模式。
    @ObservationIgnored private var stream: StreamSession?
    @ObservationIgnored private var streamSerial = 0

    /// 个性化流进行中的预取（向提供者要下一首并追加到引擎队列末尾）。单测可等待它完成。
    var streamPrefetch: Task<Void, Never>? { stream?.fetch }

    /// 是否在按间隔刷新进度（单测用）。
    var isTrackingProgress: Bool { progressTick != nil }

    init(
        engine: any PlaybackEngine,
        repository: any MusicRepository,
        auth: MusicAuthService,
        store: JSONFileStore,
        log: AppLog,
        scheduler: any PlayerScheduler = TaskPlayerScheduler()
    ) {
        self.engine = engine
        self.repository = repository
        self.auth = auth
        self.store = store
        self.log = log
        self.scheduler = scheduler
        attach(engine)
        apply(engine.state)
    }

    // MARK: 可播性

    /// 一首歌对当前账户是否可播：未授权或条目本身不可播放为 unavailable；曲库条目在已确定没有订阅
    /// （`auth.isConfirmedNotSubscribed`）时为 requiresSubscription；资料库条目（已购、已同步）不需要订阅。
    /// 订阅状态未知（刚启动）或读取失败（如离线）时曲库条目按可播放处理、不显示“需要订阅”：开播前状态仍未知就先读一次，
    /// 读不到就交给引擎，失败时按引擎错误提示（没有订阅 → subscriptionRequired，给订阅页；离线 → network，可重试）。
    func playability(of track: TrackItem) -> Playability {
        guard auth.isAuthorized, track.isPlayable else { return .unavailable }
        if track.source == .catalog, auth.isConfirmedNotSubscribed { return .requiresSubscription }
        return .playable
    }

    /// 电台对当前账户是否可播：未授权或电台本身不可播放为 unavailable；电台都来自曲库，已确定没有订阅时为 requiresSubscription
    /// （订阅状态未知 / 读取失败时与曲库曲目相同，按可播放处理）。
    func playability(of station: StationItem) -> Playability {
        guard auth.isAuthorized, station.isPlayable else { return .unavailable }
        return auth.isConfirmedNotSubscribed ? .requiresSubscription : .playable
    }

    // MARK: 播放命令

    /// 用 `tracks` 替换队列，从 `startIndex`（越界时夹到有效范围）开始播放；不可播放的曲目被跳过。
    /// `tracks` 为空时失败为 queueEmpty；起始曲目不可播时按原因失败为 notAuthorized / subscriptionRequired / notPlayable。
    func play(_ tracks: [TrackItem], startAt startIndex: Int = 0) async {
        let generation = beginPlaybackCommand()
        let request = PlayRequest.tracks(tracks, startIndex: startIndex)
        guard !tracks.isEmpty else {
            fail(.queueEmpty, generation, request)
            return
        }
        await refreshSubscriptionIfNeeded()
        guard isCurrent(generation) else { return }
        let start = min(max(startIndex, 0), tracks.count - 1)
        if let error = playabilityError(for: tracks[start]) {
            fail(error, generation, request)
            return
        }

        var playable: [TrackItem] = []
        var playableStart = 0
        for (index, track) in tracks.enumerated() where playability(of: track) == .playable {
            if index == start { playableStart = playable.count }
            playable.append(track)
        }
        // 保留现有队列的曲目：新队列建立失败时引擎仍是旧队列。
        knownTracks = Dictionary(queue.map { ($0.track.id, $0.track) }, uniquingKeysWith: { first, _ in first })
        for track in playable { knownTracks[track.id] = track }
        // 冷启动恢复的队列被新队列取代；新队列建立失败时仍显示恢复的队列。
        cancelRestorePreparation()
        seekHold = nil
        log.info(.player, "play: \(playable.count)/\(tracks.count) tracks, start \(playableStart)")
        // 换新列表 = 切歌：新队列开播时按 started 发出，不当作自然换曲。没换成（仍是原条目）时恢复。
        let observedEntryID = activityEntryID
        activityEntryID = nil
        // 改播列表：退出个性化流（通知提供者 stopped）。新队列建立失败时引擎里流的条目按普通列表继续。
        exitStream(reason: .stopped)
        do {
            try await engine.setQueue(playable, startAt: playableStart, position: 0)
            guard isCurrent(generation) else { return }
            try await engine.play()
            finishPlaybackCommand(generation)
        } catch {
            if isCurrent(generation), activityEntryID == nil, engine.state.currentEntryID == observedEntryID {
                activityEntryID = observedEntryID
            }
            handlePlaybackError(error, generation, request)
        }
    }

    /// 用电台替换队列并开始播放。未授权、没有订阅、电台不可播时分别失败为 notAuthorized / subscriptionRequired / notPlayable
    /// （`recoveryAction` 给去设置、订阅页）。电台的曲目由 Apple Music 推送，队列里是认不出来源的条目（不写入快照）；
    /// 引擎换成电台队列后 `currentStation` 为该电台，并删除已保存的队列快照。
    func play(station: StationItem) async {
        let generation = beginPlaybackCommand()
        let request = PlayRequest.station(station)
        await refreshSubscriptionIfNeeded()
        guard isCurrent(generation) else { return }
        if let error = playabilityError(for: station) {
            fail(error, generation, request)
            return
        }
        // 保留现有队列的曲目：电台队列建立失败时引擎仍是旧队列。
        knownTracks = Dictionary(queue.map { ($0.track.id, $0.track) }, uniquingKeysWith: { first, _ in first })
        cancelRestorePreparation()
        seekHold = nil
        log.info(.player, "play station (live: \(station.isLive))")
        // 换成电台 = 切歌：电台的第一首按 started 发出。没换成（仍是原条目）时恢复。
        let observedEntryID = activityEntryID
        activityEntryID = nil
        exitStream(reason: .stopped)
        do {
            try await engine.setQueue(station: station)
            guard isCurrent(generation) else { return }
            try await engine.play()
            finishPlaybackCommand(generation)
        } catch {
            if isCurrent(generation), activityEntryID == nil, engine.state.currentEntryID == observedEntryID {
                activityEntryID = observedEntryID
            }
            handlePlaybackError(error, generation, request)
        }
    }

    /// 个性化流：向 `provider` 要第一首 → 引擎队列只放它并开播 → 立即再要一首追加到队尾（自然播完能无缝接上）。
    /// 之后每换到新条目：通知上一首结束（本 App 的“下一首”为 skipped，自然播完为 finished，见 `PlaybackStreamEndReason`）
    /// 与新一首开始，引擎里没有待播时再要一首；“上一首”回到本次播过的条目，不额外要。
    /// 提供者返回 nil：第一首就没有时不开播，播放中没有更多时播完已有的就停下，都提示提供者的 `exhaustedError`（默认 `streamExhausted`）。
    /// 与其他开播命令一样会被新命令取代、失败后可 `retry()`；改播别的（列表、电台、另一个流）时退出流模式并通知提供者 stopped。
    /// 流里不随机、不重复（进入时关掉），不能插队、删除、移动、点歌跳转（见 `QueueEditingPolicy`）。
    /// 快照只存当前一首（不存预取的待播），冷启动恢复为普通单曲、不恢复流模式（提供者不写入快照）。
    func play(stream provider: any PlaybackStreamProvider) async {
        let generation = beginPlaybackCommand()
        let request = PlayRequest.stream(provider)
        await refreshSubscriptionIfNeeded()
        guard isCurrent(generation) else { return }
        guard auth.isAuthorized else {
            fail(.notAuthorized, generation, request)
            return
        }
        let first = await provider.nextTrack()
        guard isCurrent(generation) else { return }
        guard let first else {
            fail(provider.exhaustedError, generation, request)
            return
        }
        if let error = playabilityError(for: first) {
            fail(error, generation, request)
            return
        }
        knownTracks = Dictionary(queue.map { ($0.track.id, $0.track) }, uniquingKeysWith: { first, _ in first })
        knownTracks[first.id] = first
        cancelRestorePreparation()
        seekHold = nil
        log.info(.player, "play stream")
        let observedEntryID = activityEntryID
        activityEntryID = nil
        // 换掉之前的流（含同一个提供者重开）。新流在引擎队列换成它之后才生效（`engageStream`）。
        exitStream(reason: .stopped)
        let session = beginStream(provider)
        do {
            try await engine.setQueue([first], startAt: 0, position: 0)
            // 引擎队列已是这个流（即使这条命令已被暂停取代）。
            if stream === session { engageStream(session) }
            guard isCurrent(generation) else { return }
            try await engine.play()
            finishPlaybackCommand(generation)
            syncStream()
        } catch {
            if isCurrent(generation), activityEntryID == nil, engine.state.currentEntryID == observedEntryID {
                activityEntryID = observedEntryID
            }
            // 队列没换成：引擎里还是旧队列，放弃这个流。
            if stream === session, !session.isEngaged { closeStream(session) }
            handlePlaybackError(error, generation, request)
        }
    }

    /// 播放中（或正在开播）时暂停，否则继续播放当前曲目。
    /// 冷启动恢复的队列此时才交给引擎（之前解析失败的会重新解析）。
    func togglePlayPause() async {
        if loadingGeneration != nil || Self.isActive(engine.state.status) {
            pause()
        } else {
            await resume()
        }
    }

    /// 界面上的"重试"：重做上一次失败的开播命令；没有失败记录时继续播放当前曲目。
    func retry() async {
        guard loadingGeneration == nil else { return }
        switch failedRequest {
        case let .tracks(tracks, startIndex)?:
            await play(tracks, startAt: startIndex)
        case let .station(station)?:
            await play(station: station)
        case let .stream(provider)?:
            await play(stream: provider)
        case .resume?, nil:
            await resume()
        }
    }

    /// 下一首。冷启动恢复的队列还没交给引擎时只移动本地的当前曲目。
    func skipToNext() async {
        beginUserCommand()
        if pendingRestore != nil {
            stepPendingRestore(forward: true)
            return
        }
        if let session = stream, session.isEngaged {
            await skipStreamToNext(session)
            return
        }
        endActivityEntry(with: .skippedToNext)
        seekHold = nil
        do {
            try await engine.skipToNext()
        } catch {
            report(error, operation: "skipToNext")
        }
        reportStartIfPlaying()
        syncPosition()
    }

    /// 上一首：当前曲目已播超过 `restartThreshold` 秒时从头重播，否则切到上一首。
    func skipToPrevious() async {
        beginUserCommand()
        if pendingRestore != nil {
            stepPendingRestore(forward: false)
            return
        }
        endActivityEntry(with: .skippedToPrevious)
        let restarts = currentTime > Self.restartThreshold
        seekHold = nil
        if restarts {
            engine.restartCurrentEntry()
            reportStartIfPlaying()
            syncPosition()
            schedulePersist()
            return
        }
        // 个性化流回到之前播过的条目：当前这首按 stopped 结束（不是跳过）；不额外预取（后面已有待播）。
        if let session = stream, session.isEngaged, (engine.state.currentIndex ?? 0) > 0 {
            endStreamTrack(session, reason: .stopped, playedSeconds: currentTime)
        }
        do {
            try await engine.skipToPrevious()
        } catch {
            report(error, operation: "skipToPrevious")
        }
        reportStartIfPlaying()
        syncPosition()
        syncStream()
    }

    /// 队列里点歌（PRD FR-PL-02）：跳到条目 `entryID` 的开头并播放；队列的条目与顺序不变。
    /// - 不做事（只记日志）：已是当前曲目（点"正在播放"那一行不回到开头，重播用"上一首"）、条目不在队列里、
    ///   正在播放电台（条目由 Apple Music 安排，见 `QueueEditingPolicy` 的 `.jump`）。
    /// - 冷启动恢复的队列还没交给引擎时：把待恢复队列的当前曲目换成该条目（从头），再像点播放一样交给引擎开播。
    /// - 收听日志：与"下一首"一样先以 `skippedToNext` 结束在播的条目（记为跳过而不是播完），开播后该条目按 started 发出。
    /// - 开播与"继续播放"相同（可播性检查、loading、失败后 `retry()` 继续播放跳到的这首）。
    func playEntry(id entryID: String) async {
        guard currentStation == nil else {
            log.error(.player, "playEntry ignored: station queue")
            return
        }
        guard !isStreamEngaged else {
            log.error(.player, "playEntry ignored: stream queue")
            return
        }
        if var pending = pendingRestore {
            guard let index = pending.entries.firstIndex(where: { $0.item.entryID == entryID }) else {
                log.error(.player, "playEntry ignored: entry missing")
                return
            }
            guard index != pending.currentIndex else { return }
            pending.currentIndex = index
            pending.position = 0
            pendingRestore = pending
            showPendingRestore()
            schedulePersist()
            await resume()
            return
        }
        let state = engine.state
        guard state.entries.contains(where: { $0.id == entryID }) else {
            log.error(.player, "playEntry ignored: entry missing")
            return
        }
        guard entryID != state.currentEntryID else { return }
        beginUserCommand()
        endActivityEntry(with: .skippedToNext)
        do {
            try engine.skipToEntry(id: entryID)
        } catch {
            log.error(.player, "playEntry failed: \(AppLog.code(of: error))")
            engine.refreshState()
            reportStartIfPlaying()
            return
        }
        syncPosition()
        await resume()
    }

    /// 跳到当前曲目的 `time` 秒（夹到 0…时长）。界面立即显示目标（UI1）：每次都交给引擎（不受上一次是否生效影响；
    /// 快速连续 seek 由引擎合并、以最后一次为准，SEEK2）并取代上一次待确认的目标与重发计时，
    /// 引擎报告的进度追上目标之前不被读回的旧值覆盖（见 `adoptEngineTime`）。冷启动恢复的队列还没交给引擎时记在待恢复队列里，
    /// 恢复准备的 `setQueue` 已在进行时，交给引擎后补一次（见 `prepareRestore`）。
    func seek(to time: TimeInterval) {
        beginUserCommand()
        var target = time.isFinite ? max(0, time) : 0
        if let duration { target = min(target, duration) }
        userSeekSerial += 1
        if var pending = pendingRestore {
            pending.position = target
            pendingRestore = pending
            lastUserSeek = UserSeek(serial: userSeekSerial, time: target, entryID: pending.entries[pending.currentIndex].item.entryID)
            setPosition(target)
        } else {
            guard let entryID = engine.state.currentEntry?.id else {
                log.error(.player, "seek ignored: no current entry")
                return
            }
            lastUserSeek = UserSeek(serial: userSeekSerial, time: target, entryID: entryID)
            seekEngine(to: target)
        }
        schedulePersist()
    }

    /// 把 seek 交给引擎并记下目标：之后读引擎进度时，追上目标前仍显示目标（见 `adoptEngineTime`）。
    private func seekEngine(to target: TimeInterval) {
        seekHold = SeekHold(target: target, entryID: engine.state.currentEntryID)
        setPosition(target)
        engine.seek(to: target)
        adoptEngineTime()
    }

    /// 打开或关闭随机播放（当前曲目不动，其余打乱；关闭时恢复原顺序）。
    func toggleShuffle() {
        beginUserCommand()
        guard !isStreamEngaged else {
            log.error(.player, "shuffle ignored: stream queue")
            return
        }
        let enabled = !shuffle
        pendingRestore?.shuffle = enabled
        engine.setShuffle(enabled)
        if pendingRestore != nil { showPendingRestore() }
    }

    /// 重复模式按 不重复 → 列表循环 → 单曲循环 → 不重复 切换。
    func cycleRepeat() {
        beginUserCommand()
        guard !isStreamEngaged else {
            log.error(.player, "repeat ignored: stream queue")
            return
        }
        let next: RepeatMode = switch repeatMode {
        case .off: .all
        case .all: .one
        case .one: .off
        }
        pendingRestore?.repeatMode = next
        engine.setRepeatMode(next)
        if pendingRestore != nil { showPendingRestore() }
    }

    // MARK: 队列编辑

    /// 下一首播放：插到当前曲目之后。队列为空时建立新队列，不开播。
    func playNext(_ tracks: [TrackItem]) async {
        await insert(tracks, at: .next)
    }

    /// 稍后播放：加到队尾。队列为空时建立新队列，不开播。
    func addToQueue(_ tracks: [TrackItem]) async {
        await insert(tracks, at: .last)
    }

    /// 从队列移除一项。当前曲目不能移除；条目已不在队列里时不做事（都只记日志，界面不应对当前曲目提供删除）。
    func removeFromQueue(_ item: QueueItem) {
        beginUserCommand()
        guard !isStreamEngaged else {
            log.error(.player, "remove ignored: stream queue")
            return
        }
        if var pending = pendingRestore {
            guard let index = pending.entries.firstIndex(where: { $0.item.entryID == item.entryID }),
                  index != pending.currentIndex
            else {
                log.error(.player, "remove ignored: entry missing or current")
                return
            }
            pending.entries.remove(at: index)
            if index < pending.currentIndex { pending.currentIndex -= 1 }
            pendingRestore = pending
            showPendingRestore()
            return
        }
        do {
            try engine.removeEntry(id: item.entryID)
        } catch {
            log.error(.player, "remove failed: \(AppLog.code(of: error))")
            engine.refreshState()
        }
    }

    /// 按 SwiftUI `onMove` 的语义移动队列条目：`source` 是 `queue` 里的下标，`destination` 是移动前的插入位置。
    /// 条目已不在队列里时停下并重新读取引擎状态（只记日志）。
    func moveQueue(from source: IndexSet, to destination: Int) {
        beginUserCommand()
        guard !isStreamEngaged else {
            log.error(.player, "move ignored: stream queue")
            return
        }
        if var pending = pendingRestore {
            let currentID = pending.entries[pending.currentIndex].item.entryID
            pending.entries = Self.reordered(pending.entries, moving: source, to: destination)
            pending.currentIndex = pending.entries.firstIndex { $0.item.entryID == currentID } ?? 0
            pendingRestore = pending
            showPendingRestore()
            return
        }
        let moving = IndexSet(source.filter { queue.indices.contains($0) })
        let target = Self.reordered(queue, moving: moving, to: destination).map(\.entryID)
        guard target != queue.map(\.entryID) else { return }
        do {
            if moving.count == 1, let from = moving.first, let to = target.firstIndex(of: queue[from].entryID) {
                try engine.moveEntry(id: queue[from].entryID, toIndex: to)
            } else {
                // 多项一起移动：从前往后逐个把目标位置上该有的条目移过来。
                for (index, id) in target.enumerated() {
                    let entries = engine.state.entries
                    guard entries.indices.contains(index), entries[index].id != id else { continue }
                    try engine.moveEntry(id: id, toIndex: index)
                }
            }
        } catch {
            log.error(.player, "move failed: \(AppLog.code(of: error))")
            engine.refreshState()
        }
    }

    // MARK: 生命周期

    /// 冷启动恢复：读取 `QueueSnapshot`，立即用其中的显示信息填好队列、当前曲目与进度（暂停，`isRestoredSnapshot = true`），
    /// 再在后台解析曲目并交给引擎准备（`setQueue`，只准备不播放）。解析失败（未授权、网络）时保留显示，
    /// 用户点播放时重试。已有队列时不做事。任何情况下都不会开始播放。
    func restoreFromSnapshot() {
        ownsSnapshot = true
        guard pendingRestore == nil, queue.isEmpty, engine.state.entries.isEmpty else { return }
        guard let snapshot = store.load(QueueSnapshot.self, forKey: .queueSnapshot)?.normalized(),
              !snapshot.isEmpty
        else { return }

        let entries = snapshot.entries.map { entry in
            PendingEntry(item: makePendingItem(Self.displayTrack(for: entry)), track: nil, isResolved: false)
        }
        pendingRestore = PendingRestore(
            entries: entries,
            currentIndex: snapshot.currentIndex ?? 0,
            position: snapshot.currentIndex == nil ? 0 : snapshot.positionSeconds,
            shuffle: snapshot.shuffle,
            repeatMode: snapshot.repeatMode
        )
        isRestoredSnapshot = true
        showPendingRestore()
        log.info(.player, "restore: \(entries.count) entries")
        startRestorePreparation()
    }

    /// 立即保存队列快照（进入后台时调用）；队列为空时删除快照。
    func persistNow() {
        persistDebounce?.cancel()
        persistDebounce = nil
        // 电台队列不写快照（开始播放电台时已删除之前的快照）。
        guard currentStation == nil else { return }
        do {
            if let snapshot = makeSnapshot() {
                try store.save(snapshot, forKey: .queueSnapshot)
                ownsSnapshot = true
            } else if ownsSnapshot {
                try store.remove(forKey: .queueSnapshot)
            }
        } catch {
            log.error(.player, "persist failed: \(AppLog.code(of: error))")
        }
    }

    /// 回到前台时调用：让引擎重新读取底层播放器状态（期间锁屏、控制中心可能改过），并刷新进度。
    func syncWithEngine() {
        engine.refreshState()
        syncPosition()
    }

    /// 界面关掉错误提示后调用：清除 `lastError` 与失败状态。
    func clearError() {
        lastError = nil
        lastErrorStation = nil
        playbackFailure = nil
        refreshStatus()
    }

    #if DEBUG_PANEL
    /// 调试面板切换假数据 / 真实数据时调用：停止并放下旧引擎，清空队列与恢复状态，换上新引擎（和数据仓库）。
    /// 本次运行接管过快照时随之删除快照（两种数据的曲目互不相通）。
    func replaceEngine(_ newEngine: any PlaybackEngine, repository newRepository: (any MusicRepository)? = nil) {
        cancelRestorePreparation()
        pendingRestore = nil
        commandGeneration += 1
        loadingGeneration = nil
        progressTick?.cancel()
        progressTick = nil
        tickCount = 0
        persistDebounce?.cancel()
        persistDebounce = nil
        exitStream(reason: .stopped)

        let oldEngine = engine
        oldEngine.onStateChange = nil
        oldEngine.pause()
        if activityEntryID != nil {
            // 旧引擎停了，结束在播的条目（不会再有它的回调）。
            activityEntryID = nil
            onPlaybackActivity?(.stopped)
        }

        engine = newEngine
        if let newRepository { repository = newRepository }
        knownTracks = [:]
        lastError = nil
        lastErrorStation = nil
        playbackFailure = nil
        failedRequest = nil
        isRestoredSnapshot = false
        lastEngineStatus = nil
        lastEngineEntryID = nil
        attach(newEngine)
        apply(newEngine.state)
        persistNow()
        log.debug(.debug, "player engine replaced")
    }
    #endif

    // MARK: 内部：命令

    /// 一次开播请求（`retry()` 重做用）。
    private nonisolated enum PlayRequest {
        case tracks([TrackItem], startIndex: Int)
        case station(StationItem)
        case stream(any PlaybackStreamProvider)
        case resume

        var logName: String {
            switch self {
            case .tracks: "play"
            case .station: "playStation"
            case .stream: "playStream"
            case .resume: "resume"
            }
        }
    }

    /// 继续播放当前曲目；冷启动恢复的队列先交给引擎（等待进行中的准备，或重新开始）。
    private func resume() async {
        let generation = beginPlaybackCommand()
        await refreshSubscriptionIfNeeded()
        guard isCurrent(generation) else { return }
        guard auth.isAuthorized else {
            fail(.notAuthorized, generation, .resume)
            return
        }
        while pendingRestore != nil {
            let preparation = restorePreparation ?? startRestorePreparation()
            do {
                try await preparation.value
            } catch is CancellationError {
                // 只有被更新的准备取代时才继续等；否则按取消处理，静默结束。
                guard isCurrent(generation) else { return }
                guard restorePreparation != nil else {
                    finishPlaybackCommand(generation)
                    return
                }
                continue
            } catch {
                fail(Self.playerError(from: error) ?? .unknown(AppLog.code(of: error)), generation, .resume)
                return
            }
            guard isCurrent(generation) else { return }
        }
        guard let entry = engine.state.currentEntry else {
            fail(.queueEmpty, generation, .resume)
            return
        }
        // 认得出的曲目做完整检查；认不出的（系统改动产生）只检查授权，交给引擎判断。
        if let track = entry.trackID.flatMap({ knownTracks[$0] }), let error = playabilityError(for: track) {
            fail(error, generation, .resume)
            return
        }
        do {
            try await engine.play()
            finishPlaybackCommand(generation)
        } catch {
            handlePlaybackError(error, generation, .resume)
        }
    }

    /// 暂停；正在进行的开播命令被放弃（不会再开播）。
    private func pause() {
        beginUserCommand()
        commandGeneration += 1
        loadingGeneration = nil
        engine.pause()
        refreshStatus()
    }

    private func insert(_ tracks: [TrackItem], at position: EngineInsertPosition) async {
        beginUserCommand()
        guard !tracks.isEmpty else { return }
        // 电台的歌曲由 Apple Music 安排：明确提示，不交给引擎（MusicKit 电台队列能否插入未验证）。
        guard currentStation == nil else {
            lastError = .stationQueueNotEditable
            log.error(.player, "insert failed: \(PlayerError.stationQueueNotEditable.logCode)")
            return
        }
        // 个性化流的下一首由提供者现场挑选：同样拒绝，提示按流的名称（“猜你喜欢播放中不能插队”）。
        if let session = stream, session.isEngaged {
            let error = PlayerError.streamQueueNotEditable(session.provider.title)
            lastError = error
            log.error(.player, "insert failed: \(error.logCode)")
            return
        }
        await refreshSubscriptionIfNeeded()
        let playable = tracks.filter { playability(of: $0) == .playable }
        guard !playable.isEmpty else {
            let error = playabilityError(for: tracks[0]) ?? .notPlayable
            lastError = error
            log.error(.player, "insert failed: \(error.logCode)")
            return
        }
        if pendingRestore != nil {
            insertIntoPendingRestore(playable, at: position)
            return
        }
        for track in playable { knownTracks[track.id] = track }
        do {
            try await engine.insert(playable, at: position)
        } catch {
            report(error, operation: "insert")
        }
    }

    /// 用户命令开始：之前的错误提示、失败状态、"上次播放"标记不再适用。
    private func beginUserCommand() {
        lastError = nil
        lastErrorStation = nil
        playbackFailure = nil
        isRestoredSnapshot = false
        refreshStatus()
    }

    /// 开播命令开始：取代进行中的开播命令，status 显示 loading。
    private func beginPlaybackCommand() -> Int {
        commandGeneration += 1
        loadingGeneration = commandGeneration
        failedRequest = nil
        beginUserCommand()
        return commandGeneration
    }

    private func isCurrent(_ generation: Int) -> Bool {
        generation == commandGeneration
    }

    private func finishPlaybackCommand(_ generation: Int) {
        guard loadingGeneration == generation else { return }
        loadingGeneration = nil
        refreshStatus()
    }

    /// 取消（被新操作取代、任务被取消）静默结束，其他错误记为失败。
    private func handlePlaybackError(_ error: any Error, _ generation: Int, _ request: PlayRequest) {
        if let playerError = Self.playerError(from: error) {
            fail(playerError, generation, request)
        } else {
            finishPlaybackCommand(generation)
        }
    }

    private func fail(_ error: PlayerError, _ generation: Int, _ request: PlayRequest) {
        guard isCurrent(generation) else { return }
        loadingGeneration = nil
        if case let .station(station) = request {
            lastErrorStation = station
        } else {
            lastErrorStation = nil
        }
        lastError = error
        failedRequest = request
        // 旧队列仍在播放时（例如新队列建立失败）只提示错误，状态仍是播放中。
        if !Self.isActive(engine.state.status) {
            playbackFailure = error
            // 继续播放失败：在播的条目按打断处理。
            if case .resume = request, activityEntryID != nil { onPlaybackActivity?(.interrupted) }
        }
        log.error(.player, "\(request.logName) failed: \(error.logCode)")
        refreshStatus()
    }

    /// 非开播命令失败：只记错误提示，取消静默忽略。
    private func report(_ error: any Error, operation: String) {
        guard let playerError = Self.playerError(from: error) else { return }
        lastErrorStation = nil
        lastError = playerError
        log.error(.player, "\(operation) failed: \(playerError.logCode)")
    }

    private func playabilityError(for track: TrackItem) -> PlayerError? {
        guard auth.isAuthorized else { return .notAuthorized }
        return switch playability(of: track) {
        case .playable: nil
        case .requiresSubscription: .subscriptionRequired
        case .unavailable: .notPlayable
        }
    }

    private func playabilityError(for station: StationItem) -> PlayerError? {
        guard auth.isAuthorized else { return .notAuthorized }
        return switch playability(of: station) {
        case .playable: nil
        case .requiresSubscription: .subscriptionRequired
        case .unavailable: .notPlayable
        }
    }

    /// 已授权但还没读到订阅状态（如刚启动）时先读一次：读到没有订阅就直接失败为 subscriptionRequired、不碰引擎；
    /// 读不到（如离线，状态为 unavailable）时按可播放交给引擎。
    private func refreshSubscriptionIfNeeded() async {
        guard auth.isAuthorized, auth.subscription == .unknown else { return }
        await auth.refresh()
    }

    private nonisolated static func playerError(from error: any Error) -> PlayerError? {
        switch error {
        case let error as PlayerError: error
        case is CancellationError: nil
        case let error as MusicDataError: PlayerError.from(error)
        default: .unknown(AppLog.code(of: error))
        }
    }

    private nonisolated static func isActive(_ status: EngineStatus) -> Bool {
        status == .playing || status == .seeking
    }

    // MARK: 内部：引擎状态 → 界面状态

    private func attach(_ engine: any PlaybackEngine) {
        engine.onStateChange = { [weak self] state in
            self?.apply(state)
        }
    }

    private func apply(_ state: EngineState) {
        let previousStatus = lastEngineStatus
        let previousEntryID = lastEngineEntryID
        let previousPosition = position
        lastEngineStatus = state.status
        lastEngineEntryID = state.currentEntryID
        let wasActive = previousStatus.map(Self.isActive) ?? false
        let isActive = Self.isActive(state.status)

        if !state.entries.isEmpty, pendingRestore != nil {
            // 引擎已有队列（恢复准备完成，或用户开了新队列）：从此以引擎为准。
            discardPendingRestore()
        }
        updateStation(pendingRestore == nil ? state.station : nil)
        if pendingRestore != nil {
            showPendingRestore()
        } else {
            showEngineQueue(state)
            if state.currentEntryID != previousEntryID {
                playbackFailure = nil
            }
            if isActive || state.status != previousStatus || state.currentEntryID != previousEntryID {
                adoptEngineTime()
            }
        }
        if isActive, !wasActive {
            // 开始播放（含锁屏、控制中心发起的）：之前的失败与"上次播放"标记不再适用。
            lastError = nil
            lastErrorStation = nil
            playbackFailure = nil
            isRestoredSnapshot = false
        }
        refreshStatus()
        updateProgressTimer()
        schedulePersistIfQueueChanged()
        if wasActive, !isActive {
            // 暂停、打断、播完：保存当时的进度。
            schedulePersist()
        }
        if pendingRestore == nil {
            reportActivity(wasActive: wasActive, state: state)
            syncStream(wasActive: wasActive, lastPosition: previousPosition)
        }
    }

    /// 跟随引擎同步 `currentStation`。换成电台队列时删除已保存的快照、取消待保存：电台不做快照恢复，
    /// 冷启动不应恢复电台之前的队列；之后换回歌曲队列照常保存。
    private func updateStation(_ station: StationItem?) {
        guard currentStation != station else { return }
        currentStation = station
        guard station != nil else { return }
        persistDebounce?.cancel()
        persistDebounce = nil
        ownsSnapshot = true
        guard store.exists(forKey: .queueSnapshot) else { return }
        do {
            try store.remove(forKey: .queueSnapshot)
            log.info(.player, "station queue: snapshot removed")
        } catch {
            log.error(.player, "snapshot remove failed: \(AppLog.code(of: error))")
        }
    }

    // MARK: 内部：播放活动（收听日志）

    /// 引擎状态变化 → 播放活动（见 `PlaybackActivity`）。
    private func reportActivity(wasActive: Bool, state: EngineState) {
        guard Self.isActive(state.status), let entry = state.currentEntry else {
            guard wasActive else { return }
            switch state.status {
            case .paused:
                onPlaybackActivity?(.paused)
            case .interrupted:
                onPlaybackActivity?(.interrupted)
            case .stopped:
                // 只结束在播的条目；本 App 的切歌命令已经结束了它时（如切新列表途中引擎短暂停止）不发。
                guard activityEntryID != nil else { return }
                activityEntryID = nil
                onPlaybackActivity?(.stopped)
            case .playing, .seeking:
                break
            }
            return
        }
        let observed = activityEntryID
        guard entry.id != observed || !wasActive else { return }
        activityEntryID = entry.id
        let item = track(for: entry)
        let duration = entry.duration ?? item.duration
        if entry.id == observed {
            onPlaybackActivity?(.resumed(item, duration: duration))
        } else if wasActive, observed != nil {
            // 播放中换了条目，且不是本 App 的切歌命令（命令会先结束在播的条目）：自然播完，或锁屏 / 控制中心切歌。
            onPlaybackActivity?(.advanced(to: item, duration: duration))
        } else {
            onPlaybackActivity?(.started(item, duration: duration))
        }
    }

    /// 本 App 的切歌命令（交给引擎之前）：结束在播的条目并发出 `activity`；之后在播放的条目按 started 发出。
    private func endActivityEntry(with activity: PlaybackActivity) {
        guard activityEntryID != nil else { return }
        activityEntryID = nil
        onPlaybackActivity?(activity)
    }

    /// 切歌命令之后：引擎在播放、却还没有在播条目时发出 started——同一条目从头重播（"上一首"重播、队首的"上一首"、
    /// 单曲列表循环的"下一首"）引擎状态不变、不会回调；切歌失败时原条目继续播放。
    private func reportStartIfPlaying() {
        let state = engine.state
        guard activityEntryID == nil, Self.isActive(state.status), let entry = state.currentEntry else { return }
        activityEntryID = entry.id
        let item = track(for: entry)
        onPlaybackActivity?(.started(item, duration: entry.duration ?? item.duration))
    }

    private func showEngineQueue(_ state: EngineState) {
        let items = state.entries.map { QueueItem(entryID: $0.id, track: track(for: $0)) }
        let index = state.currentIndex
        setDisplay(
            queue: items,
            currentIndex: index,
            duration: index.flatMap { state.entries[$0].duration ?? items[$0].track.duration },
            repeatMode: state.repeatMode,
            shuffle: state.shuffle
        )
    }

    private func showPendingRestore() {
        guard let pending = pendingRestore else { return }
        let current = pending.entries[pending.currentIndex]
        setDisplay(
            queue: pending.entries.map(\.item),
            currentIndex: pending.currentIndex,
            duration: current.track?.duration ?? current.item.track.duration,
            repeatMode: pending.repeatMode,
            shuffle: pending.shuffle
        )
        setPosition(pending.position)
        refreshStatus()
        schedulePersistIfQueueChanged()
    }

    private func setDisplay(
        queue items: [QueueItem],
        currentIndex index: Int?,
        duration currentDuration: TimeInterval?,
        repeatMode mode: RepeatMode,
        shuffle enabled: Bool
    ) {
        if queue != items { queue = items }
        if currentIndex != index { currentIndex = index }
        let current = index.map { items[$0].track }
        if nowPlaying != current { nowPlaying = current }
        if duration != currentDuration { duration = currentDuration }
        if repeatMode != mode { repeatMode = mode }
        if shuffle != enabled { shuffle = enabled }
    }

    /// 引擎条目 → 曲目：认得出的用已知的 `TrackItem`；引擎报了歌曲 id 却没登记过的（系统重建队列后对不上等，F3）按这个 id
    /// 构造能收藏、能记收听日志的曲目（`unregisteredTrack`）；认不出来源的（电台推送，trackID 为 nil）用条目自己的显示信息
    /// 构造占位曲目（`unknownTrackPrefix`，不能收藏、不记收听日志、不写入快照）。
    private func track(for entry: EngineQueueEntry) -> TrackItem {
        if let trackID = entry.trackID {
            if let track = knownTracks[trackID] { return track }
            if let track = Self.unregisteredTrack(id: trackID, entry: entry) { return track }
        }
        let id = Self.unknownTrackPrefix + entry.id
        return TrackItem(
            id: id,
            // TrackRef 至少要一个 id；这里用条目 id 占位（这类曲目不写入快照）。
            ref: TrackRef(libraryId: id)!,
            title: entry.title,
            artistName: entry.subtitle ?? "",
            duration: entry.duration,
            artwork: entry.artwork,
            source: .catalog
        )
    }

    /// 引擎报来、没登记过的歌曲 id → 曲目，显示信息取自条目。`i.` 开头为资料库 id，否则为曲库 id（与 `MusicKitRepository` 一致）；
    /// id 为空时为 nil。
    private nonisolated static func unregisteredTrack(id: String, entry: EngineQueueEntry) -> TrackItem? {
        let isLibrary = id.hasPrefix("i.")
        guard let ref = isLibrary ? TrackRef(libraryId: id) : TrackRef(catalogId: id) else { return nil }
        return TrackItem(
            id: id,
            ref: ref,
            title: entry.title,
            artistName: entry.subtitle ?? "",
            duration: entry.duration,
            artwork: entry.artwork,
            source: isLibrary ? .library : .catalog
        )
    }

    private func refreshStatus() {
        let newStatus: PlayerStatus
        if loadingGeneration != nil {
            newStatus = .loading
        } else {
            switch engine.state.status {
            case .playing, .seeking:
                newStatus = .playing
            case .interrupted:
                newStatus = .interrupted
            case .paused, .stopped:
                if let playbackFailure {
                    newStatus = .failed(playbackFailure)
                } else {
                    newStatus = queue.isEmpty ? .idle : .paused
                }
            }
        }
        if status != newStatus { status = newStatus }
    }

    private func setPosition(_ value: TimeInterval) {
        let clamped = value.isFinite ? max(0, value) : 0
        if position != clamped { position = clamped }
    }

    /// 从引擎读取进度（`playbackTime` 不在引擎状态里，跳转、重播不会触发回调）。
    private func syncPosition() {
        guard pendingRestore == nil else { return }
        adoptEngineTime()
    }

    /// 用引擎的进度更新 `position`。有待确认的 seek（`seekHold`，UI1）时：引擎进度追上目标、或换了条目才采用；
    /// 没在播放时一直显示目标（有的引擎暂停中、开播前读回旧值）；播放中显示按刷新次数前进的目标，等 `seekConfirmTicks`
    /// 次刷新仍没追上就从当前显示的位置重发一次 seek，再没追上就改用引擎的进度——不会因为一次没生效一直卡住。
    /// SEEK2：引擎还有没发出的目标（`hasPendingSeek`，快速连拖被合并）时，读回的进度只可能来自更早的目标：
    /// 不据此确认，也不计入重发前的等待（重发只针对已交给播放器的最新目标）。
    private func adoptEngineTime(isTick: Bool = false) {
        let time = engine.playbackTime
        guard var hold = seekHold else {
            setPosition(time)
            return
        }
        let state = engine.state
        let isActive = Self.isActive(state.status)
        let elapsed = isActive ? Double(hold.ticks) * Self.progressSeconds : 0
        let enginePending = engine.hasPendingSeek
        let caughtUp = !enginePending
            && time >= hold.target - Self.seekTolerance && time <= hold.target + elapsed + Self.seekTolerance
        if state.currentEntryID != hold.entryID || caughtUp {
            seekHold = nil
            setPosition(time)
            return
        }
        guard isActive, isTick else {
            setPosition(hold.target + elapsed)
            return
        }
        hold.ticks += 1
        if !enginePending || hold.ticks > Self.seekConfirmTicks * 2 {
            hold.waitTicks += 1
        }
        let expected = hold.target + Double(hold.ticks) * Self.progressSeconds
        guard hold.waitTicks >= Self.seekConfirmTicks else {
            seekHold = hold
            setPosition(expected)
            return
        }
        if hold.hasRetried {
            log.error(.player, "seek not confirmed by engine")
            seekHold = nil
            setPosition(time)
            return
        }
        log.info(.player, "seek not confirmed, retrying")
        let retryTarget = duration.map { min(expected, $0) } ?? expected
        seekHold = SeekHold(target: retryTarget, entryID: hold.entryID, hasRetried: true)
        setPosition(retryTarget)
        engine.seek(to: retryTarget)
    }

    /// 当前进度：播放中直接读引擎（等待引擎确认 seek 时用显示的目标），其他时候用显示的进度（暂停时两者一致）。
    private var currentTime: TimeInterval {
        Self.isActive(engine.state.status) && seekHold == nil ? engine.playbackTime : position
    }

    // MARK: 内部：进度计时

    private func updateProgressTimer() {
        guard Self.isActive(engine.state.status) else {
            progressTick?.cancel()
            progressTick = nil
            tickCount = 0
            return
        }
        guard progressTick == nil else { return }
        progressTick = scheduler.schedule(after: Self.progressInterval) { [weak self] in
            self?.progressTickFired()
        }
    }

    private func progressTickFired() {
        progressTick = nil
        tickCount += 1
        let tick = tickCount
        adoptEngineTime(isTick: true)
        if tick % Self.calibrationTicks == 0 {
            engine.refreshState()
        }
        if tick % Self.persistTicks == 0, Self.isActive(engine.state.status) {
            persistNow()
        }
        updateProgressTimer()
    }

    /// 等待引擎确认的 seek（UI1）。
    private nonisolated struct SeekHold {
        let target: TimeInterval
        /// 发出 seek 时引擎的当前条目；换了条目即作废。
        let entryID: String?
        /// 播放中已等待的进度刷新次数。
        var ticks = 0
        /// 其中引擎已把目标交给播放器之后的次数（SEEK2）：据此决定重发、放弃。
        var waitTicks = 0
        var hasRetried = false
    }

    /// 用户的一次 seek（UI1）。`entryID`：待恢复队列的条目 id，或引擎条目 id。
    private nonisolated struct UserSeek {
        let serial: Int
        let time: TimeInterval
        let entryID: String
    }

    // MARK: 内部：冷启动恢复

    /// 冷启动恢复、还没交给引擎的队列。
    private nonisolated struct PendingRestore {
        var entries: [PendingEntry]
        /// 当前条目（`entries` 非空，总是有效下标）。
        var currentIndex: Int
        var position: TimeInterval
        var shuffle: Bool
        var repeatMode: RepeatMode
    }

    private nonisolated struct PendingEntry {
        /// 界面显示的条目：快照里的显示信息，或之后插入的曲目。
        let item: QueueItem
        /// 解析出的可播放曲目；解析不到或不可播放时为 nil。
        var track: TrackItem?
        /// 是否已解析（之后插入的曲目一开始就是）。
        var isResolved: Bool
    }

    private func makePendingItem(_ track: TrackItem) -> QueueItem {
        pendingSerial += 1
        return QueueItem(entryID: "\(Self.pendingEntryPrefix)\(pendingSerial)", track: track)
    }

    /// 快照条目 → 显示用的曲目（解析完成前的占位）。
    private nonisolated static func displayTrack(for entry: QueueSnapshot.Entry) -> TrackItem {
        let ref = entry.ref
        return TrackItem(
            id: ref.libraryId ?? ref.catalogId ?? ref.preferredKey,
            ref: ref,
            title: entry.title,
            artistName: entry.artistName ?? "",
            albumTitle: entry.albumTitle,
            duration: entry.durationSeconds,
            artwork: entry.artworkURL.map { .url($0) },
            source: ref.libraryId != nil ? .library : .catalog
        )
    }

    @discardableResult
    private func startRestorePreparation() -> Task<Void, any Error> {
        restoreGeneration += 1
        let generation = restoreGeneration
        let task = Task { [weak self] in
            guard let self else { throw CancellationError() }
            defer {
                if generation == self.restoreGeneration { self.restorePreparation = nil }
            }
            try await self.prepareRestore(generation: generation)
        }
        restorePreparation = task
        return task
    }

    /// 放弃进行中的恢复准备（不取消任务本身，它发现代数变了会自己放弃）。待恢复的队列保留。
    private func cancelRestorePreparation() {
        restoreGeneration += 1
        restorePreparation = nil
    }

    private func discardPendingRestore() {
        pendingRestore = nil
        cancelRestorePreparation()
    }

    /// 解析待恢复队列里的曲目并交给引擎准备（只准备不播放）。被取代时抛 `CancellationError`，失败抛 `PlayerError`。
    private func prepareRestore(generation: Int) async throws {
        do {
            guard auth.isAuthorized else { throw PlayerError.notAuthorized }
            guard let initial = pendingRestore else { throw CancellationError() }
            let unresolved = initial.entries.filter { !$0.isResolved }
            if !unresolved.isEmpty {
                let results: [TrackItem?]
                do {
                    results = try await repository.resolveTracks(unresolved.map(\.item.track.ref))
                } catch {
                    if let mapped = Self.playerError(from: error) { throw mapped }
                    throw CancellationError()
                }
                guard generation == restoreGeneration, var latest = pendingRestore else { throw CancellationError() }
                // 等待期间队列可能被编辑过：按条目 id 写回结果。
                var resolved: [String: TrackItem] = [:]
                for (offset, entry) in unresolved.enumerated() where offset < results.count {
                    if let track = results[offset], track.isPlayable { resolved[entry.item.entryID] = track }
                }
                let requested = Set(unresolved.map(\.item.entryID))
                for index in latest.entries.indices where requested.contains(latest.entries[index].item.entryID) {
                    latest.entries[index].track = resolved[latest.entries[index].item.entryID]
                    latest.entries[index].isResolved = true
                }
                pendingRestore = latest
            }
            guard generation == restoreGeneration, let pending = pendingRestore else { throw CancellationError() }

            var tracks: [TrackItem] = []
            var trackIndexForEntry: [Int: Int] = [:]
            for (index, entry) in pending.entries.enumerated() {
                guard let track = entry.track else { continue }
                trackIndexForEntry[index] = tracks.count
                tracks.append(track)
            }
            guard !tracks.isEmpty else { throw PlayerError.notPlayable }
            // 当前曲目解析不到时从后面第一首能播的开头开始，后面都没有就用前面最近的一首。
            let start: Int
            var startPosition: TimeInterval = 0
            // 从待恢复队列的当前曲目开始时它的条目 id（识别 setQueue 进行中对它的 seek）。
            var startEntryID: String?
            if let index = trackIndexForEntry[pending.currentIndex] {
                start = index
                startPosition = pending.position
                startEntryID = pending.entries[pending.currentIndex].item.entryID
            } else if let index = ((pending.currentIndex + 1) ..< pending.entries.count).lazy
                .compactMap({ trackIndexForEntry[$0] }).first {
                start = index
            } else {
                start = tracks.count - 1
            }

            for track in tracks { knownTracks[track.id] = track }
            if engine.state.repeatMode != pending.repeatMode { engine.setRepeatMode(pending.repeatMode) }
            if engine.state.shuffle != pending.shuffle { engine.setShuffle(pending.shuffle) }
            let seekSerial = userSeekSerial
            try await engine.setQueue(tracks, startAt: start, position: startPosition)
            if pendingRestore != nil {
                discardPendingRestore()
                apply(engine.state)
            }
            if let late = lastUserSeek, late.serial > seekSerial, let currentID = engine.state.currentEntry?.id,
               late.entryID == startEntryID || late.entryID == currentID {
                // setQueue 进行中用户拖过进度（UI1）：setQueue 用的是之前的进度，队列交给引擎后补一次。
                seekEngine(to: late.time)
            } else if !Self.isActive(engine.state.status), startPosition > 0 {
                // 有的引擎开播前读不到设置好的进度：引擎报告追上之前显示要求的进度（开播时引擎会补设）。
                seekHold = SeekHold(target: startPosition, entryID: engine.state.currentEntryID)
                adoptEngineTime()
            }
            log.info(.player, "restore prepared: \(tracks.count)/\(pending.entries.count) entries")
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            let mapped = Self.playerError(from: error) ?? .unknown(AppLog.code(of: error))
            log.error(.player, "restore failed: \(mapped.logCode)")
            throw mapped
        }
    }

    /// 待恢复队列里切歌（与引擎的队首、队尾规则一致）。
    private func stepPendingRestore(forward: Bool) {
        guard var pending = pendingRestore else { return }
        let count = pending.entries.count
        if forward {
            if pending.currentIndex + 1 < count {
                pending.currentIndex += 1
            } else if pending.repeatMode == .all {
                pending.currentIndex = 0
            }
        } else if pending.position <= Self.restartThreshold {
            if pending.currentIndex > 0 {
                pending.currentIndex -= 1
            } else if pending.repeatMode == .all {
                pending.currentIndex = count - 1
            }
        }
        pending.position = 0
        pendingRestore = pending
        showPendingRestore()
        schedulePersist()
    }

    private func insertIntoPendingRestore(_ tracks: [TrackItem], at position: EngineInsertPosition) {
        guard var pending = pendingRestore else { return }
        let newEntries = tracks.map { PendingEntry(item: makePendingItem($0), track: $0, isResolved: true) }
        switch position {
        case .next:
            pending.entries.insert(contentsOf: newEntries, at: pending.currentIndex + 1)
        case .last:
            pending.entries.append(contentsOf: newEntries)
        }
        pendingRestore = pending
        showPendingRestore()
    }

    /// SwiftUI `onMove` 语义的重排：`destination` 是移动前的插入位置。
    private nonisolated static func reordered<Element>(_ elements: [Element], moving source: IndexSet, to destination: Int) -> [Element] {
        let moving = IndexSet(source.filter { elements.indices.contains($0) })
        guard !moving.isEmpty else { return elements }
        let clamped = min(max(destination, 0), elements.count)
        var remaining: [Element] = []
        var moved: [Element] = []
        for (index, element) in elements.enumerated() {
            if moving.contains(index) {
                moved.append(element)
            } else {
                remaining.append(element)
            }
        }
        remaining.insert(contentsOf: moved, at: clamped - moving.count(in: 0 ..< clamped))
        return remaining
    }

    // MARK: 内部：个性化流

    /// 个性化流的一次会话（`play(stream:)` 到退出）。
    @MainActor
    private final class StreamSession {
        let serial: Int
        let provider: any PlaybackStreamProvider
        /// 引擎队列已换成这个流（`setQueue` 成功之后）；之前引擎里还是旧队列，引擎回调不归它管。
        var isEngaged = false
        /// 已通知开始（`trackDidStart`）、还没通知结束的引擎条目与曲目。
        var startedEntryID: String?
        var startedTrack: TrackItem?
        /// 进行中的预取。
        var fetch: Task<Void, Never>?
        /// 提供者上次返回 nil（或连续取不到能播的）：不再自动预取；点下一首、队列播完时再问一次。
        var isExhausted = false
        /// 队列播完时下一首还没取到：取到后接着播放，取不到就结束流模式并提示。
        var continuesWhenFetched = false

        init(serial: Int, provider: any PlaybackStreamProvider) {
            self.serial = serial
            self.provider = provider
        }
    }

    private var isStreamEngaged: Bool { stream?.isEngaged == true }

    /// 引擎当前条目之后是否还有待播的条目。
    private var hasUpcomingEntry: Bool {
        let state = engine.state
        guard let index = state.currentIndex else { return false }
        return index + 1 < state.entries.count
    }

    private func beginStream(_ provider: any PlaybackStreamProvider) -> StreamSession {
        streamSerial += 1
        let session = StreamSession(serial: streamSerial, provider: provider)
        stream = session
        return session
    }

    /// 引擎队列已换成这个流：显示流模式（`currentStream`），关掉随机与重复（下一首由提供者挑选），按引擎现状通知开始、预取。
    private func engageStream(_ session: StreamSession) {
        session.isEngaged = true
        currentStream = PlaybackStreamInfo(
            title: session.provider.title, isFetchingNext: false, queueNote: session.provider.queueNote,
            queueCaption: session.provider.queueCaption, scene: session.provider.scene
        )
        log.info(.player, "stream engaged (#\(session.serial))")
        if engine.state.shuffle { engine.setShuffle(false) }
        if engine.state.repeatMode != .off { engine.setRepeatMode(.off) }
        syncStream()
    }

    /// 退出流模式：通知在播（已通知开始）的那一首结束（`reason`，已播秒数取当前进度），放弃进行中的预取。不在流模式时不做事。
    private func exitStream(reason: PlaybackStreamEndReason) {
        guard let session = stream else { return }
        endStreamTrack(session, reason: reason, playedSeconds: currentTime)
        closeStream(session)
    }

    private func closeStream(_ session: StreamSession) {
        session.fetch?.cancel()
        session.fetch = nil
        if stream === session { stream = nil }
        if currentStream != nil { currentStream = nil }
        log.info(.player, "stream closed (#\(session.serial))")
    }

    /// 通知提供者在播的那一首结束；没有通知过开始的不报。
    private func endStreamTrack(_ session: StreamSession, reason: PlaybackStreamEndReason, playedSeconds: TimeInterval) {
        guard let track = session.startedTrack else { return }
        session.startedEntryID = nil
        session.startedTrack = nil
        session.provider.trackDidEnd(track, playedSeconds: max(0, playedSeconds), reason: reason)
    }

    /// 提供者没有更多：结束流模式并提示提供者的 `exhaustedError`（默认 `streamExhausted`“暂时没有更多可推荐的歌”，情境连续播放为 `sceneStreamExhausted`）。
    private func finishExhaustedStream(_ session: StreamSession) {
        log.info(.player, "stream exhausted")
        let error = session.provider.exhaustedError
        closeStream(session)
        lastErrorStation = nil
        lastError = error
    }

    /// 按引擎状态推进流（引擎回调与流的命令之后调用，可重复调用）：
    /// - 引擎自己换了条目（本 App 的切歌命令会先结束在播的那一首）：播放中按 finished（已播秒数取时长）、暂停中按 skipped 结束上一首；
    /// - 引擎在播放、当前条目还没通知开始：通知开始；
    /// - 队列播完（停在最后一首）：最后一首按 finished 结束，再向提供者要一首，取到就接着播，取不到就结束流模式并提示；
    /// - 引擎里没有待播：预取。
    /// `wasActive` / `lastPosition`：这次变化之前引擎是否在播放、显示的进度。
    private func syncStream(wasActive: Bool? = nil, lastPosition: TimeInterval? = nil) {
        guard let session = stream, session.isEngaged, pendingRestore == nil else { return }
        let state = engine.state
        let wasActive = wasActive ?? Self.isActive(state.status)
        let lastPosition = lastPosition ?? position
        if let startedID = session.startedEntryID, startedID != state.currentEntryID {
            let startedIndex = state.entries.firstIndex { $0.id == startedID }
            let entryDuration = startedIndex.flatMap { state.entries[$0].duration } ?? session.startedTrack?.duration
            if let startedIndex, let currentIndex = state.currentIndex, currentIndex < startedIndex {
                // 回到了之前的条目（锁屏 / 控制中心的“上一首”）：与本 App 的“上一首”相同，按 stopped。
                endStreamTrack(session, reason: .stopped, playedSeconds: lastPosition)
            } else if wasActive {
                endStreamTrack(session, reason: .finished, playedSeconds: entryDuration ?? lastPosition)
            } else {
                endStreamTrack(session, reason: .skipped, playedSeconds: lastPosition)
            }
        }
        if session.startedEntryID == nil, Self.isActive(state.status), let entry = state.currentEntry {
            let item = track(for: entry)
            session.startedEntryID = entry.id
            session.startedTrack = item
            session.provider.trackDidStart(item)
        }
        if state.status == .stopped, !hasUpcomingEntry, let startedID = session.startedEntryID, startedID == state.currentEntryID {
            let entryDuration = state.currentEntry?.duration ?? session.startedTrack?.duration
            endStreamTrack(session, reason: .finished, playedSeconds: entryDuration ?? lastPosition)
            session.continuesWhenFetched = true
            prefetchIfNeeded(session, force: true)
            return
        }
        prefetchIfNeeded(session)
    }

    /// 流模式的“下一首”：引擎里没有待播时先等下一首（进行中的预取，或现在再问一次）；提供者没有更多时
    /// 暂停在当前这首、按 skipped 结束它，退出流模式并提示。
    private func skipStreamToNext(_ session: StreamSession) async {
        if !hasUpcomingEntry, let fetch = prefetchIfNeeded(session, force: true) {
            await fetch.value
            guard stream === session else { return }
        }
        guard hasUpcomingEntry else {
            let played = currentTime
            engine.pause()
            endStreamTrack(session, reason: .skipped, playedSeconds: played)
            finishExhaustedStream(session)
            return
        }
        endActivityEntry(with: .skippedToNext)
        endStreamTrack(session, reason: .skipped, playedSeconds: currentTime)
        seekHold = nil
        do {
            try await engine.skipToNext()
        } catch {
            report(error, operation: "skipToNext")
        }
        reportStartIfPlaying()
        syncPosition()
        syncStream()
    }

    /// 引擎里没有待播时向提供者要下一首（同一时间只有一次），返回进行中的预取。提供者返回过 nil 后不再自动要；
    /// `force`（点下一首、队列播完）时再问一次（提供者听过新反馈后可能又有了）。
    @discardableResult
    private func prefetchIfNeeded(_ session: StreamSession, force: Bool = false) -> Task<Void, Never>? {
        guard session.isEngaged, stream === session else { return nil }
        if let fetch = session.fetch { return fetch }
        guard !hasUpcomingEntry, force || !session.isExhausted else { return nil }
        if currentStream?.isFetchingNext == false { currentStream?.isFetchingNext = true }
        let task = Task { [weak self] () -> Void in
            guard let self else { return }
            await self.fetchNextStreamTrack(session)
        }
        session.fetch = task
        return task
    }

    /// 向提供者要下一首并追加到引擎队列末尾。返回的曲目不可播放、加入引擎失败时再要，最多 `streamFetchAttempts` 次；
    /// 提供者返回 nil 或都没成功记为没有更多。队列已播完（`continuesWhenFetched`）时：取到了就接着播，否则结束流模式并提示。
    private func fetchNextStreamTrack(_ session: StreamSession) async {
        var appended = false
        attempts: for _ in 0 ..< Self.streamFetchAttempts {
            let next = await session.provider.nextTrack()
            guard stream === session, !Task.isCancelled else { return }
            guard let next else { break attempts }
            guard playability(of: next) == .playable else {
                log.error(.player, "stream track not playable")
                continue
            }
            knownTracks[next.id] = next
            do {
                try await engine.insert([next], at: .last)
                guard stream === session else { return }
                appended = true
                break attempts
            } catch is CancellationError {
                return
            } catch {
                guard stream === session else { return }
                log.error(.player, "stream insert failed: \(AppLog.code(of: error))")
            }
        }
        session.fetch = nil
        session.isExhausted = !appended
        if currentStream?.isFetchingNext == true { currentStream?.isFetchingNext = false }
        guard session.continuesWhenFetched else { return }
        session.continuesWhenFetched = false
        guard appended else {
            finishExhaustedStream(session)
            return
        }
        // 流的延续（等同引擎自己播到下一首）：从停下的最后一首换到新加的这首接着播放。用户已经重新开播（重播最后一首）时留作待播。
        guard !Self.isActive(engine.state.status), hasUpcomingEntry else { return }
        do {
            try await engine.skipToNext()
            guard stream === session else { return }
            try await engine.play()
        } catch {
            report(error, operation: "streamContinue")
        }
    }

    // MARK: 内部：持久化

    /// 决定"队列或当前曲目是否变了"的值。
    private nonisolated struct PersistKey: Equatable {
        var entryIDs: [String] = []
        var currentIndex: Int?
        var repeatMode: RepeatMode = .off
        var shuffle = false
    }

    private func schedulePersistIfQueueChanged() {
        let key = PersistKey(entryIDs: queue.map(\.entryID), currentIndex: currentIndex, repeatMode: repeatMode, shuffle: shuffle)
        guard key != lastPersistKey else { return }
        lastPersistKey = key
        schedulePersist()
    }

    /// 去抖保存（`persistDelay` 内的多次变化只保存一次）。
    private func schedulePersist() {
        persistDebounce?.cancel()
        persistDebounce = scheduler.schedule(after: Self.persistDelay) { [weak self] in
            guard let self else { return }
            self.persistDebounce = nil
            self.persistNow()
        }
    }

    private func makeSnapshot() -> QueueSnapshot? {
        let items: [QueueItem]
        let current: Int?
        let time: TimeInterval
        if let pending = pendingRestore {
            items = pending.entries.map(\.item)
            current = pending.currentIndex
            time = pending.position
        } else if isStreamEngaged, let index = currentIndex, queue.indices.contains(index) {
            // 个性化流只存当前一首（不存预取的待播与播过的）：冷启动恢复为普通单曲，不恢复流模式（提供者不写入快照）。
            items = [queue[index]]
            current = 0
            time = currentTime
        } else {
            items = queue
            current = currentIndex
            time = currentTime
        }
        var entries: [QueueSnapshot.Entry] = []
        var snapshotIndex: Int?
        for (index, item) in items.enumerated() where !Self.isUnknown(item.track) {
            if index == current { snapshotIndex = entries.count }
            entries.append(Self.snapshotEntry(for: item.track))
        }
        guard !entries.isEmpty else { return nil }
        var snapshotPosition = time
        if snapshotIndex == nil, let current {
            // 当前曲目来源不明（不写入快照）：从它后面的第一首开头恢复。
            snapshotIndex = min(items[..<current].count(where: { !Self.isUnknown($0.track) }), entries.count - 1)
            snapshotPosition = 0
        }
        return QueueSnapshot(
            entries: entries,
            currentIndex: snapshotIndex,
            positionSeconds: snapshotPosition,
            shuffle: shuffle,
            repeatMode: repeatMode
        ).normalized()
    }

    private nonisolated static func isUnknown(_ track: TrackItem) -> Bool {
        track.id.hasPrefix(unknownTrackPrefix)
    }

    private nonisolated static func snapshotEntry(for track: TrackItem) -> QueueSnapshot.Entry {
        QueueSnapshot.Entry(
            ref: track.ref,
            title: track.title,
            artistName: track.artistName.isEmpty ? nil : track.artistName,
            albumTitle: track.albumTitle,
            durationSeconds: track.duration,
            artworkURL: artworkURL(for: track.artwork)
        )
    }

    /// 只保存能直接下载的封面地址（MusicKit 资料库封面可能是只有 ArtworkImage 能用的地址）。
    private nonisolated static func artworkURL(for artwork: ArtworkSource?) -> URL? {
        let url: URL? = switch artwork {
        case let .url(value)?: value
        case let .musicKit(value)?: value.url(width: 600, height: 600)
        case .placeholder?, nil: nil
        }
        guard let url, url.scheme == "https" || url.scheme == "http" else { return nil }
        return url
    }
}
