import Foundation

/// 由 `SeekSequencer` 驱动、真正设置进度的一方（播放引擎）。
@MainActor
protocol SeekSequencerHost: AnyObject {
    /// 底层播放器还没准备好、直接设置进度会被忽略（MusicKit：`isPreparedToPlay == false`）。
    var seekNeedsPrepare: Bool { get }
    /// 准备播放器；失败时自己记日志再抛出（这次的目标随之放弃）。
    func prepareForSeek() async throws
    /// 设置进度。目标已失效（换了队列或条目）时不设置、返回 false。
    func applySeek(_ target: SeekSequencer.Target) -> Bool
    /// 设置的进度是否已反映在读回的进度上（`elapsed`：设置后经过的秒数）。
    func isSeekSettled(at time: TimeInterval, elapsed: TimeInterval) -> Bool
}

/// 播放引擎内连续 seek 的串行化与合并（SEEK2）。
///
/// 真机上短时间内多次设置进度（快速连拖，或松手后 Slider 又补一个值）可能只有第一次被采用、或较早的设置较晚落地；
/// 播放器未准备好时每次 seek 各自 `prepareToPlay()` 也可能互相打断。这里保证"最后一次为准"：
/// - 同一时间只有一个进行中的 seek 操作。进行中到来的新目标只保留最新的一个（取代之前没发出的），
///   当前操作结束后发出的总是此时最新的目标，较早的目标不会最后落地。
/// - 两次设置至少相隔 `minimumInterval`；上一次设置读回的进度反映出来之前不发下一次，最多等 `settleTimeout`。
/// - 播放器需要准备时只准备一次，完成后设置此时最新的目标（不是发起准备时的目标）。
/// - 换队列、切歌、重播时 `cancel()`：丢弃没发出的目标、不再等待。
///
/// 这里不重发：没生效的确认与重发由协调器负责（`PlayerCoordinator.adoptEngineTime`，按显示的位置重发，不会重复播放一段）。
@MainActor
final class SeekSequencer {
    /// 一次 seek 的目标；`entryID`、`queueGeneration` 供宿主判断是否仍有效。
    nonisolated struct Target: Equatable, Sendable {
        let time: TimeInterval
        let entryID: String?
        let queueGeneration: Int
    }

    nonisolated struct Timing: Equatable, Sendable {
        var minimumInterval: Duration
        var settleTimeout: Duration
        var pollInterval: Duration

        /// 真机（MusicKit）：两次设置至少相隔 300 ms，最多等上一次生效 1 s，每 100 ms 读一次进度。
        static let musicKit = Timing(minimumInterval: .milliseconds(300), settleTimeout: .seconds(1), pollInterval: .milliseconds(100))
        /// 不合并：每次 seek 立即设置（假引擎默认）。
        static let immediate = Timing(minimumInterval: .zero, settleTimeout: .zero, pollInterval: .milliseconds(100))
    }

    weak var host: (any SeekSequencerHost)?
    var timing: Timing
    var scheduler: any PlayerScheduler
    private let log: AppLog?

    /// 还没发出的最新目标。
    private var pending: Target?
    /// 已发出、还在等它生效（或满足最小间隔）的目标。
    private var inFlight: InFlight?
    private var isPreparing = false
    private var poll: PlayerScheduledTask?
    /// `cancel()` 加一：取消前发起的准备完成后不再设置。
    private var epoch = 0

    private nonisolated struct InFlight {
        let target: Target
        var waited: Duration = .zero
    }

    init(timing: Timing, scheduler: any PlayerScheduler, log: AppLog?) {
        self.timing = timing
        self.scheduler = scheduler
        self.log = log
    }

    /// 有还没交给播放器的目标（被合并在等待、或正在为它准备播放器）：此时读回的进度只可能来自更早的目标。
    var hasPendingTarget: Bool { pending != nil || isPreparing }

    /// 新的 seek：空闲时立即设置（需要时先准备）；有进行中的操作时只记下（取代之前没发出的目标）。
    func submit(_ target: Target) {
        if isPreparing || inFlight != nil {
            pending = target
            log?.info(.player, "seek coalesced")
            return
        }
        guard let host else { return }
        if host.seekNeedsPrepare {
            pending = target
            prepare()
            return
        }
        send(target, via: host)
    }

    /// 丢弃没发出的目标、停止等待（换队列、切歌、重播）。进行中的准备完成后不再设置。
    func cancel() {
        epoch += 1
        pending = nil
        inFlight = nil
        isPreparing = false
        poll?.cancel()
        poll = nil
    }

    /// 宿主在别处直接设置了进度（如 `setQueue` 的起始进度）：之后的 seek 同样与它保持间隔、等它生效。
    func noteApplied(_ target: Target) {
        cancel()
        startWaiting(for: target)
    }

    /// 读回的进度是否已反映目标：播放中允许按设置后经过的时间前进。
    nonisolated static func isSettled(
        readback: TimeInterval,
        target: TimeInterval,
        elapsed: TimeInterval,
        isPlaying: Bool,
        tolerance: TimeInterval
    ) -> Bool {
        readback >= target - tolerance && readback <= target + (isPlaying ? elapsed : 0) + tolerance
    }

    // MARK: 内部

    private func send(_ target: Target, via host: any SeekSequencerHost) {
        guard host.applySeek(target) else { return }
        startWaiting(for: target)
    }

    private func startWaiting(for target: Target) {
        guard timing.minimumInterval > .zero || timing.settleTimeout > .zero else { return }
        inFlight = InFlight(target: target)
        schedulePoll()
    }

    /// 只准备一次；完成后设置此时最新的目标。准备失败放弃目标（宿主已记日志）。
    private func prepare() {
        isPreparing = true
        let epoch = self.epoch
        log?.info(.player, "seek: preparing player first")
        Task { [weak self] in
            guard let host = self?.host else { return }
            var prepared = true
            do {
                try await host.prepareForSeek()
            } catch {
                prepared = false
            }
            guard let self, epoch == self.epoch else { return }
            isPreparing = false
            let target = pending
            pending = nil
            guard prepared, let target else { return }
            send(target, via: host)
        }
    }

    private func schedulePoll() {
        poll = scheduler.schedule(after: timing.pollInterval) { [weak self] in
            self?.pollFired()
        }
    }

    private func pollFired() {
        poll = nil
        guard var flight = inFlight, let host else { return }
        flight.waited += timing.pollInterval
        let settled = host.isSeekSettled(at: flight.target.time, elapsed: flight.waited / .seconds(1))
        guard flight.waited >= timing.minimumInterval, settled || flight.waited >= timing.settleTimeout else {
            inFlight = flight
            schedulePoll()
            return
        }
        inFlight = nil
        guard let next = pending else { return }
        pending = nil
        if settled, next == flight.target { return }
        log?.info(.player, settled ? "seek applied latest" : "seek applied latest (previous not reflected)")
        submit(next)
    }
}
