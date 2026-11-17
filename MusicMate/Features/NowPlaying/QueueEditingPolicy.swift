import Foundation
import SwiftUI

/// 播放队列与播放模式的哪些操作可用（纯数据，可单测）。
/// 电台（`PlayerCoordinator.currentStation != nil`）的曲目由 Apple Music 安排；个性化流（`currentStream != nil`，如“猜你喜欢”）的
/// 下一首由提供者现场挑选：两者都不能删除、拖动排序、插队、点歌跳转，也不支持随机与重复；播普通歌曲列表时全部可用。
/// 协调器拦插队（`PlayerError.stationQueueNotEditable` / `.streamQueueNotEditable`），界面也按这里
/// 隐藏歌曲行的插队操作、禁用多选栏的加入队列；删除、排序、随机、重复由界面按这里隐藏 / 禁用（电台：MusicKit 对这些命令的反应待真机验证；
/// 流：协调器同样忽略这些命令）。示例内容（主题预览）不播电台和流，全部按普通列表显示。
nonisolated struct QueueEditingPolicy: Equatable, Sendable {
    nonisolated enum Operation: CaseIterable, Sendable {
        /// 从队列移除（左滑、“编辑”、VoiceOver“从队列移除”）。
        case remove
        /// 拖动排序（含 VoiceOver“上移 / 下移”）。
        case reorder
        /// “下一首播放”“加入队列”。
        case insert
        /// 随机播放。
        case shuffle
        /// 重复（循环模式）。
        case repeatMode
        /// 在队列里点某一首跳过去播放（`PlayerCoordinator.playEntry(id:)`）。
        case jump
    }

    /// 正在播放的电台；播普通列表为 nil。
    let station: StationItem?
    /// 正在播放的个性化流；不在流模式为 nil（与电台互斥）。
    let stream: PlaybackStreamInfo?

    init(station: StationItem?, stream: PlaybackStreamInfo? = nil) {
        self.station = station
        self.stream = stream
    }

    var isStation: Bool { station != nil }
    var isStream: Bool { stream != nil }

    /// 电台、个性化流时以上操作都不可用，普通列表都可用。
    func allows(_ operation: Operation) -> Bool {
        switch operation {
        case .remove, .reorder, .insert, .shuffle, .repeatMode, .jump:
            station == nil && stream == nil
        }
    }

    /// 队列可以删除、拖动排序（队列页的“编辑”、左滑与 VoiceOver 操作）。
    var allowsQueueEditing: Bool { allows(.remove) && allows(.reorder) }

    /// 队列页是否显示“接下来”：个性化流的下一首由提供者现场挑选，不显示（引擎里预取的那一首也不显示），只显示正在播放。
    var showsUpcoming: Bool { stream == nil }

    /// 队列页标题下的说明；普通列表为 nil。
    var queueNote: String? {
        if let stream { return stream.queueNote ?? String(localized: "\(stream.title)会根据你的喜好实时挑选下一首") }
        return isStation ? String(localized: "电台的曲目由 Apple Music 安排") : nil
    }

    /// 多选操作栏的“播放下一首”“稍后播放”禁用时栏内的说明；可以插队时为 nil。
    var insertUnavailableNote: String? {
        guard !allows(.insert) else { return nil }
        if let stream { return String(localized: "\(stream.title)播放中不能插队") }
        return String(localized: "正在播放电台，不能加入队列")
    }

    /// 随机 / 重复按钮禁用时的无障碍提示；可用时为 nil。
    var playbackModesUnavailableHint: String? {
        if let stream { return String(localized: "\(stream.title)不支持随机和重复") }
        return isStation ? String(localized: "电台不支持随机和重复") : nil
    }

    /// 正在播放页曲目信息上方的标签：电台“正在播放电台：X”、个性化流“正在播放：猜你喜欢”；普通列表为 nil。
    var nowPlayingLabel: String? {
        if let stream { return String(localized: "正在播放：\(stream.title)") }
        return station.map { String(localized: "正在播放电台：\($0.name)") }
    }

    /// 标签的无障碍朗读：直播电台另读“直播”。
    var nowPlayingAccessibilityLabel: String? {
        guard let label = nowPlayingLabel else { return nil }
        guard stream == nil, let station else { return label }
        return station.isLive ? String(localized: "\(label)，直播") : label
    }
}

extension PlayerCoordinator {
    /// 当前队列的编辑策略（电台、个性化流时不能插队等，见 `QueueEditingPolicy`）。
    var queueEditingPolicy: QueueEditingPolicy {
        QueueEditingPolicy(station: currentStation, stream: currentStream)
    }
}

/// 队列页显示的内容（纯数据，可单测）：正在播放的一项与“接下来”。个性化流不显示“接下来”（`QueueEditingPolicy.showsUpcoming`）。
struct QueueDisplay {
    let current: QueueItem?
    /// “接下来”的条目；不显示时（`showsUpcoming` 为 false）为空。
    let upcoming: [QueueItem]
    /// `upcoming` 第一项在整个队列里的下标（拖动排序换算用）。
    let upcomingStart: Int
    let showsUpcoming: Bool

    init(queue: [QueueItem], currentIndex: Int?, policy: QueueEditingPolicy) {
        let index = currentIndex.flatMap { queue.indices.contains($0) ? $0 : nil }
        current = index.map { queue[$0] }
        upcomingStart = QueueIndexMapping.upcomingStart(currentIndex: index, count: queue.count)
        showsUpcoming = policy.showsUpcoming
        upcoming = showsUpcoming ? Array(queue[upcomingStart...]) : []
    }
}

/// 正在播放页曲目信息上方的小标签：电台“正在播放电台：X”（直播电台加“直播”标记）、个性化流“正在播放：猜你喜欢”。
/// 放在 `NowPlayingTrackInfo` 里，classic / vinyl 模板与常驻栏都在曲目标题上方显示，不改动各模板的分区。
struct NowPlayingStationTag: View {
    let policy: QueueEditingPolicy

    @Environment(\.theme) private var theme

    var body: some View {
        if let label = policy.nowPlayingLabel {
            HStack(spacing: 6) {
                Image(systemName: policy.isStream ? "sparkles" : "dot.radiowaves.left.and.right")
                    .accessibilityHidden(true)
                Text(verbatim: label)
                    .lineLimit(1)
                // 直播标记只属于电台，个性化流不套用。
                if !policy.isStream, policy.station?.isLive == true {
                    StationLiveBadge()
                }
            }
            .themedFont(.footnote, weight: .semibold)
            .foregroundStyle(theme.colors.accent)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: policy.nowPlayingAccessibilityLabel ?? label))
        }
    }
}
