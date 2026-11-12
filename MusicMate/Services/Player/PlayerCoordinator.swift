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
/// - 只有用户调用的 `play`、`togglePlayPause`、`retry` 会开始播放。冷启动恢复只准备队列，保持暂停。
/// - 冷启动恢复（`restoreFromSnapshot()`）先用快照里的显示信息填好队列，再在后台解析曲目、交给引擎准备。
///   交给引擎之前，切歌、跳转、队列编辑都只改本地的待恢复队列；用户点播放时（必要时重新解析）再开播。
/// - 队列或当前曲目变化（去抖 1 s）、暂停、跳转、播放中每 10 s、进入后台（`persistNow()`）时保存 `QueueSnapshot`；
///   队列清空时删除快照。
/// - 只读授权与订阅状态（`MusicAuthService`），不读取 Pro 状态。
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
    /// 队列来自冷启动恢复、且用户还没操作过时为 true（界面可标注"上次播放"）。
    private(set) var isRestoredSnapshot = false

    // MARK: 常量

    /// 播放中刷新进度的间隔。
    nonisolated static let progressInterval: Duration = .milliseconds(500)
    /// 每这么多次进度刷新（5 s）让引擎重新读取底层状态。
    nonisolated static let calibrationTicks = 10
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
    @ObservationIgnored private var persistDebounce: PlayerScheduledTask?
    @ObservationIgnored private var lastPersistKey = PersistKey()
    /// 本次运行是否已接管快照（恢复过或保存过）。接管前不删除快照，免得启动早期把上次的队列删掉。
    @ObservationIgnored private var ownsSnapshot = false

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

    /// 一首歌对当前账户是否可播：未授权或条目本身不可播放为 unavailable；曲库条目没有订阅
    /// （`canPlayCatalogContent == false`）时为 requiresSubscription；资料库条目（已购、已同步）不需要订阅。
    func playability(of track: TrackItem) -> Playability {
        guard auth.isAuthorized, track.isPlayable else { return .unavailable }
        if track.source == .catalog, !auth.canPlayCatalogContent { return .requiresSubscription }
        return .playable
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
        log.info(.player, "play: \(playable.count)/\(tracks.count) tracks, start \(playableStart)")
        do {
            try await engine.setQueue(playable, startAt: playableStart, position: 0)
            guard isCurrent(generation) else { return }
            try await engine.play()
            finishPlaybackCommand(generation)
        } catch {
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
        do {
            try await engine.skipToNext()
        } catch {
            report(error, operation: "skipToNext")
        }
        syncPosition()
    }

    /// 上一首：当前曲目已播超过 `restartThreshold` 秒时从头重播，否则切到上一首。
    func skipToPrevious() async {
        beginUserCommand()
        if pendingRestore != nil {
            stepPendingRestore(forward: false)
            return
        }
        if currentTime > Self.restartThreshold {
            engine.restartCurrentEntry()
            syncPosition()
            schedulePersist()
            return
        }
        do {
            try await engine.skipToPrevious()
        } catch {
            report(error, operation: "skipToPrevious")
        }
        syncPosition()
    }

    /// 跳到当前曲目的 `time` 秒（夹到 0…时长）。
    func seek(to time: TimeInterval) {
        beginUserCommand()
        var target = time.isFinite ? max(0, time) : 0
        if let duration { target = min(target, duration) }
        if var pending = pendingRestore {
            pending.position = target
            pendingRestore = pending
            setPosition(target)
        } else {
            guard engine.state.currentEntry != nil else { return }
            engine.seek(to: target)
            syncPosition()
        }
        schedulePersist()
    }

    /// 打开或关闭随机播放（当前曲目不动，其余打乱；关闭时恢复原顺序）。
    func toggleShuffle() {
        beginUserCommand()
        let enabled = !shuffle
        pendingRestore?.shuffle = enabled
        engine.setShuffle(enabled)
        if pendingRestore != nil { showPendingRestore() }
    }

    /// 重复模式按 不重复 → 列表循环 → 单曲循环 → 不重复 切换。
    func cycleRepeat() {
        beginUserCommand()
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

        let oldEngine = engine
        oldEngine.onStateChange = nil
        oldEngine.pause()

        engine = newEngine
        if let newRepository { repository = newRepository }
        knownTracks = [:]
        lastError = nil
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
        case resume

        var logName: String {
            switch self {
            case .tracks: "play"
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
        lastError = error
        failedRequest = request
        // 旧队列仍在播放时（例如新队列建立失败）只提示错误，状态仍是播放中。
        if !Self.isActive(engine.state.status) { playbackFailure = error }
        log.error(.player, "\(request.logName) failed: \(error.logCode)")
        refreshStatus()
    }

    /// 非开播命令失败：只记错误提示，取消静默忽略。
    private func report(_ error: any Error, operation: String) {
        guard let playerError = Self.playerError(from: error) else { return }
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

    /// 已授权但还没读到订阅状态（如刚启动）时先读一次，免得把订阅用户误判为需要订阅。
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
        lastEngineStatus = state.status
        lastEngineEntryID = state.currentEntryID
        let wasActive = previousStatus.map(Self.isActive) ?? false
        let isActive = Self.isActive(state.status)

        if !state.entries.isEmpty, pendingRestore != nil {
            // 引擎已有队列（恢复准备完成，或用户开了新队列）：从此以引擎为准。
            discardPendingRestore()
        }
        if pendingRestore != nil {
            showPendingRestore()
        } else {
            showEngineQueue(state)
            if state.currentEntryID != previousEntryID {
                playbackFailure = nil
            }
            if isActive || state.status != previousStatus || state.currentEntryID != previousEntryID {
                setPosition(engine.playbackTime)
            }
        }
        if isActive, !wasActive {
            // 开始播放（含锁屏、控制中心发起的）：之前的失败与"上次播放"标记不再适用。
            lastError = nil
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

    /// 引擎条目 → 曲目：认得出的用已知的 `TrackItem`，认不出的用条目自己的显示信息构造最小曲目。
    private func track(for entry: EngineQueueEntry) -> TrackItem {
        if let trackID = entry.trackID, let track = knownTracks[trackID] { return track }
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
        setPosition(engine.playbackTime)
    }

    /// 当前进度：播放中直接读引擎，其他时候用显示的进度（暂停时两者一致）。
    private var currentTime: TimeInterval {
        Self.isActive(engine.state.status) ? engine.playbackTime : position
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
        setPosition(engine.playbackTime)
        if tick % Self.calibrationTicks == 0 {
            engine.refreshState()
        }
        if tick % Self.persistTicks == 0, Self.isActive(engine.state.status) {
            persistNow()
        }
        updateProgressTimer()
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
            if let index = trackIndexForEntry[pending.currentIndex] {
                start = index
                startPosition = pending.position
            } else if let index = ((pending.currentIndex + 1) ..< pending.entries.count).lazy
                .compactMap({ trackIndexForEntry[$0] }).first {
                start = index
            } else {
                start = tracks.count - 1
            }

            for track in tracks { knownTracks[track.id] = track }
            if engine.state.repeatMode != pending.repeatMode { engine.setRepeatMode(pending.repeatMode) }
            if engine.state.shuffle != pending.shuffle { engine.setShuffle(pending.shuffle) }
            try await engine.setQueue(tracks, startAt: start, position: startPosition)
            if pendingRestore != nil {
                discardPendingRestore()
                apply(engine.state)
            }
            if !Self.isActive(engine.state.status) {
                // 有的引擎开播前读不到设置好的进度：显示上沿用要求的进度（开播时引擎会补设）。
                let time = engine.playbackTime
                setPosition(time > 0 || startPosition == 0 ? time : startPosition)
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
