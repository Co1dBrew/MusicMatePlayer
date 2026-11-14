import Foundation

/// 收听会话状态机（PRD FR-REC-01）：把播放器事件折算为 ``ListeningEvent``。
///
/// **只记录本 App 内观察到的播放，不代表其他客户端**（Apple Music App、其他设备或其他音乐 App 的播放
/// 都不在其中；PRD 15 R7）。
///
/// - 只统计实际播放的时长：暂停与系统中断期间不计。
/// - 会话在切歌、播完、进入后台、终止时结束并产出事件；已播不足 ``minimumRecordedSeconds`` 秒的会话不记录。
/// - 结束原因按优先级判断：
///   1. 已知时长且已播 ≥ 90% → ``ListeningEndReason/completed``（无论怎么结束）；
///   2. 自然播完：时长未知 → completed；已播不足 90%（多半拖过进度）→ switched；
///   3. 系统中断后没继续就结束 → interrupted；
///   4. 用户主动下一首，且已播 < 30 秒或 < 时长 50% → skipped；
///   5. 其他主动切歌（下一首未达跳过条件、上一首、直接播放另一首）→ switched；
///   6. 进入后台、终止 → interrupted（之后不一定还能观察到，只记已观察到的部分）。
/// - 纯值类型，不读时钟、不做 I/O：时间随事件传入。记不记日志由调用方按
///   ``AppPreferences/listeningLogEnabled``（默认关闭）决定。
public struct ListeningSessionTracker: Sendable {
    /// 播放器事件。
    public enum Input: Sendable, Hashable {
        /// 开始播放某首歌，开启新会话；已有会话时先按"主动切歌"结束它。
        /// 自然播完后的自动接续请先发 ``finished``；不要为刷新状态重复发送。
        case started(TrackRef, duration: TimeInterval?)
        /// 用户暂停：停止计时。
        case paused
        /// 继续播放（用户继续，或系统中断结束后恢复）：恢复计时并清除中断标记。
        case resumed
        /// 用户主动切到下一首。
        case skippedToNext
        /// 用户主动切到上一首。
        case skippedToPrevious
        /// 当前曲目自然播完。
        case finished
        /// 被系统中断（来电、其他 App 占用音频等）：停止计时；之后没有 ``resumed`` 就结束记为 interrupted。
        case interrupted
        /// App 进入后台：之后可能被挂起而观察不到播放，在此结束会话。
        case enteredBackground
        /// App 即将终止：结束会话。
        case terminated
    }

    /// 已播不少于时长的此比例即视为播完。
    public static let completionRatio = 0.9
    /// 用户主动下一首时，已播少于此秒数即为跳过。
    public static let skipSecondsThreshold: TimeInterval = 30
    /// 用户主动下一首时，已播少于时长的此比例即为跳过。
    public static let skipRatioThreshold = 0.5
    /// 已播少于此秒数的会话不记录。
    public static let minimumRecordedSeconds: TimeInterval = 2

    private var session: Session?

    public init() {}

    /// 当前会话的曲目；没有会话时为 `nil`。
    public var currentTrack: TrackRef? { session?.track }

    /// 当前会话是否正在计时。
    public var isPlaying: Bool { session?.playingSince != nil }

    /// 处理一个播放器事件；若因此结束了一个值得记录的会话，返回对应事件（由调用方写入日志）。
    /// 没有会话时，除 ``Input/started(_:duration:)`` 外的事件都被忽略。
    public mutating func handle(_ input: Input, at time: Date) -> ListeningEvent? {
        switch input {
        case let .started(track, duration):
            let ended = endSession(at: time, cause: .userSwitch)
            session = Session(
                track: track,
                duration: duration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil },
                startAt: time,
                playingSince: time
            )
            return ended
        case .paused:
            session?.stopClock(at: time)
            return nil
        case .interrupted:
            session?.stopClock(at: time)
            session?.isInterrupted = true
            return nil
        case .resumed:
            session?.startClock(at: time)
            return nil
        case .skippedToNext:
            return endSession(at: time, cause: .userNext)
        case .skippedToPrevious:
            return endSession(at: time, cause: .userSwitch)
        case .finished:
            return endSession(at: time, cause: .finished)
        case .enteredBackground, .terminated:
            return endSession(at: time, cause: .observationEnded)
        }
    }

    // MARK: - 会话

    private struct Session: Sendable {
        let track: TrackRef
        /// 有效时长（有限且大于 0）；`nil` 表示未知。
        let duration: TimeInterval?
        let startAt: Date
        /// 已结算的播放秒数（不含正在进行的这一段）。
        var settledSeconds: TimeInterval = 0
        /// 正在进行的这一段播放的开始时间；暂停、中断时为 `nil`。
        var playingSince: Date?
        /// 被系统中断且尚未继续。
        var isInterrupted = false

        func observedSeconds(at time: Date) -> TimeInterval {
            guard let playingSince else { return settledSeconds }
            // 时间倒退（改系统时间）时这一段按 0 计。
            return settledSeconds + max(0, time.timeIntervalSince(playingSince))
        }

        mutating func stopClock(at time: Date) {
            settledSeconds = observedSeconds(at: time)
            playingSince = nil
        }

        /// 已在计时时忽略（重复的"继续"不重置计时）。
        mutating func startClock(at time: Date) {
            guard playingSince == nil else { return }
            playingSince = time
            isInterrupted = false
        }
    }

    private enum EndCause {
        case userNext, userSwitch, finished, observationEnded
    }

    private mutating func endSession(at time: Date, cause: EndCause) -> ListeningEvent? {
        guard let ended = session else { return nil }
        session = nil
        let observed = ended.observedSeconds(at: time)
        guard observed >= Self.minimumRecordedSeconds else { return nil }
        return ListeningEvent(
            track: ended.track,
            startAt: ended.startAt,
            observedSeconds: observed,
            endReason: Self.endReason(of: ended, observed: observed, cause: cause)
        )
    }

    private static func endReason(of session: Session, observed: TimeInterval, cause: EndCause) -> ListeningEndReason {
        if let duration = session.duration, observed >= duration * completionRatio { return .completed }
        switch cause {
        case .finished:
            return session.duration == nil ? .completed : .switched
        case _ where session.isInterrupted:
            return .interrupted
        case .userNext:
            let isSkip = observed < skipSecondsThreshold
                || session.duration.map { observed < $0 * skipRatioThreshold } == true
            return isSkip ? .skipped : .switched
        case .userSwitch:
            return .switched
        case .observationEnded:
            return .interrupted
        }
    }
}
