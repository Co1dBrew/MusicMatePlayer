import CoreGraphics
import Foundation
import MusicMateCore
import SwiftUI

// MARK: - 形态

/// 正在播放页的形态（PRD 4 节）。不按机型判断，也不把 regular size class 等同于宽屏（Duo 内屏竖持是 regular，但只有约 626 pt）：
/// - compact：窄（水平 compact，或可用宽度不到 `wideMinimumWidth`），纵向排版；
/// - wide：宽，封面与控件左右分栏；
/// - halfFold：半折，封面与控件分处折痕两侧。只在调用方提供折痕信息时使用（真实折叠检测由 U5 经环境 `nowPlayingHalfFold` 注入）。
nonisolated enum NowPlayingForm: Equatable, Sendable {
    case compact
    case wide
    case halfFold(HalfFoldInfo)

    /// wide 所需的最小可用宽度：两栏各至少 `wideMinimumControlsWidth`（五个播放按钮、进度条与队列行不挤）+ 三道约 20 pt 的边距。
    /// 典型宽度：iPhone 393、Duo 外屏 466、Duo 内屏竖持约 626 → compact；Duo 内屏横持约 870–890、iPad 竖屏 744–1032 与横屏 → wide。
    static let wideMinimumWidth: CGFloat = 700
    /// wide 控件栏的最小宽度（强制 wide 时窄宽度也不挤控件，由封面栏让出宽度）。
    static let wideMinimumControlsWidth: CGFloat = 320

    /// 给了折痕 → halfFold；否则水平 compact 或可用宽度不到 `wideMinimumWidth` → compact，其余 → wide。
    /// `availableWidth`：本页可用宽度（安全区内，已扣掉圆角 / 遮挡区避让）。
    static func resolve(
        horizontalSizeClass: UserInterfaceSizeClass?,
        availableWidth: CGFloat,
        halfFold: HalfFoldInfo?
    ) -> NowPlayingForm {
        if let halfFold {
            return .halfFold(halfFold)
        }
        if horizontalSizeClass == .compact || availableWidth < wideMinimumWidth {
            return .compact
        }
        return .wide
    }

    /// wide 两栏宽度（扣掉左右边距与栏间距共三道 `margin`）：平分；控件栏至少 `wideMinimumControlsWidth`，
    /// 不够时封面栏让出宽度（连控件栏都放不下时全给控件栏，不出现负宽度）。classic 与 vinyl 共用。
    static func wideColumns(width: CGFloat, margin: CGFloat) -> (artwork: CGFloat, controls: CGFloat) {
        let content = max(0, width - margin * 3)
        let controls = min(content, max(content / 2, wideMinimumControlsWidth))
        return (content - controls, controls)
    }

    var halfFoldInfo: HalfFoldInfo? {
        if case .halfFold(let info) = self {
            return info
        }
        return nil
    }
}

/// 半折时的折痕（铰链 / 屏幕分界）区域与方向，供布局避让。
nonisolated struct HalfFoldInfo: Equatable, Sendable {
    nonisolated enum Orientation: Equatable, Sendable {
        /// 折痕横贯：内容分上下两半。
        case horizontal
        /// 折痕竖直：内容分左右两半。
        case vertical
    }

    /// 折痕区域。经环境 `nowPlayingHalfFold` 注入时为全局（窗口）坐标；`localized(to:)` 之后为正在播放页自身坐标。
    var creaseFrame: CGRect
    var orientation: Orientation
    /// 系统报告的真实折痕（iOS 27.1+ 激活的 division 保留区域，`HalfFoldDetector`）：halfFold 用 `ArrangementView(.split)`；
    /// 调试模拟的为 false，按 `HalfFoldLayout` 摆放。
    var isSystemReported: Bool = false

    /// 换成容器自身坐标（`containerFrame` 为容器的全局 frame）并裁到容器内；
    /// 折痕不在容器内、或只贴着边缘（没有把内容分成两半）时为 nil。
    func localized(to containerFrame: CGRect) -> HalfFoldInfo? {
        let local = creaseFrame.offsetBy(dx: -containerFrame.minX, dy: -containerFrame.minY)
        let size = containerFrame.size
        let minX = max(local.minX, 0)
        let maxX = min(local.maxX, size.width)
        let minY = max(local.minY, 0)
        let maxY = min(local.maxY, size.height)
        guard minX <= maxX, minY <= maxY else { return nil }
        switch orientation {
        case .horizontal:
            guard minY > 0, maxY < size.height else { return nil }
        case .vertical:
            guard minX > 0, maxX < size.width else { return nil }
        }
        return HalfFoldInfo(
            creaseFrame: CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY),
            orientation: orientation,
            isSystemReported: isSystemReported
        )
    }
}

#if DEBUG_PANEL
extension HalfFoldInfo {
    /// 调试用的模拟折痕（容器坐标）：容器正中一条 `thickness` 宽的带；容器横向时为竖直折痕（左右两半），否则为横向折痕（上下两半）。
    nonisolated static func simulated(in container: CGRect, thickness: CGFloat = 24) -> HalfFoldInfo {
        if container.width > container.height {
            return HalfFoldInfo(
                creaseFrame: CGRect(x: container.midX - thickness / 2, y: container.minY, width: thickness, height: container.height),
                orientation: .vertical
            )
        }
        return HalfFoldInfo(
            creaseFrame: CGRect(x: container.minX, y: container.midY - thickness / 2, width: container.width, height: thickness),
            orientation: .horizontal
        )
    }
}
#endif

/// halfFold 的分区（纯函数，单测覆盖）：折痕两侧各留 `gap`；第一块（上 / 左）放封面，第二块（下 / 右）放控件与队列。
/// 两块都不与折痕相交，所以关键按钮不会落在折痕上。
nonisolated struct HalfFoldLayout: Equatable, Sendable {
    static let defaultGap: CGFloat = 12

    /// 封面区：上半（横向折痕）或左半（竖直折痕）。
    let artworkRegion: CGRect
    /// 控件区：下半或右半。
    let controlsRegion: CGRect
    /// 折痕（容器坐标）。
    let crease: CGRect
    let orientation: HalfFoldInfo.Orientation

    /// `fold` 为容器坐标（`HalfFoldInfo.localized(to:)` 之后）。
    init(container: CGSize, fold: HalfFoldInfo, gap: CGFloat = HalfFoldLayout.defaultGap) {
        let crease = fold.creaseFrame
        self.crease = crease
        orientation = fold.orientation
        switch fold.orientation {
        case .horizontal:
            let secondY = min(container.height, crease.maxY + gap)
            artworkRegion = CGRect(x: 0, y: 0, width: container.width, height: max(0, crease.minY - gap))
            controlsRegion = CGRect(x: 0, y: secondY, width: container.width, height: max(0, container.height - secondY))
        case .vertical:
            let secondX = min(container.width, crease.maxX + gap)
            artworkRegion = CGRect(x: 0, y: 0, width: max(0, crease.minX - gap), height: container.height)
            controlsRegion = CGRect(x: secondX, y: 0, width: max(0, container.width - secondX), height: container.height)
        }
    }
}

private nonisolated struct NowPlayingHalfFoldKey: EnvironmentKey {
    static let defaultValue: HalfFoldInfo? = nil
}

extension EnvironmentValues {
    /// 半折状态：U5 检测到折痕（如激活的 division 预留区域）时在上层设置，坐标为全局（窗口）坐标；nil 为未折叠。
    /// 正在播放页把它换成自身坐标，折痕不在本页内则忽略。
    nonisolated var nowPlayingHalfFold: HalfFoldInfo? {
        get { self[NowPlayingHalfFoldKey.self] }
        set { self[NowPlayingHalfFoldKey.self] = newValue }
    }
}

// MARK: - 内容

/// 正在播放页的数据快照。实时模式不用它（`NowPlayingSource` 直接读 PlayerCoordinator）；
/// `.sample` 是主题预览用的示例内容：示例曲目 / 示例艺人 / 代码生成的占位封面，暂停中。
struct NowPlayingContent: Equatable {
    var track: TrackItem?
    var status: PlayerStatus
    var position: TimeInterval
    var duration: TimeInterval?
    var repeatMode: RepeatMode
    var shuffle: Bool
    var queue: [QueueItem]
    var currentIndex: Int?
    /// 正在播放的电台（示例内容默认不是电台）。
    var station: StationItem? = nil

    static let sample: NowPlayingContent = {
        let titles = [
            String(localized: "示例曲目"),
            String(localized: "示例曲目 2"),
            String(localized: "示例曲目 3"),
            String(localized: "示例曲目 4"),
        ]
        let durations: [TimeInterval] = [215, 187, 242, 203]
        let tracks = titles.indices.map { index in
            TrackItem(
                id: "sample-track-\(index)",
                ref: TrackRef(catalogId: "sample-track-\(index)")!,
                title: titles[index],
                artistName: String(localized: "示例艺人"),
                albumTitle: String(localized: "示例专辑"),
                duration: durations[index],
                artwork: .placeholder(seed: "sample-track-\(index)"),
                source: .catalog
            )
        }
        return NowPlayingContent(
            track: tracks[0],
            status: .paused,
            position: 72,
            duration: tracks[0].duration,
            repeatMode: .off,
            shuffle: false,
            queue: tracks.map { QueueItem(entryID: "sample-entry-\($0.id)", track: $0) },
            currentIndex: 0
        )
    }()
}

/// 内容模式。
enum NowPlayingMode: Equatable {
    /// 实时：数据与命令都来自 PlayerCoordinator。
    case live
    /// 示例内容（主题预览）：控件照常显示，但不触发任何播放命令。
    case sample(NowPlayingContent)

    var isLive: Bool {
        if case .live = self {
            return true
        }
        return false
    }
}

/// 页面的数据入口：实时模式直接读 PlayerCoordinator 的属性（各控件只读自己用到的，进度每 0.5 s 刷新不牵动整页），示例模式读固定内容。
struct NowPlayingSource {
    let player: PlayerCoordinator
    let sample: NowPlayingContent?

    init(mode: NowPlayingMode, player: PlayerCoordinator) {
        self.player = player
        if case .sample(let content) = mode {
            sample = content
        } else {
            sample = nil
        }
    }

    var isSample: Bool { sample != nil }

    var track: TrackItem? {
        if let sample { return sample.track }
        return player.nowPlaying
    }

    var status: PlayerStatus { sample?.status ?? player.status }
    var position: TimeInterval { sample?.position ?? player.position }

    var duration: TimeInterval? {
        if let sample { return sample.duration }
        return player.duration
    }

    var repeatMode: RepeatMode { sample?.repeatMode ?? player.repeatMode }
    var shuffle: Bool { sample?.shuffle ?? player.shuffle }
    var queue: [QueueItem] { sample?.queue ?? player.queue }

    var currentIndex: Int? {
        if let sample { return sample.currentIndex }
        return player.currentIndex
    }

    /// 正在播放的电台（播普通列表为 nil）。
    var station: StationItem? {
        if let sample { return sample.station }
        return player.currentStation
    }

    /// 最近一次失败的是播放这个电台的命令（`player.lastErrorStation`，失败条据此用电台的文案）；示例内容为 nil。
    var lastErrorStation: StationItem? { isSample ? nil : player.lastErrorStation }

    /// 电台时队列不可编辑、随机 / 重复不可用（见 `QueueEditingPolicy`）。
    var queuePolicy: QueueEditingPolicy { QueueEditingPolicy(station: station) }

    func playability(of track: TrackItem) -> Playability {
        isSample ? .playable : player.playability(of: track)
    }
}

// MARK: - 命令

/// 正在播放页会发出的命令（PlayerCoordinator 遵守；单测用替身）。
@MainActor
protocol NowPlayingCommandSink: AnyObject {
    func togglePlayPause() async
    func skipToNext() async
    func skipToPrevious() async
    func retry() async
    func seek(to time: TimeInterval)
    func toggleShuffle()
    func cycleRepeat()
    func removeFromQueue(_ item: QueueItem)
    func moveQueue(from source: IndexSet, to destination: Int)
    func playEntry(id entryID: String) async
}

extension PlayerCoordinator: NowPlayingCommandSink {}

/// 页面的命令：实时模式交给协调器；示例模式（主题预览）一律不执行——控件不触发播放。
struct NowPlayingActions {
    private let sink: (any NowPlayingCommandSink)?

    init(mode: NowPlayingMode, sink: any NowPlayingCommandSink) {
        self.sink = mode.isLive ? sink : nil
    }

    /// 是否真的执行命令（示例模式为 false，队列也不可编辑）。
    var isInteractive: Bool { sink != nil }

    func togglePlayPause() async { await sink?.togglePlayPause() }
    func skipToNext() async { await sink?.skipToNext() }
    func skipToPrevious() async { await sink?.skipToPrevious() }
    func retry() async { await sink?.retry() }
    func seek(to time: TimeInterval) { sink?.seek(to: time) }
    func toggleShuffle() { sink?.toggleShuffle() }
    func cycleRepeat() { sink?.cycleRepeat() }
    func remove(_ item: QueueItem) { sink?.removeFromQueue(item) }
    /// 队列里点歌：跳到这一项并播放（协调器 `playEntry(id:)`）。
    func play(_ item: QueueItem) async { await sink?.playEntry(id: item.entryID) }

    /// “接下来”列表里的拖动排序（列表下标，SwiftUI onMove 语义）换成完整队列下标后交给协调器。
    func moveUpcoming(from source: IndexSet, to destination: Int, upcomingStart: Int) {
        let mapped = QueueIndexMapping.fullQueueMove(from: source, to: destination, upcomingStart: upcomingStart)
        sink?.moveQueue(from: mapped.source, to: mapped.destination)
    }
}

/// 队列页的下标换算（纯函数）。
nonisolated enum QueueIndexMapping {
    /// “接下来”在完整队列里的起点：当前曲目之后；没有当前曲目时为 0。
    static func upcomingStart(currentIndex: Int?, count: Int) -> Int {
        guard let currentIndex else { return 0 }
        return min(max(currentIndex + 1, 0), count)
    }

    static func fullQueueMove(from source: IndexSet, to destination: Int, upcomingStart: Int) -> (source: IndexSet, destination: Int) {
        (IndexSet(source.map { $0 + upcomingStart }), destination + upcomingStart)
    }
}

// MARK: - 进度与时间

/// 时间显示（纯函数）：m:ss，满 1 小时为 h:mm:ss；未知（nil、非有限值）为 `--:--`。
nonisolated enum NowPlayingTimeFormatter {
    static let unknown = "--:--"

    static func string(from seconds: TimeInterval?) -> String {
        guard let seconds, seconds.isFinite else { return unknown }
        let total = Int(min(max(0, seconds), 359_999))
        let hours = total / 3600
        let minutes = total % 3600 / 60
        let secs = total % 60
        let paddedSeconds = secs < 10 ? "0\(secs)" : "\(secs)"
        if hours > 0 {
            let paddedMinutes = minutes < 10 ? "0\(minutes)" : "\(minutes)"
            return "\(hours):\(paddedMinutes):\(paddedSeconds)"
        }
        return "\(minutes):\(paddedSeconds)"
    }

    /// 剩余时间 `-m:ss`；时长未知为 `--:--`。
    static func remaining(position: TimeInterval, duration: TimeInterval?) -> String {
        guard let duration, duration.isFinite else { return unknown }
        return "-" + string(from: max(0, duration - max(0, position)))
    }

    /// VoiceOver 朗读（如“3分钟15秒”）；未知为“未知”。
    static func spoken(_ seconds: TimeInterval?) -> String {
        guard let seconds, seconds.isFinite else { return String(localized: "未知") }
        let duration = Duration.seconds(Int(min(max(0, seconds), 359_999)))
        return duration.formatted(.units(allowed: [.hours, .minutes, .seconds], width: .wide))
    }
}

/// 进度条拖动逻辑（纯数据，单测覆盖）：拖动中只更新本地显示，松手才跳转且只跳一次；
/// 不在拖动时的取值变化（VoiceOver 调节）立即跳转。
nonisolated struct ProgressScrubber: Equatable, Sendable {
    private(set) var draggingValue: TimeInterval?

    var isDragging: Bool { draggingValue != nil }

    func displayedPosition(playerPosition: TimeInterval) -> TimeInterval {
        draggingValue ?? playerPosition
    }

    /// Slider 的 onEditingChanged：开始拖动时记下当前位置（返回 nil）；松手返回要跳转的位置（只一次）。
    mutating func editingChanged(_ isEditing: Bool, currentPosition: TimeInterval) -> TimeInterval? {
        if isEditing {
            draggingValue = currentPosition
            return nil
        }
        defer { draggingValue = nil }
        return draggingValue
    }

    /// 取值变化：拖动中只更新显示（返回 nil）；否则返回要跳转的位置。
    mutating func valueChanged(to value: TimeInterval) -> TimeInterval? {
        if isDragging {
            draggingValue = value
            return nil
        }
        return value
    }
}

// MARK: - 状态文案

extension RepeatMode {
    /// 正在播放页显示的循环模式名称。
    var nowPlayingTitle: String {
        switch self {
        case .off: String(localized: "不循环")
        case .all: String(localized: "列表循环")
        case .one: String(localized: "单曲循环")
        }
    }

    var nowPlayingSystemImage: String { self == .one ? "repeat.1" : "repeat" }
}

/// 播放状态提示（加载中 / 被打断 / 出错）；播放、暂停、无曲目时为 nil（无曲目另有空态）。
/// 出错的文案经 `PlayerErrorMessage`：`errorStation`（`player.lastErrorStation`）非 nil 时用电台的说法（如“播放电台需要 Apple Music 订阅”）。
struct NowPlayingStatusMessage: Equatable {
    let text: String
    let systemImage: String
    let showsProgress: Bool
    let showsRetry: Bool

    init?(status: PlayerStatus, errorStation: StationItem? = nil) {
        switch status {
        case .loading:
            text = String(localized: "正在加载…")
            systemImage = "hourglass"
            showsProgress = true
            showsRetry = false
        case .interrupted:
            text = String(localized: "播放已被打断，轻点播放继续")
            systemImage = "pause.circle"
            showsProgress = false
            showsRetry = false
        case .failed(let error):
            text = error.message(station: errorStation).title
            systemImage = "exclamationmark.triangle"
            showsProgress = false
            showsRetry = error.recoveryAction == .retry
        default:
            return nil
        }
    }
}
