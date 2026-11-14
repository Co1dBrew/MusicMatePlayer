import Foundation
import SwiftUI

/// 播放队列与播放模式的哪些操作可用（纯数据，可单测）。
/// 电台（`PlayerCoordinator.currentStation != nil`）的曲目由 Apple Music 安排：不能删除、拖动排序、插队、点歌跳转，也不支持随机与重复；
/// 播普通歌曲列表时全部可用。协调器拦插队（`PlayerError.stationQueueNotEditable`），界面也按这里
/// 隐藏歌曲行的插队操作、禁用多选栏的加入队列；删除、排序、随机、重复由界面按这里隐藏 / 禁用（MusicKit 电台对这些命令的反应待真机验证）。示例内容（主题预览）不播电台，全部按普通列表显示。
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

    init(station: StationItem?) {
        self.station = station
    }

    var isStation: Bool { station != nil }

    /// 电台时以上操作都不可用，普通列表都可用。
    func allows(_ operation: Operation) -> Bool {
        switch operation {
        case .remove, .reorder, .insert, .shuffle, .repeatMode, .jump:
            station == nil
        }
    }

    /// 队列可以删除、拖动排序（队列页的“编辑”、左滑与 VoiceOver 操作）。
    var allowsQueueEditing: Bool { allows(.remove) && allows(.reorder) }

    /// 队列页标题下的说明；普通列表为 nil。
    var queueNote: String? {
        isStation ? String(localized: "电台的曲目由 Apple Music 安排") : nil
    }

    /// 多选操作栏的“播放下一首”“稍后播放”禁用时栏内的说明；可以插队时为 nil。
    var insertUnavailableNote: String? {
        allows(.insert) ? nil : String(localized: "正在播放电台，不能加入队列")
    }

    /// 随机 / 重复按钮禁用时的无障碍提示；可用时为 nil。
    var playbackModesUnavailableHint: String? {
        isStation ? String(localized: "电台不支持随机和重复") : nil
    }

    /// 正在播放页曲目信息上方的电台标签：“正在播放电台：X”；普通列表为 nil。
    var nowPlayingLabel: String? {
        station.map { String(localized: "正在播放电台：\($0.name)") }
    }

    /// 电台标签的无障碍朗读：直播电台另读“直播”。
    var nowPlayingAccessibilityLabel: String? {
        guard let station, let label = nowPlayingLabel else { return nil }
        return station.isLive ? String(localized: "\(label)，直播") : label
    }
}

/// 正在播放页曲目信息上方的电台小标签：“正在播放电台：X”（直播电台加“直播”标记）。
/// 放在 `NowPlayingTrackInfo` 里，classic / vinyl 模板与常驻栏都在曲目标题上方显示，不改动各模板的分区。
struct NowPlayingStationTag: View {
    let policy: QueueEditingPolicy

    @Environment(\.theme) private var theme

    var body: some View {
        if let station = policy.station, let label = policy.nowPlayingLabel {
            HStack(spacing: 6) {
                Image(systemName: "dot.radiowaves.left.and.right")
                    .accessibilityHidden(true)
                Text(verbatim: label)
                    .lineLimit(1)
                if station.isLive {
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
