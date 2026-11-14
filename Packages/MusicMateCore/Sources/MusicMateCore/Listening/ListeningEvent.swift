import Foundation

/// 一次收听会话（PRD 12.2 ListeningEvent、FR-REC-01），由 ``ListeningSessionTracker`` 产出、
/// ``ListeningLogStore`` 保存。
///
/// 只描述本 App 内观察到的播放，不代表其他客户端（PRD 15 R7）；只保存在本机，不上传。
public struct ListeningEvent: Sendable, Hashable, Codable {
    /// 播放的曲目。
    public var track: TrackRef
    /// 会话开始（开始播放）的时间。
    public var startAt: Date
    /// 观察到的实际播放时长（秒），不含暂停与系统中断期间。
    public var observedSeconds: TimeInterval
    /// 会话结束原因。
    public var endReason: ListeningEndReason

    public init(track: TrackRef, startAt: Date, observedSeconds: TimeInterval, endReason: ListeningEndReason) {
        self.track = track
        self.startAt = startAt
        self.observedSeconds = observedSeconds
        self.endReason = endReason
    }
}

/// 收听会话的结束原因（PRD FR-REC-01：播完、跳过、切歌、中断）。判定规则见 ``ListeningSessionTracker``。
public enum ListeningEndReason: String, Sendable, Hashable, Codable, CaseIterable {
    /// 播完：已播不少于时长的 90%（时长未知时为自然播完）。
    case completed
    /// 跳过：用户主动下一首，且已播不足 30 秒或不足时长的一半。
    case skipped
    /// 切歌：其他主动切换（含自然播完但已播不足 90%，多半拖过进度）。
    case switched
    /// 中断：系统中断后没有继续，或 App 进入后台 / 终止时会话尚未结束。
    case interrupted
}
