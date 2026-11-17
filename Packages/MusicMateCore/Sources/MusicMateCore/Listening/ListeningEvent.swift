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
    /// 收听时的天气（PRD FR-WX-10）：收听日志开启、且当时有天气数据时才有；只有情境、昼夜、温度带，
    /// 不含坐标与城市名。旧记录没有这一项，为 `nil`（未知）。
    public var weather: ListeningWeather?

    public init(
        track: TrackRef,
        startAt: Date,
        observedSeconds: TimeInterval,
        endReason: ListeningEndReason,
        weather: ListeningWeather? = nil
    ) {
        self.track = track
        self.startAt = startAt
        self.observedSeconds = observedSeconds
        self.endReason = endReason
        self.weather = weather
    }

    private enum CodingKeys: String, CodingKey {
        case track, startAt, observedSeconds, endReason, weather
    }

    /// 解码容错：没有 `weather` 键（旧记录）时为 `nil`；`weather` 解不开（如以后的版本写入、本版本不认识的情境）
    /// 时也只让它为 `nil`，整条记录照常读出。其余字段解不开仍按坏行处理。
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        track = try container.decode(TrackRef.self, forKey: .track)
        startAt = try container.decode(Date.self, forKey: .startAt)
        observedSeconds = try container.decode(TimeInterval.self, forKey: .observedSeconds)
        endReason = try container.decode(ListeningEndReason.self, forKey: .endReason)
        weather = try? container.decodeIfPresent(ListeningWeather.self, forKey: .weather)
    }

    /// `weather` 为 `nil` 时不写这个键，与加入天气之前的格式完全一致。
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(track, forKey: .track)
        try container.encode(startAt, forKey: .startAt)
        try container.encode(observedSeconds, forKey: .observedSeconds)
        try container.encode(endReason, forKey: .endReason)
        try container.encodeIfPresent(weather, forKey: .weather)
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
