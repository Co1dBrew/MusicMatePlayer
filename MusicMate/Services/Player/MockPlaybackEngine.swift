#if DEBUG_PANEL
import Foundation
import MusicMateCore

/// 内存里的假播放引擎：模拟器、预览、单元测试与调试面板用（只在 DEBUG_PANEL 下编译）。
///
/// - 计时器按 `tickInterval` 推进进度；单元测试关掉计时器（`autoAdvance: false`），用 `advance(by:)` 手动推进。
/// - 播完一首按重复规则处理：不重复时自动下一首、播完队尾停止；单曲循环从头再播；列表循环回到队首。
/// - 可注入故障：打断、耳机拔出 / 蓝牙断开、远程控制命令、下一次播放或建队列失败、解析耗时、seek 的真机语义
///   （落地耗时、乱序完成、节流，`simulateDeviceSeeks`）。
/// - 没有时长的歌曲按 `defaultTrackDuration` 计。不可播放的条目不进队列（与真实引擎一致）。
@MainActor
final class MockPlaybackEngine: PlaybackEngine {
    /// 模拟的远程控制命令（锁屏、控制中心、耳机线控）。
    nonisolated enum RemoteCommand: Hashable, Sendable {
        case play
        case pause
        case togglePlayPause
        case next
        case previous
    }

    nonisolated static let defaultTrackDuration: TimeInterval = 180

    private(set) var state = EngineState.empty
    /// 引擎报告的进度：一般就是实际进度；`seekReportsStaleTime` 时 seek 后先报告 seek 前的值（模拟真机，UI1）。
    var playbackTime: TimeInterval { staleTime ?? actualTime }
    /// 实际进度。改动时（播放推进、换曲、重播、新队列）不再报告旧值。
    private var actualTime: TimeInterval = 0 { didSet { staleTime = nil } }
    private var staleTime: TimeInterval?
    /// 模拟真机（UI1）：seek 后 `playbackTime` 仍报告 seek 前的值，直到播放推进（`advance(by:)`）、`play()` 或换曲。
    var seekReportsStaleTime = false
    private var failsNextSeek = false
    /// 每次 `seek(to:)` 收到的目标（含被 `failNextSeek()` 忽略的）：单测据此确认没有重发旧目标（SEEK2）。
    private(set) var seekRequests: [TimeInterval] = []
    /// 经 seek 串行化后交给（模拟的）底层播放器的目标，含被节流忽略的（SEEK2）。
    private(set) var playerSeekTargets: [TimeInterval] = []
    /// 模拟真机设置进度的语义（`simulateDeviceSeeks`）：计时器、各次设置的落地耗时（循环取用）、节流窗口。
    private var deviceSeekScheduler: (any PlayerScheduler)?
    private var seekLatencies: [Duration] = []
    private var seekLatencyIndex = 0
    private var seekThrottle: Duration?
    private var isSeekThrottled = false
    /// 与真机引擎相同的 seek 串行化与合并；默认不合并（每次立即设置），`simulateDeviceSeeks` 打开。
    private lazy var seekSequencer: SeekSequencer = {
        let sequencer = SeekSequencer(timing: .immediate, scheduler: TaskPlayerScheduler(), log: nil)
        sequencer.host = self
        return sequencer
    }()
    /// `setQueue(_:startAt:position:)` 被调用的次数（单测据此确认恢复准备已进行到 setQueue）。
    private(set) var setQueueCallCount = 0
    var onStateChange: ((EngineState) -> Void)?

    /// 计时器每次推进的秒数。
    let tickInterval: TimeInterval
    /// 计时器是否在播放时自动推进进度。
    var isAutoAdvanceEnabled: Bool {
        didSet { updateTimer() }
    }
    /// 模拟解析歌曲的耗时（`setQueue`、`insert`），用来测试取消与先后竞争。
    var resolveDelay: Duration = .zero

    private nonisolated struct Entry {
        let id: String
        let track: TrackItem
        /// 电台推送的条目报告 trackID 为 nil（与真实引擎一致：认不出来源）。
        var reportsTrackID = true
        /// 系统改动后报告的 trackID（`simulateReportedTrackID`），优先于上面的规则。
        var reportedTrackID: String?
    }

    /// 模拟系统改动了条目的来源：真实引擎在系统重建队列后对不上交给它的曲目时，报歌曲自己的 id（F3）。
    /// 之后第 `index` 条报告 `trackID`。
    func simulateReportedTrackID(_ trackID: String, forEntryAt index: Int) {
        guard entries.indices.contains(index) else { return }
        entries[index].reportedTrackID = trackID
        publish()
    }

    /// 电台模式（`setQueue(station:)` 之后、下一次建立歌曲队列之前）：当前条目之后总保留 `stationLookahead` 条，
    /// 切到后面时补新的，电台不会播完。
    private var station: StationItem?
    private var stationSerial = 0
    nonisolated static let stationLookahead = 2

    private var entries: [Entry] = []
    /// 队列非空时一定有当前条目（当前条目不能删除，所以队列不会被删空）。
    private var currentIndex: Int?
    private var status = EngineStatus.stopped
    private var repeatMode = RepeatMode.off
    private var isShuffled = false
    /// 打开随机播放前的顺序（条目 id），关闭时据此恢复；随机期间的插入、删除同步维护。
    private var unshuffledOrder: [String]?
    private var entrySerial = 0
    private var queueGeneration = 0
    private var random: SplitMix64
    private var pendingPlayError: PlayerError?
    private var pendingSetQueueError: PlayerError?
    private var timer: Task<Void, Never>?

    init(tickInterval: TimeInterval = 0.5, autoAdvance: Bool = true, shuffleSeed: UInt64 = 0x5EED_1234) {
        self.tickInterval = tickInterval
        self.isAutoAdvanceEnabled = autoAdvance
        self.random = SplitMix64(seed: shuffleSeed)
    }

    // MARK: 播放命令

    func setQueue(_ items: [TrackItem], startAt startIndex: Int, position: TimeInterval) async throws {
        setQueueCallCount += 1
        guard !items.isEmpty else { throw PlayerError.queueEmpty }
        queueGeneration += 1
        let generation = queueGeneration
        let start = min(max(startIndex, 0), items.count - 1)
        guard items[start].isPlayable else { throw PlayerError.notPlayable }
        try await simulateResolve()
        guard generation == queueGeneration else { throw CancellationError() }
        if let error = pendingSetQueueError {
            pendingSetQueueError = nil
            throw error
        }

        var newEntries: [Entry] = []
        var newCurrent = 0
        for (index, item) in items.enumerated() where item.isPlayable {
            if index == start { newCurrent = newEntries.count }
            newEntries.append(makeEntry(item))
        }
        station = nil
        seekSequencer.cancel()
        entries = newEntries
        currentIndex = newCurrent
        unshuffledOrder = nil
        if isShuffled { shuffleEntries() }
        actualTime = clamped(position, to: entries[currentIndex ?? 0].track)
        status = .paused
        updateTimer()
        publish()
    }

    /// 模拟电台：生成当前条目和之后 `stationLookahead` 条假曲目（每首 180 s，trackID 为 nil），只准备不播放。
    /// 不打乱（随机开关只记着）；`failNextSetQueue(with:)`、`resolveDelay` 照常生效。
    func setQueue(station: StationItem) async throws {
        queueGeneration += 1
        let generation = queueGeneration
        guard station.isPlayable else { throw PlayerError.notPlayable }
        try await simulateResolve()
        guard generation == queueGeneration else { throw CancellationError() }
        if let error = pendingSetQueueError {
            pendingSetQueueError = nil
            throw error
        }

        self.station = station
        seekSequencer.cancel()
        stationSerial = 0
        entries = []
        currentIndex = 0
        topUpStation()
        unshuffledOrder = nil
        actualTime = 0
        status = .paused
        updateTimer()
        publish()
    }

    func play() async throws {
        try performPlay()
    }

    func pause() {
        guard status == .playing || status == .interrupted || status == .seeking else { return }
        status = .paused
        updateTimer()
        publish()
    }

    func skipToNext() async throws {
        try performSkipToNext()
    }

    func skipToPrevious() async throws {
        try performSkipToPrevious()
    }

    /// 跳到条目的开头：播放中继续播放、暂停时保持暂停、停止时变为暂停；电台模式照常补足后面的条目。
    func skipToEntry(id: String) throws {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { throw QueueEditError.entryNotFound }
        guard index != currentIndex else { return }
        moveToEntry(at: index)
        topUpStation()
        updateTimer()
        publish()
    }

    func restartCurrentEntry() {
        guard currentIndex != nil else { return }
        seekSequencer.cancel()
        actualTime = 0
        publish()
    }

    func seek(to time: TimeInterval) {
        guard let currentIndex else { return }
        seekRequests.append(time)
        if failsNextSeek {
            failsNextSeek = false
            return
        }
        let target = clamped(time, to: entries[currentIndex].track)
        seekSequencer.submit(SeekSequencer.Target(time: target, entryID: entries[currentIndex].id, queueGeneration: queueGeneration))
    }

    var hasPendingSeek: Bool { seekSequencer.hasPendingTarget }

    /// 模拟真机设置进度的语义（SEEK2），计时都用 `scheduler`（单测传手动计时器）：
    /// - 每次交给播放器的设置过 `latencies`（依次循环取用）才落地，可让较早的设置较晚落地（乱序完成）；
    /// - `throttle` 不为 nil 时，上一次被采用的设置之后这段时间内的新设置被静默忽略（短时间内多次设置只采用第一次）；
    /// - `sequencing` 为 true 时打开与真机引擎相同的 seek 串行化与合并（`SeekSequencer.Timing.musicKit`），
    ///   为 false 时每次 seek 直接交给播放器（复现没有串行化时的问题）。
    func simulateDeviceSeeks(
        scheduler: any PlayerScheduler,
        latencies: [Duration],
        throttle: Duration?,
        sequencing: Bool = true
    ) {
        deviceSeekScheduler = scheduler
        seekLatencies = latencies
        seekLatencyIndex = 0
        seekThrottle = throttle
        seekSequencer.scheduler = scheduler
        seekSequencer.timing = sequencing ? .musicKit : .immediate
    }

    /// 模拟真机上没生效的 seek（如未准备好的播放器忽略 `playbackTime`，UI1）：下一次 `seek(to:)` 被静默忽略。
    func failNextSeek() {
        failsNextSeek = true
    }

    func setRepeatMode(_ mode: RepeatMode) {
        repeatMode = mode
        publish()
    }

    func setShuffle(_ enabled: Bool) {
        guard enabled != isShuffled else { return }
        isShuffled = enabled
        if enabled {
            shuffleEntries()
        } else {
            restoreUnshuffledOrder()
        }
        publish()
    }

    // MARK: 队列编辑

    func insert(_ items: [TrackItem], at position: EngineInsertPosition) async throws {
        guard !items.isEmpty else { return }
        let generation = queueGeneration
        try await simulateResolve()
        guard generation == queueGeneration else { throw CancellationError() }
        let newEntries = items.filter(\.isPlayable).map { makeEntry($0) }
        guard !newEntries.isEmpty else { throw PlayerError.notPlayable }
        let newIDs = newEntries.map(\.id)

        guard let current = currentIndex else {
            // 队列为空：直接建立新队列（仍然只准备、不播放）。
            station = nil
            entries = newEntries
            currentIndex = 0
            actualTime = 0
            status = .paused
            unshuffledOrder = isShuffled ? newIDs : nil
            publish()
            return
        }
        switch position {
        case .next:
            let currentID = entries[current].id
            entries.insert(contentsOf: newEntries, at: current + 1)
            if var order = unshuffledOrder {
                let at = order.firstIndex(of: currentID).map { $0 + 1 } ?? order.count
                order.insert(contentsOf: newIDs, at: at)
                unshuffledOrder = order
            }
        case .last:
            entries.append(contentsOf: newEntries)
            unshuffledOrder?.append(contentsOf: newIDs)
        }
        publish()
    }

    func removeEntry(id: String) throws {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { throw QueueEditError.entryNotFound }
        guard index != currentIndex else { throw QueueEditError.cannotRemoveCurrentEntry }
        entries.remove(at: index)
        if let current = currentIndex, index < current {
            currentIndex = current - 1
        }
        unshuffledOrder?.removeAll { $0 == id }
        publish()
    }

    func moveEntry(id: String, toIndex index: Int) throws {
        guard let from = entries.firstIndex(where: { $0.id == id }) else { throw QueueEditError.entryNotFound }
        let to = min(max(index, 0), entries.count - 1)
        guard to != from else { return }
        let currentID = currentIndex.map { entries[$0].id }
        let moved = entries.remove(at: from)
        entries.insert(moved, at: to)
        currentIndex = currentID.flatMap { id in entries.firstIndex { $0.id == id } }
        publish()
    }

    func refreshState() {
        publish()
    }

    // MARK: 模拟与故障注入

    /// 推进播放进度（只在播放中生效）。播完一首按重复规则处理，可一次跨过多首。
    func advance(by seconds: TimeInterval) {
        guard status == .playing, var index = currentIndex, seconds > 0 else { return }
        var time = actualTime + seconds
        while time >= Self.duration(of: entries[index].track) {
            time -= Self.duration(of: entries[index].track)
            if let station, repeatMode != .one {
                // 电台不会播完：总有下一首（不够时补）。
                if index + 1 >= entries.count { entries.append(makeStationEntry(station)) }
                index += 1
                continue
            }
            switch repeatMode {
            case .one:
                break
            case .all:
                index = (index + 1) % entries.count
            case .off:
                guard index + 1 < entries.count else {
                    // 播完队尾：停止，停在最后一首的开头。
                    currentIndex = index
                    actualTime = 0
                    status = .stopped
                    updateTimer()
                    publish()
                    return
                }
                index += 1
            }
        }
        currentIndex = index
        topUpStation()
        actualTime = time
        publish()
    }

    /// 模拟来电、Siri、闹钟等打断。开始时播放中 → `interrupted`；
    /// 结束时只有系统建议恢复（`shouldResume`）才继续播放，否则停在暂停（引擎不会自作主张续播）。
    func simulateInterruption(began: Bool, shouldResume: Bool = false) {
        if began {
            guard status == .playing else { return }
            status = .interrupted
        } else {
            guard status == .interrupted else { return }
            status = shouldResume ? .playing : .paused
        }
        updateTimer()
        publish()
    }

    /// 模拟拔出耳机或蓝牙断开：系统暂停播放。
    func simulateRouteDisconnect() {
        guard status == .playing || status == .interrupted else { return }
        status = .paused
        updateTimer()
        publish()
    }

    /// 模拟锁屏、控制中心、耳机线控发来的命令。系统不会把命令失败告诉 App，这里同样忽略错误，只体现在状态上。
    func simulateRemoteCommand(_ command: RemoteCommand) {
        switch command {
        case .play:
            try? performPlay()
        case .pause:
            pause()
        case .togglePlayPause:
            if status == .playing {
                pause()
            } else {
                try? performPlay()
            }
        case .next:
            try? performSkipToNext()
        case .previous:
            try? performSkipToPrevious()
        }
    }

    /// 下一次 `play()`（含远程"播放"命令）抛出 `error`，状态不变。
    func failNextPlay(with error: PlayerError) {
        pendingPlayError = error
    }

    /// 下一次 `setQueue` 在"解析"之后抛出 `error`，原队列不变。
    func failNextSetQueue(with error: PlayerError) {
        pendingSetQueueError = error
    }

    // MARK: 内部

    private func performPlay() throws {
        // 开播后报告实际进度（真机暂停中 seek 后读回旧值，开播后才更新）。
        staleTime = nil
        if let error = pendingPlayError {
            pendingPlayError = nil
            throw error
        }
        guard currentIndex != nil else { throw PlayerError.queueEmpty }
        status = .playing
        updateTimer()
        publish()
    }

    private func performSkipToNext() throws {
        guard let index = currentIndex else { throw PlayerError.queueEmpty }
        if index + 1 < entries.count {
            moveToEntry(at: index + 1)
        } else if repeatMode == .all {
            moveToEntry(at: 0)
        } else {
            // 队尾且不循环：停止，停在最后一首的开头。
            actualTime = 0
            status = .stopped
        }
        topUpStation()
        updateTimer()
        publish()
    }

    private func performSkipToPrevious() throws {
        guard let index = currentIndex else { throw PlayerError.queueEmpty }
        if index > 0 {
            moveToEntry(at: index - 1)
        } else if repeatMode == .all {
            moveToEntry(at: entries.count - 1)
        } else {
            // 队首且不循环：从头播放当前这首。
            moveToEntry(at: index)
        }
        updateTimer()
        publish()
    }

    /// 切到某一条目的开头；从停止状态切换时变为暂停（有当前条目可播）。
    private func moveToEntry(at index: Int) {
        seekSequencer.cancel()
        currentIndex = index
        actualTime = 0
        if status == .stopped {
            status = .paused
        }
    }

    private func simulateResolve() async throws {
        if resolveDelay > .zero {
            try await Task.sleep(for: resolveDelay)
        }
        try Task.checkCancellation()
    }

    private func makeEntry(_ track: TrackItem) -> Entry {
        entrySerial += 1
        return Entry(id: "mock-entry-\(entrySerial)", track: track)
    }

    /// 电台推送的一首假曲目（trackID 不报告）。
    private func makeStationEntry(_ station: StationItem) -> Entry {
        stationSerial += 1
        let id = "mock-station-track-\(station.id)-\(stationSerial)"
        let track = TrackItem(
            id: id,
            ref: TrackRef(catalogId: id)!,
            title: "\(station.name) 第 \(stationSerial) 首",
            artistName: "Mock 电台",
            duration: Self.defaultTrackDuration,
            artwork: .placeholder(seed: id),
            source: .catalog
        )
        var entry = makeEntry(track)
        entry.reportsTrackID = false
        return entry
    }

    /// 电台模式：保证当前条目之后有 `stationLookahead` 条。
    private func topUpStation() {
        guard let station, let currentIndex else { return }
        while entries.count - currentIndex - 1 < Self.stationLookahead {
            entries.append(makeStationEntry(station))
        }
    }

    /// 打乱队列：当前条目移到最前，其余随机排列；记下原顺序以便恢复。
    private func shuffleEntries() {
        unshuffledOrder = entries.map(\.id)
        guard let current = currentIndex else { return }
        var rest = entries
        let currentEntry = rest.remove(at: current)
        entries = [currentEntry] + random.shuffled(rest)
        currentIndex = 0
    }

    /// 按打乱前的顺序恢复，当前条目不变。
    private func restoreUnshuffledOrder() {
        guard let order = unshuffledOrder else { return }
        unshuffledOrder = nil
        let currentID = currentIndex.map { entries[$0].id }
        var byID = Dictionary(uniqueKeysWithValues: entries.map { ($0.id, $0) })
        var restored = order.compactMap { byID.removeValue(forKey: $0) }
        // 理论上不会出现：没记录在原顺序里的条目放到最后。
        restored += entries.filter { byID[$0.id] != nil }
        entries = restored
        currentIndex = currentID.flatMap { id in entries.firstIndex { $0.id == id } }
    }

    private func clamped(_ time: TimeInterval, to track: TrackItem) -> TimeInterval {
        min(max(0, time), Self.duration(of: track))
    }

    nonisolated static func duration(of track: TrackItem) -> TimeInterval {
        max(1, track.duration ?? defaultTrackDuration)
    }

    private func updateTimer() {
        guard isAutoAdvanceEnabled, status == .playing else {
            timer?.cancel()
            timer = nil
            return
        }
        guard timer == nil else { return }
        let interval = tickInterval
        timer = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(interval))
                guard !Task.isCancelled, let self else { return }
                advance(by: interval)
            }
        }
    }

    /// 状态有变化时更新 `state` 并回调；每条命令最后调用一次。
    private func publish() {
        let newState = EngineState(
            status: status,
            entries: entries.map { entry in
                EngineQueueEntry(
                    id: entry.id,
                    trackID: entry.reportedTrackID ?? (entry.reportsTrackID ? entry.track.id : nil),
                    title: entry.track.title,
                    subtitle: entry.track.artistName,
                    artwork: entry.track.artwork,
                    duration: Self.duration(of: entry.track)
                )
            },
            currentEntryID: currentIndex.map { entries[$0].id },
            repeatMode: repeatMode,
            shuffle: isShuffled,
            station: station
        )
        guard newState != state else { return }
        state = newState
        onStateChange?(newState)
    }
}

// MARK: - seek 串行化与真机语义模拟（SEEK2）

extension MockPlaybackEngine: SeekSequencerHost {
    var seekNeedsPrepare: Bool { false }

    func prepareForSeek() async throws {}

    func applySeek(_ target: SeekSequencer.Target) -> Bool {
        guard isCurrentSeekTarget(target) else { return false }
        playerSeekTargets.append(target.time)
        guard let scheduler = deviceSeekScheduler else {
            landSeek(at: target.time)
            return true
        }
        // 节流：上一次被采用的设置之后窗口内的新设置被忽略
        if isSeekThrottled { return true }
        if let throttle = seekThrottle {
            isSeekThrottled = true
            _ = scheduler.schedule(after: throttle) { [weak self] in self?.isSeekThrottled = false }
        }
        let latency = seekLatencies.isEmpty ? Duration.zero : seekLatencies[seekLatencyIndex % seekLatencies.count]
        seekLatencyIndex += 1
        guard latency > .zero else {
            landSeek(at: target.time)
            return true
        }
        _ = scheduler.schedule(after: latency) { [weak self] in
            guard let self, isCurrentSeekTarget(target) else { return }
            landSeek(at: target.time)
        }
        return true
    }

    func isSeekSettled(at time: TimeInterval, elapsed: TimeInterval) -> Bool {
        SeekSequencer.isSettled(readback: playbackTime, target: time, elapsed: elapsed, isPlaying: status == .playing, tolerance: 1)
    }

    private func isCurrentSeekTarget(_ target: SeekSequencer.Target) -> Bool {
        guard let currentIndex else { return false }
        return entries[currentIndex].id == target.entryID && queueGeneration == target.queueGeneration
    }

    /// 设置落地；`seekReportsStaleTime` 时之后先报告落地前的值。
    private func landSeek(at time: TimeInterval) {
        let reported = playbackTime
        actualTime = time
        if seekReportsStaleTime { staleTime = reported }
        publish()
    }
}
#endif
