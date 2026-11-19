import AVFAudio
import Combine
import Foundation
import MediaPlayer
import MusicKit
import MusicMateCore

// 注意：AVFAudio 会带入 AudioToolbox 的同名类型 `MusicPlayer`，本文件一律写全称 `MusicKit.MusicPlayer`。

/// 基于 `ApplicationMusicPlayer.shared` 的播放引擎（正式运行用）。
///
/// - 不注册 `MPRemoteCommandCenter`：`ApplicationMusicPlayer` 自带"正在播放"信息和远程控制
///   （锁屏、控制中心、耳机线控、CarPlay），系统直接操作播放器。需要在真机上确认（M0 验证项）。
/// - 外部引起的变化（远程控制、来电或 Siri 打断、耳机拔出、蓝牙断开、播完自动下一首）
///   通过订阅播放器 `state` 与 `queue` 的 `objectWillChange` 得知。它在值变化"之前"触发，
///   所以先切回主线程、再在下一轮主循环读取新值；同一轮里的多次通知合并成一次读取。
/// - 另外监听 AVAudioSession 的中断与路由变化通知，只用来触发 `refreshState()`：
///   不自动续播、不改音量，中断结束后是否恢复交给系统。
/// - 播放器在第一次用到时才创建并开始监听：单元测试和冷启动时不碰 MusicKit。
@MainActor
final class MusicKitPlaybackEngine: PlaybackEngine {
    private(set) var state = EngineState.empty
    var onStateChange: ((EngineState) -> Void)?

    var playbackTime: TimeInterval { cachedPlayer?.playbackTime ?? 0 }

    private let resolver: any MusicKitItemResolving
    private let log: AppLog
    private var cachedPlayer: ApplicationMusicPlayer?

    /// 队列条目 id → `TrackItem.id`。
    private var entryTrackIDs: [String: String] = [:]
    /// 歌曲 id → `TrackItem.id`。系统重建队列后条目 id 可能变化，用它兜底。
    private var itemTrackIDs: [MusicItemID: String] = [:]

    /// 每次 `setQueue` 加一；进行中的 `setQueue` / `insert` 发现它变了就放弃（抛 `CancellationError`）。
    private var queueGeneration = 0
    /// 要求的起始进度（`setQueue` 的 position，或没在播放时的 `seek`）：准备好后设置一次；开播后与要求不一致
    /// （被重置、暂停中设置的没被采用）再补设一次，见 `applyPendingStartIfNeeded`。
    private var pendingStart: PendingStart?
    /// 连续 seek 的串行化与合并（SEEK2）：同一时间只有一个进行中的设置，最后一次为准。
    private let seekSequencer: SeekSequencer
    /// `play()` 进行中：期间的状态刷新不处理 `pendingStart`（由 `play()` 在开播后处理）。
    private var isStartingPlayback = false
    /// 当前队列对应的电台（`setQueue(station:)` 建立，换成歌曲队列时清除），写入 `state.station`。
    private var queueStation: StationItem?

    private var stateObservation: AnyCancellable?
    private var queueObservation: AnyCancellable?
    private weak var observedQueue: ApplicationMusicPlayer.Queue?
    private var audioSessionObservations: [AnyCancellable] = []
    private var isRefreshScheduled = false

    private struct PendingStart {
        let itemID: MusicItemID
        let time: TimeInterval
    }

    /// 开播后进度与要求的起始进度相差在这个范围内视为已生效。
    nonisolated static let startTolerance: TimeInterval = 1

    init(resolver: any MusicKitItemResolving, log: AppLog) {
        self.resolver = resolver
        self.log = log
        seekSequencer = SeekSequencer(timing: .musicKit, scheduler: TaskPlayerScheduler(), log: log)
        seekSequencer.host = self
    }

    var hasPendingSeek: Bool { seekSequencer.hasPendingTarget }

    // MARK: 播放命令

    func setQueue(_ items: [TrackItem], startAt startIndex: Int, position: TimeInterval) async throws {
        guard !items.isEmpty else { throw PlayerError.queueEmpty }
        queueGeneration += 1
        let generation = queueGeneration
        let start = min(max(startIndex, 0), items.count - 1)
        guard items[start].isPlayable else { throw PlayerError.notPlayable }

        let songs = try await resolve(items, operation: "setQueue")
        try ensureCurrent(generation)

        var entries: [MusicKit.MusicPlayer.Queue.Entry] = []
        var startEntry: MusicKit.MusicPlayer.Queue.Entry?
        var entryMap: [String: String] = [:]
        var itemMap: [MusicItemID: String] = [:]
        for (index, (item, song)) in zip(items, songs).enumerated() {
            guard let song else { continue }
            let entry = MusicKit.MusicPlayer.Queue.Entry(song)
            entries.append(entry)
            Self.register(item, entryID: entry.id, songID: song.id, entries: &entryMap, items: &itemMap)
            if index == start { startEntry = entry }
        }
        guard let startEntry, let startSong = songs[start] else {
            log.error(.player, "setQueue failed: start item not resolvable")
            throw PlayerError.notPlayable
        }

        let player = self.player
        // 先停下再替换，保证 setQueue 不会让新队列自动开播。
        if player.state.playbackStatus == .playing {
            player.pause()
        }
        entryTrackIDs = entryMap
        itemTrackIDs = itemMap
        queueStation = nil
        pendingStart = position > 0 ? PendingStart(itemID: startSong.id, time: position) : nil
        seekSequencer.cancel()
        player.queue = ApplicationMusicPlayer.Queue(entries, startingAt: startEntry)
        observeQueue(of: player)
        log.info(.player, "setQueue: \(entries.count)/\(items.count) entries, start \(start)")

        do {
            try await Self.awaitPrepareToPlay(player)
        } catch {
            refreshState()
            throw mapped(error, operation: "prepareToPlay")
        }
        // 队列已经换了：只在被更新的 setQueue 取代时放弃，单纯的任务取消仍把起始进度设好。
        guard generation == queueGeneration else { throw CancellationError() }
        if position > 0 {
            player.playbackTime = position
            // 紧接着的 seek 与它保持间隔、等它生效（SEEK2）。
            seekSequencer.noteApplied(seekTarget(position, in: player))
        }
        refreshState()
    }

    /// 电台：经 `resolver.station(for:)` 取回 MusicKit 的 `Station`，`queue = [station]`。之后的条目由 Apple Music 推送，
    /// 认不出来源（trackID 为 nil）。条目能否识别为歌曲、能否切歌及次数限制待真机验证（M0 C4）。
    func setQueue(station: StationItem) async throws {
        queueGeneration += 1
        let generation = queueGeneration
        guard station.isPlayable else { throw PlayerError.notPlayable }
        let resolved: Station
        do {
            resolved = try await resolver.station(for: station)
        } catch {
            throw mapped(error, operation: "setQueue(station)")
        }
        try ensureCurrent(generation)

        let player = self.player
        // 先停下再替换，保证不会自动开播。
        if player.state.playbackStatus == .playing {
            player.pause()
        }
        entryTrackIDs = [:]
        itemTrackIDs = [:]
        discardPendingSeeks()
        queueStation = station
        player.queue = ApplicationMusicPlayer.Queue(for: [resolved])
        observeQueue(of: player)
        log.info(.player, "setQueue: station (live: \(station.isLive))")

        do {
            try await Self.awaitPrepareToPlay(player)
        } catch {
            refreshState()
            throw mapped(error, operation: "prepareToPlay")
        }
        guard generation == queueGeneration else { throw CancellationError() }
        refreshState()
    }

    func play() async throws {
        let player = self.player
        guard hasQueue(player) else { throw PlayerError.queueEmpty }
        isStartingPlayback = true
        defer { isStartingPlayback = false }
        do {
            if !player.isPreparedToPlay {
                try await Self.awaitPrepareToPlay(player)
            }
            try await Self.awaitPlay(player)
        } catch {
            refreshState()
            throw mapped(error, operation: "play")
        }
        applyPendingStartIfNeeded(player)
        refreshState()
    }

    func pause() {
        guard let player = cachedPlayer else { return }
        player.pause()
        refreshState()
    }

    func skipToNext() async throws {
        let player = self.player
        guard hasQueue(player) else { throw PlayerError.queueEmpty }
        discardPendingSeeks()
        do {
            try await Self.awaitSkipToNextEntry(player)
        } catch {
            refreshState()
            throw mapped(error, operation: "skipToNext")
        }
        refreshState()
    }

    func skipToPrevious() async throws {
        let player = self.player
        guard hasQueue(player) else { throw PlayerError.queueEmpty }
        discardPendingSeeks()
        do {
            try await Self.awaitSkipToPreviousEntry(player)
        } catch {
            refreshState()
            throw mapped(error, operation: "skipToPrevious")
        }
        refreshState()
    }

    /// 直接设 `queue.currentEntry`：SDK 里 `MusicPlayer.Queue.currentEntry` 是 `{ get set }`（iOS 15+，见 sdk-api-notes）。
    /// 不用 `Queue(entries, startingAt:)` 重建——那会换掉整个队列对象（要重新订阅、重新 prepare，条目 id 可能重新生成，
    /// 已播过的条目也会丢），设 currentEntry 只换当前条目，原顺序与 id 不变（删除、排序依赖 id）。
    /// 正在播放时播放器直接播新条目、暂停时保持暂停（协调器随后 `play()`）。是否立即生效、锁屏信息是否跟着更新待真机（M0 P18）。
    func skipToEntry(id: String) throws {
        let queue = player.queue
        guard let entry = queue.entries.first(where: { $0.id == id }) else { throw QueueEditError.entryNotFound }
        guard queue.currentEntry?.id != id else { return }
        discardPendingSeeks()
        queue.currentEntry = entry
        refreshState()
    }

    func restartCurrentEntry() {
        guard let player = cachedPlayer else { return }
        discardPendingSeeks()
        player.restartCurrentEntry()
        refreshState()
    }

    /// 设置当前条目的进度（UI1、SEEK2）：
    /// - 经 `seekSequencer` 串行化：同一时间只有一个进行中的设置；期间到来的 seek 只保留最新目标，上一次设置生效
    ///   （读回的进度反映出来，最多等 1 s）且相隔至少 300 ms 后再设置最新目标——真机短时间内多次设置可能只采用第一次。
    /// - 没在播放时同样设置，并记为 `pendingStart`（总是最新目标）：暂停中设置的进度可能不被采用、或开播时被重置（M0 P6），
    ///   开播后（`play()`，或锁屏、控制中心开播后的状态刷新）与要求相差超过 `startTolerance` 就经 `seekSequencer` 补设一次。
    /// - 播放器还没准备好（`isPreparedToPlay == false`）时直接设置会被忽略：只准备一次，完成后设置此时最新的目标；
    ///   换了队列或条目就放弃。
    func seek(to time: TimeInterval) {
        guard let player = cachedPlayer, hasQueue(player) else { return }
        let target = max(0, time)
        if player.state.playbackStatus == .playing {
            pendingStart = nil
        } else {
            pendingStart = player.queue.currentEntry?.item.map { PendingStart(itemID: $0.id, time: target) }
        }
        seekSequencer.submit(seekTarget(target, in: player))
    }

    private func seekTarget(_ time: TimeInterval, in player: ApplicationMusicPlayer) -> SeekSequencer.Target {
        SeekSequencer.Target(time: time, entryID: player.queue.currentEntry?.id, queueGeneration: queueGeneration)
    }

    /// 换队列、切歌、重播：之前要求的进度都作废（`pendingStart` 与没发出的 seek）。
    private func discardPendingSeeks() {
        pendingStart = nil
        seekSequencer.cancel()
    }

    func setRepeatMode(_ mode: RepeatMode) {
        player.state.repeatMode = Self.musicKitRepeatMode(mode)
        refreshState()
    }

    func setShuffle(_ enabled: Bool) {
        player.state.shuffleMode = Self.musicKitShuffleMode(enabled)
        refreshState()
    }

    // MARK: 队列编辑

    func insert(_ items: [TrackItem], at position: EngineInsertPosition) async throws {
        guard !items.isEmpty else { return }
        let generation = queueGeneration
        let songs = try await resolve(items, operation: "insert")
        try ensureCurrent(generation)

        var newEntries: [MusicKit.MusicPlayer.Queue.Entry] = []
        for (item, song) in zip(items, songs) {
            guard let song else { continue }
            let entry = MusicKit.MusicPlayer.Queue.Entry(song)
            newEntries.append(entry)
            Self.register(item, entryID: entry.id, songID: song.id, entries: &entryTrackIDs, items: &itemTrackIDs)
        }
        guard let first = newEntries.first else {
            log.error(.player, "insert failed: no playable items")
            throw PlayerError.notPlayable
        }

        let player = self.player
        do {
            if hasQueue(player) {
                try await Self.awaitInsert(newEntries, into: player.queue, position: Self.insertionPosition(position))
            } else {
                // 队列为空：直接建立新队列（仍然只准备、不播放）。
                discardPendingSeeks()
                queueStation = nil
                player.queue = ApplicationMusicPlayer.Queue(newEntries, startingAt: first)
                observeQueue(of: player)
                try await Self.awaitPrepareToPlay(player)
            }
        } catch {
            refreshState()
            throw mapped(error, operation: "insert")
        }
        log.info(.player, "insert: \(newEntries.count)/\(items.count) entries")
        refreshState()
    }

    func removeEntry(id: String) throws {
        let queue = player.queue
        var entries = queue.entries
        guard let index = entries.firstIndex(where: { $0.id == id }) else { throw QueueEditError.entryNotFound }
        guard queue.currentEntry?.id != id else { throw QueueEditError.cannotRemoveCurrentEntry }
        entries.remove(at: index)
        queue.entries = entries
        entryTrackIDs[id] = nil
        refreshState()
    }

    func moveEntry(id: String, toIndex index: Int) throws {
        let queue = player.queue
        var entries = queue.entries
        guard let from = entries.firstIndex(where: { $0.id == id }) else { throw QueueEditError.entryNotFound }
        let to = min(max(index, 0), entries.count - 1)
        guard to != from else { return }
        let entry = entries.remove(at: from)
        entries.insert(entry, at: to)
        queue.entries = entries
        refreshState()
    }

    // MARK: 状态

    func refreshState() {
        guard let player = cachedPlayer else { return }
        observeQueue(of: player)
        let queue = player.queue
        let playerState = player.state
        let newState = EngineState(
            status: Self.status(from: playerState.playbackStatus),
            entries: queue.entries.map { Self.engineEntry(from: $0, trackID: trackID(for: $0)) },
            currentEntryID: queue.currentEntry?.id,
            repeatMode: Self.repeatMode(from: playerState.repeatMode),
            shuffle: Self.shuffle(from: playerState.shuffleMode),
            station: queue.currentEntry == nil && queue.entries.isEmpty ? nil : queueStation
        )
        if newState.status == .playing, state.status != .playing, !isStartingPlayback, pendingStart != nil {
            // 不经 play() 开播（锁屏、控制中心、耳机）：同样补设要求的起始进度。
            applyPendingStartIfNeeded(player)
        }
        guard newState != state else { return }
        state = newState
        onStateChange?(newState)
    }

    // MARK: 内部

    /// 第一次用到时取 `ApplicationMusicPlayer.shared` 并开始监听。
    private var player: ApplicationMusicPlayer {
        if let cachedPlayer { return cachedPlayer }
        let player = ApplicationMusicPlayer.shared
        cachedPlayer = player
        startObserving(player)
        return player
    }

    private func startObserving(_ player: ApplicationMusicPlayer) {
        stateObservation = player.state.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.scheduleRefresh() }
        observeQueue(of: player)
        observeAudioSession()
    }

    /// 播放器的 `queue` 被整体替换后要重新订阅新的队列对象。
    private func observeQueue(of player: ApplicationMusicPlayer) {
        let queue = player.queue
        guard queue !== observedQueue else { return }
        observedQueue = queue
        queueObservation = queue.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.scheduleRefresh() }
    }

    /// 音频会话通知可能在后台线程发出：先在发出线程取出日志描述（`@Sendable`，不访问主线程状态），再切回主线程。
    private func observeAudioSession() {
        var names = [AVAudioSession.interruptionNotification, AVAudioSession.routeChangeNotification]
        if #available(iOS 27.0, *) {
            names += [AVAudioSession.didBecomeInactiveNotification, AVAudioSession.resumptionRecommendationNotification]
        }
        audioSessionObservations = names.map { name in
            NotificationCenter.default.publisher(for: name)
                .map { @Sendable notification in MusicKitPlaybackEngine.describeAudioSessionEvent(notification) }
                .receive(on: DispatchQueue.main)
                .sink { [weak self] event in
                    guard let self else { return }
                    log.info(.player, "audio session: \(event)")
                    scheduleRefresh()
                }
        }
    }

    /// 合并同一轮里的多次通知，在下一轮主循环读取（`objectWillChange` 在值变化之前触发）。
    private func scheduleRefresh() {
        guard !isRefreshScheduled else { return }
        isRefreshScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            isRefreshScheduled = false
            refreshState()
        }
    }

    private func trackID(for entry: MusicKit.MusicPlayer.Queue.Entry) -> String? {
        Self.trackID(
            entryID: entry.id, itemID: entry.item?.id, inStationQueue: queueStation != nil,
            entries: entryTrackIDs, items: itemTrackIDs
        )
    }

    /// 登记交给播放器的一首：条目 id 与歌曲的各个 id 都对到 `item.id`。系统重建队列后条目 id 会变，只能按条目里的歌曲认；
    /// 那首歌可能报解析出的歌曲 id，也可能报它的另一个 id（资料库 id ↔ 曲库 id），所以曲目自己的资料库 / 曲库 id 也登记（F3）。
    nonisolated static func register(
        _ item: TrackItem, entryID: String, songID: MusicItemID,
        entries: inout [String: String], items: inout [MusicItemID: String]
    ) {
        entries[entryID] = item.id
        for id in [item.ref.catalogId, item.ref.libraryId, item.id, songID.rawValue].compactMap({ $0 }) {
            items[MusicItemID(id)] = item.id
        }
    }

    /// 条目 → `TrackItem.id`：先按条目 id，再按条目里歌曲的 id。都对不上时：歌曲队列里报歌曲自己的 id（`i.` 开头为资料库 id，
    /// 否则为曲库 id），协调器据此当作能收藏、能记收听日志的歌曲（F3：原来报 nil，被当成电台推送的歌、不能收藏）；
    /// 电台推送的条目与没有歌曲的条目报 nil（认不出来源）。
    nonisolated static func trackID(
        entryID: String, itemID: MusicItemID?, inStationQueue: Bool,
        entries: [String: String], items: [MusicItemID: String]
    ) -> String? {
        if let id = entries[entryID] { return id }
        guard let itemID else { return nil }
        if let id = items[itemID] { return id }
        return inStationQueue ? nil : itemID.rawValue
    }

    private func hasQueue(_ player: ApplicationMusicPlayer) -> Bool {
        let queue = player.queue
        return queue.currentEntry != nil || !queue.entries.isEmpty
    }

    /// 被更新的 `setQueue` 取代、或调用方任务被取消时抛 `CancellationError`。
    private func ensureCurrent(_ generation: Int) throws {
        guard generation == queueGeneration, !Task.isCancelled else { throw CancellationError() }
    }

    /// 开播后进度与要求的起始进度相差超过 `startTolerance`（被重置、暂停中设置的没被采用；真机待复核 M0 P6 / UI1）时补设一次。
    private func applyPendingStartIfNeeded(_ player: ApplicationMusicPlayer) {
        guard let pending = pendingStart else { return }
        pendingStart = nil
        guard player.queue.currentEntry?.item?.id == pending.itemID,
              abs(player.playbackTime - pending.time) > Self.startTolerance else { return }
        log.info(.player, "start position re-applied after play")
        seekSequencer.submit(seekTarget(pending.time, in: player))
    }

    private func resolve(_ items: [TrackItem], operation: String) async throws -> [Song?] {
        do {
            return try await Self.resolveAligned(items, using: resolver)
        } catch {
            throw mapped(error, operation: operation)
        }
    }

    /// 把底层错误转成 `PlayerError` 并记日志；属于取消的返回 `CancellationError`。
    private func mapped(_ error: any Error, operation: String) -> any Error {
        guard let playerError = Self.mapError(error) else {
            log.debug(.player, "\(operation) cancelled")
            return CancellationError()
        }
        log.error(.player, "\(operation) failed: \(playerError.logCode) [\(AppLog.code(of: error))]")
        return playerError
    }

    // MARK: 调用 MusicKit 的异步方法

    // `ApplicationMusicPlayer` 与它的 `Queue`、`Queue.Entry` 都没有标注 Sendable，而这些 async 方法是 nonisolated 的：
    // 从主线程 await 时 Swift 6 会判定为"把非 Sendable 值送出主线程"。播放器是进程级单例，由 MusicKit 自己做线程同步，
    // 本类其余代码都只在主线程访问它；所以只在下面这几处用 `nonisolated(unsafe)` 声明这次传递是安全的，别处不要再绕过检查。

    private static func awaitPrepareToPlay(_ player: ApplicationMusicPlayer) async throws {
        nonisolated(unsafe) let player = player
        try await player.prepareToPlay()
    }

    private static func awaitPlay(_ player: ApplicationMusicPlayer) async throws {
        nonisolated(unsafe) let player = player
        try await player.play()
    }

    private static func awaitSkipToNextEntry(_ player: ApplicationMusicPlayer) async throws {
        nonisolated(unsafe) let player = player
        try await player.skipToNextEntry()
    }

    private static func awaitSkipToPreviousEntry(_ player: ApplicationMusicPlayer) async throws {
        nonisolated(unsafe) let player = player
        try await player.skipToPreviousEntry()
    }

    private static func awaitInsert(
        _ entries: [MusicKit.MusicPlayer.Queue.Entry],
        into queue: ApplicationMusicPlayer.Queue,
        position: MusicKit.MusicPlayer.Queue.EntryInsertionPosition
    ) async throws {
        nonisolated(unsafe) let queue = queue
        nonisolated(unsafe) let entries = entries
        try await queue.insert(entries, position: position)
    }

    // MARK: 解析（静态，便于测试）

    /// 把 `items` 解析成一一对应的 `Song?`：不可播放的条目不解析、直接为 `nil`，解析不到的也是 `nil`。
    /// 整批解析的结果数量对不上（有条目解析不到）时逐个再解析一次以对齐；解析器有缓存，已解析过的不会重复请求。
    static func resolveAligned(_ items: [TrackItem], using resolver: any MusicKitItemResolving) async throws -> [Song?] {
        let playable = items.filter(\.isPlayable)
        guard !playable.isEmpty else { return Array(repeating: nil, count: items.count) }
        let songs: [Song]
        do {
            songs = try await resolver.songs(for: playable)
        } catch MusicDataError.notFound {
            return Array(repeating: nil, count: items.count)
        }
        if songs.count == playable.count {
            var remaining = songs.makeIterator()
            return items.map { $0.isPlayable ? remaining.next() : nil }
        }
        var result: [Song?] = []
        result.reserveCapacity(items.count)
        for item in items {
            guard item.isPlayable else {
                result.append(nil)
                continue
            }
            try Task.checkCancellation()
            do {
                result.append(try await resolver.songs(for: [item]).first)
            } catch MusicDataError.notFound {
                result.append(nil)
            }
        }
        return result
    }

    // MARK: 映射（纯函数，便于测试）

    nonisolated static func status(from status: MusicKit.MusicPlayer.PlaybackStatus) -> EngineStatus {
        switch status {
        case .stopped: .stopped
        case .playing: .playing
        case .paused: .paused
        case .interrupted: .interrupted
        case .seekingForward, .seekingBackward: .seeking
        @unknown default: .paused
        }
    }

    /// MusicKit 的重复模式可能为 `nil`（尚未设置），按"不重复"处理。
    nonisolated static func repeatMode(from mode: MusicKit.MusicPlayer.RepeatMode?) -> RepeatMode {
        guard let mode else { return .off }
        switch mode {
        case .none: return .off
        case .one: return .one
        case .all: return .all
        @unknown default: return .off
        }
    }

    nonisolated static func musicKitRepeatMode(_ mode: RepeatMode) -> MusicKit.MusicPlayer.RepeatMode {
        switch mode {
        case .off: .none
        case .one: .one
        case .all: .all
        }
    }

    /// MusicKit 的随机模式可能为 `nil`（尚未设置），按"关闭"处理。
    nonisolated static func shuffle(from mode: MusicKit.MusicPlayer.ShuffleMode?) -> Bool {
        guard let mode else { return false }
        switch mode {
        case .off: return false
        case .songs: return true
        @unknown default: return true
        }
    }

    nonisolated static func musicKitShuffleMode(_ enabled: Bool) -> MusicKit.MusicPlayer.ShuffleMode {
        enabled ? .songs : .off
    }

    nonisolated static func insertionPosition(_ position: EngineInsertPosition) -> MusicKit.MusicPlayer.Queue.EntryInsertionPosition {
        switch position {
        case .next: .afterCurrentEntry
        case .last: .tail
        }
    }

    nonisolated static func engineEntry(from entry: MusicKit.MusicPlayer.Queue.Entry, trackID: String?) -> EngineQueueEntry {
        let duration: TimeInterval?
        switch entry.item {
        case .song(let song)?: duration = song.duration
        case .musicVideo(let video)?: duration = video.duration
        default: duration = nil
        }
        return EngineQueueEntry(
            id: entry.id,
            trackID: trackID,
            title: entry.title,
            subtitle: entry.subtitle,
            artwork: entry.artwork.map { .musicKit($0) },
            duration: duration
        )
    }

    /// 把底层错误归类为 `PlayerError`；返回 `nil` 表示属于取消，调用方应按取消处理。
    ///
    /// 播放器的错误多来自 `MPErrorDomain`；解析歌曲的错误来自数据层，复用 `MusicKitRepository.mapError`。
    /// 其他域（如 `MPMusicPlayerControllerErrorDomain`）按 `unknown("域#码")` 记下，真机上再细化。
    nonisolated static func mapError(_ error: any Error) -> PlayerError? {
        if let error = error as? PlayerError { return error }
        if error is CancellationError { return nil }
        let nsError = error as NSError
        if nsError.domain == MPErrorDomain {
            switch MPError.Code(rawValue: nsError.code) {
            case .permissionDenied: return .notAuthorized
            case .cloudServiceCapabilityMissing: return .subscriptionRequired
            case .networkConnectionFailed, .requestTimedOut: return .network
            case .notFound, .notSupported: return .notPlayable
            case .cancelled: return nil
            default: return .unknown("\(nsError.domain)#\(nsError.code)")
            }
        }
        return PlayerError.from(MusicKitRepository.mapError(error))
    }

    /// 音频会话通知 → 日志用的简短描述（只含事件类型与原因码）。
    nonisolated static func describeAudioSessionEvent(_ notification: Notification) -> String {
        let info = notification.userInfo ?? [:]
        switch notification.name {
        case AVAudioSession.interruptionNotification:
            let type = (info[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init(rawValue:))
            switch type {
            case .began?: return "interruption began"
            case .ended?: return "interruption ended"
            default: return "interruption"
            }
        case AVAudioSession.routeChangeNotification:
            let reason = (info[AVAudioSessionRouteChangeReasonKey] as? UInt).map(String.init) ?? "?"
            return "route change (reason \(reason))"
        default:
            return notification.name.rawValue
        }
    }
}

// MARK: - seek 串行化（SEEK2）

extension MusicKitPlaybackEngine: SeekSequencerHost {
    var seekNeedsPrepare: Bool { !player.isPreparedToPlay }

    func prepareForSeek() async throws {
        do {
            try await Self.awaitPrepareToPlay(player)
        } catch {
            let mappedError = mapped(error, operation: "seek prepareToPlay")
            refreshState()
            throw mappedError
        }
    }

    func applySeek(_ target: SeekSequencer.Target) -> Bool {
        guard let player = cachedPlayer, target.queueGeneration == queueGeneration,
              player.queue.currentEntry?.id == target.entryID else {
            log.debug(.player, "seek dropped: queue or entry changed")
            return false
        }
        player.playbackTime = target.time
        refreshState()
        return true
    }

    func isSeekSettled(at time: TimeInterval, elapsed: TimeInterval) -> Bool {
        guard let player = cachedPlayer else { return true }
        return SeekSequencer.isSettled(
            readback: player.playbackTime,
            target: time,
            elapsed: elapsed,
            isPlaying: player.state.playbackStatus == .playing,
            tolerance: Self.startTolerance
        )
    }
}
