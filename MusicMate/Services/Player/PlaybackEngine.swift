import Foundation
import MusicMateCore

/// 播放引擎报告的播放状态（对应 MusicKit 的 `MusicPlayer.PlaybackStatus`）。
nonisolated enum EngineStatus: Hashable, Sendable {
    /// 没有在播：尚未开始，或队列已播完。
    case stopped
    case playing
    case paused
    /// 被来电、Siri、闹钟或其他 App 的音频打断。是否恢复由系统决定，引擎不会自动续播。
    case interrupted
    /// 正在快进或快退。
    case seeking
}

/// 引擎队列里的一项。
///
/// `id` 在队列内唯一（同一首歌出现两次时 id 不同），删除、移动条目都用它；
/// `trackID` 是对应的 `TrackItem.id`，引擎认不出来源（电台推送）时为 `nil`。歌曲队列里对不上交给引擎的曲目的条目
/// （系统重建队列后等）可以报歌曲自己的 id（`i.` 开头为资料库 id，否则为曲库 id），协调器按它构造能收藏的曲目（F3）。
nonisolated struct EngineQueueEntry: Identifiable, Hashable, Sendable {
    let id: String
    let trackID: String?
    let title: String
    let subtitle: String?
    let artwork: ArtworkSource?
    /// 时长（秒）；未知时为 `nil`。
    let duration: TimeInterval?

    init(
        id: String,
        trackID: String?,
        title: String,
        subtitle: String? = nil,
        artwork: ArtworkSource? = nil,
        duration: TimeInterval? = nil
    ) {
        self.id = id
        self.trackID = trackID
        self.title = title
        self.subtitle = subtitle
        self.artwork = artwork
        self.duration = duration
    }
}

/// 引擎状态快照。播放进度变化太频繁，不在快照里，需要时读 `PlaybackEngine.playbackTime`。
nonisolated struct EngineState: Hashable, Sendable {
    var status: EngineStatus
    /// 当前播放顺序下的队列（随机播放打开时是打乱后的顺序）。
    var entries: [EngineQueueEntry]
    var currentEntryID: String?
    var repeatMode: RepeatMode
    var shuffle: Bool
    /// 队列是电台时为该电台（`setQueue(station:)` 建立；换成歌曲队列时为 nil）。电台的条目由 Apple Music 推送，
    /// `trackID` 为 nil。
    var station: StationItem?

    init(
        status: EngineStatus = .stopped,
        entries: [EngineQueueEntry] = [],
        currentEntryID: String? = nil,
        repeatMode: RepeatMode = .off,
        shuffle: Bool = false,
        station: StationItem? = nil
    ) {
        self.status = status
        self.entries = entries
        self.currentEntryID = currentEntryID
        self.repeatMode = repeatMode
        self.shuffle = shuffle
        self.station = station
    }

    static let empty = EngineState()

    /// 当前条目在 `entries` 里的位置。
    var currentIndex: Int? {
        guard let currentEntryID else { return nil }
        return entries.firstIndex { $0.id == currentEntryID }
    }

    var currentEntry: EngineQueueEntry? {
        currentIndex.map { entries[$0] }
    }
}

/// 插入队列的位置。
nonisolated enum EngineInsertPosition: Hashable, Sendable {
    /// 当前条目之后（"下一首播放"）。
    case next
    /// 队尾（"稍后播放"）。
    case last
}

/// 队列编辑（删除、移动条目）失败的原因。
nonisolated enum QueueEditError: Error, Hashable, Sendable, LocalizedError {
    /// 队列里没有这个条目（可能刚被系统或其他操作改掉了）。
    case entryNotFound
    /// 不能删除正在播放的条目。
    case cannotRemoveCurrentEntry

    var errorDescription: String? {
        switch self {
        case .entryNotFound: String(localized: "这首歌已经不在播放队列里了")
        case .cannotRemoveCurrentEntry: String(localized: "不能移除正在播放的歌曲")
        }
    }
}

/// 播放引擎：对底层播放器的最小封装。正式运行用 `MusicKitPlaybackEngine`，
/// 模拟器、预览与测试用 `MockPlaybackEngine`（只在 DEBUG_PANEL 下编译）。
///
/// 约定：
/// - 只有 `play()` 会开始播放；`setQueue`、`insert` 等只准备队列，绝不自动开播（冷启动保持暂停）。
/// - 播放类方法只抛 `PlayerError`，队列编辑只抛 `QueueEditError`。调用方任务被取消、
///   或 `setQueue` / `insert` 被更新的 `setQueue` 取代时抛 `CancellationError`，调用方应静默忽略。
/// - 自己发起的命令和外部变化（锁屏、控制中心、耳机线控、来电打断、耳机拔出、播完自动下一首）
///   都会让 `state` 更新，并在主线程调用 `onStateChange`；状态没变时不回调，一条命令最多回调一次。
@MainActor
protocol PlaybackEngine: AnyObject {
    /// 最近一次读取到的状态。
    var state: EngineState { get }
    /// 当前条目的播放进度（秒）。
    var playbackTime: TimeInterval { get }
    /// 状态变化回调，总在主线程调用，参数与调用后的 `state` 相同。
    var onStateChange: ((EngineState) -> Void)? { get set }

    /// 用 `items` 替换整个队列，定位到 `startIndex`（越界时夹到有效范围）的 `position` 秒处，只准备、不播放。
    /// 不可播放或解析不到的条目会被跳过；起始条目本身不可播放时抛 `PlayerError.notPlayable`，
    /// `items` 为空时抛 `PlayerError.queueEmpty`。正在播放时会先暂停。
    func setQueue(_ items: [TrackItem], startAt startIndex: Int, position: TimeInterval) async throws
    /// 用电台替换整个队列，只准备、不播放（正在播放时先暂停）；之后 `state.station` 为该电台。
    /// 电台不可播放、或取不到时抛 `PlayerError.notPlayable`（网络等错误按 `PlayerError` 归类）。
    func setQueue(station: StationItem) async throws
    /// 开始或继续播放当前条目。队列为空时抛 `PlayerError.queueEmpty`。
    func play() async throws
    func pause()
    func skipToNext() async throws
    func skipToPrevious() async throws
    /// 跳到队列里的条目 `id`（从它的开头），队列的条目、顺序与 id 都不变；播放 / 暂停状态不变（暂停时仍暂停，
    /// 开播仍只靠 `play()`；停止时变为暂停）。已是当前条目时不做事；条目不在队列里时抛 `QueueEditError.entryNotFound`。
    func skipToEntry(id: String) throws
    /// 从头播放当前条目（"上一首"在播放超过几秒时的行为由调用方决定）。
    func restartCurrentEntry()
    /// 跳到当前条目的 `time` 秒，立即返回（UI1）。播放、暂停都要生效：底层播放器未准备好时先准备再设置，暂停中设置的
    /// 进度若开播时没被采用要补设；之后 `playbackTime` 可能过一会儿才报告新进度，调用方不要立即读回覆盖显示。
    /// 连续 seek 以最后一次为准（SEEK2）：同一时间只有一个进行中的设置，期间到来的只保留最新目标，之后再设置。
    func seek(to time: TimeInterval)
    /// 还有没交给底层播放器的 seek 目标（SEEK2：连续 seek 被合并在等待、或正在为它准备播放器）。此时读回的进度
    /// 只可能来自更早的目标，调用方不应据此确认 seek 已生效。
    var hasPendingSeek: Bool { get }
    func setRepeatMode(_ mode: RepeatMode)
    /// 打开随机播放时当前条目保持不动，其余条目打乱；关闭时恢复原顺序。
    func setShuffle(_ enabled: Bool)
    /// 插入到当前条目之后或队尾；队列为空时直接建立新队列（仍不播放）。
    /// 不可播放的条目会被跳过，一首都不可播放时抛 `PlayerError.notPlayable`。
    func insert(_ items: [TrackItem], at position: EngineInsertPosition) async throws
    /// 删除条目。不能删除当前条目（抛 `QueueEditError.cannotRemoveCurrentEntry`）。
    func removeEntry(id: String) throws
    /// 把条目移动到 `index`（移动后的位置，越界时夹到有效范围）。
    func moveEntry(id: String, toIndex index: Int) throws
    /// 重新读取底层播放器的状态，有变化时回调 `onStateChange`（例如回到前台时）。
    func refreshState()
}
