import Foundation
import MusicMateCore

/// 一首歌在个性化流里结束的原因（`PlaybackStreamProvider.trackDidEnd`）。
nonisolated enum PlaybackStreamEndReason: Hashable, Sendable {
    /// 自然播完。锁屏 / 控制中心在播放中点的“下一首”在引擎层与自然播完分不开，也按这个报告（与收听日志的 `advanced` 相同）。
    case finished
    /// 用户跳过：本 App 的“下一首”；暂停中经锁屏 / 控制中心换到别的条目也算。
    case skipped
    /// 没播完就离开、但不是跳过：退出流模式（改播别的列表 / 电台 / 流、调试面板换引擎），或点“上一首”回到之前的歌。
    case stopped
}

/// 个性化流（`PlayerCoordinator.play(stream:)`）的提供者：现场挑下一首，并接收每首的开始 / 结束，用来调整之后的挑选。
/// 协调器一次只向它要一首（上一次的要求返回之前不会再要），只在主线程调用。
@MainActor
protocol PlaybackStreamProvider: AnyObject {
    /// 界面上的名称，例如“猜你喜欢”（正在播放页显示“正在播放：猜你喜欢”）。
    var title: String { get }
    /// 现场挑下一首：只返回可播放的曲目；nil 表示暂时没有更多（协调器播完已有的就停下并提示）。
    func nextTrack() async -> TrackItem?
    /// 一首歌开始播放（同一首被“上一首”回到时会再次收到）。
    func trackDidStart(_ track: TrackItem)
    /// 一首开始过的歌结束：`playedSeconds` 为结束时的进度（自然播完为时长）。
    func trackDidEnd(_ track: TrackItem, playedSeconds: TimeInterval, reason: PlaybackStreamEndReason)
    /// 没有更多时给用户的提示（协调器设为 `lastError`）；默认 `.streamExhausted`（“暂时没有更多可推荐的歌”）。
    var exhaustedError: PlayerError { get }
    /// 队列页的说明（经 `PlaybackStreamInfo.queueNote`）；默认 nil，即“<名称>会根据你的喜好实时挑选下一首”。
    var queueNote: String? { get }
    /// 队列页标题上方的小字（经 `PlaybackStreamInfo.queueCaption`）；默认 nil，即“个性化推荐”。
    var queueCaption: String? { get }
    /// 天气情境连续播放的情境（经 `PlaybackStreamInfo.scene`，情境播放的实时活动用）；默认 nil，即不是情境流（如“猜你喜欢”）。
    var scene: WeatherScene? { get }
}

extension PlaybackStreamProvider {
    var exhaustedError: PlayerError { .streamExhausted }
    var queueNote: String? { nil }
    var queueCaption: String? { nil }
    var scene: WeatherScene? { nil }
}

/// 正在播放的个性化流（`PlayerCoordinator.currentStream`，界面用）。
nonisolated struct PlaybackStreamInfo: Hashable, Sendable {
    /// 提供者的名称（`PlaybackStreamProvider.title`）。
    let title: String
    /// 正在向提供者要下一首。
    var isFetchingNext: Bool
    /// 队列页的说明（`PlaybackStreamProvider.queueNote`）；nil 时用“<名称>会根据你的喜好实时挑选下一首”。
    var queueNote: String? = nil
    /// 队列页标题上方的小字（`PlaybackStreamProvider.queueCaption`）；nil 时用“个性化推荐”。
    var queueCaption: String? = nil
    /// 天气情境连续播放的情境（`PlaybackStreamProvider.scene`）；不是情境流（如“猜你喜欢”）为 nil。
    var scene: WeatherScene? = nil
}
