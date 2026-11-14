import Foundation
import Observation

/// 歌曲多选的状态（资料库“选择”模式；重复曲目页 R4b 复用）。
///
/// - 只记选中的曲目与选中先后；显示顺序由调用方传入当前列表（`selectedTracks(orderedBy:)`），
///   所以改排序、筛选后选中的歌仍保留，按新的显示顺序返回。
/// - “全选”只选调用方传入的条目（资料库里即已加载的页），不替用户加载其余页。
@Observable
final class TrackSelectionModel {
    /// 是否处于选择模式。
    private(set) var isSelecting = false
    /// 选中曲目的 ID。
    private(set) var selectedIDs: Set<TrackItem.ID> = []
    /// 选中的曲目（按选中先后），用来返回已不在当前列表里的选中项。
    private var selectionOrder: [TrackItem] = []

    var count: Int { selectedIDs.count }
    var isEmpty: Bool { selectedIDs.isEmpty }

    /// 进入选择模式（已选的不变）。
    func begin() {
        isSelecting = true
    }

    /// 退出选择模式并清空。
    func end() {
        isSelecting = false
        clear()
    }

    func clear() {
        selectedIDs.removeAll()
        selectionOrder.removeAll()
    }

    func isSelected(_ track: TrackItem) -> Bool {
        selectedIDs.contains(track.id)
    }

    func toggle(_ track: TrackItem) {
        if selectedIDs.remove(track.id) != nil {
            selectionOrder.removeAll { $0.id == track.id }
        } else {
            selectedIDs.insert(track.id)
            selectionOrder.append(track)
        }
    }

    /// 全选：把 `tracks`（资料库里为已加载的条目）全部加入选中，已选的保留。
    func selectAll(_ tracks: [TrackItem]) {
        for track in tracks where selectedIDs.insert(track.id).inserted {
            selectionOrder.append(track)
        }
    }

    /// `tracks` 是否已全部选中（空列表为 false）。
    func containsAll(_ tracks: [TrackItem]) -> Bool {
        !tracks.isEmpty && tracks.allSatisfy { selectedIDs.contains($0.id) }
    }

    /// 选中的曲目，按 `displayed`（当前显示顺序）排列；不在其中的（如筛选后看不到了）按选中先后排在最后。
    func selectedTracks(orderedBy displayed: [TrackItem]) -> [TrackItem] {
        var remaining = selectedIDs
        var result: [TrackItem] = []
        result.reserveCapacity(remaining.count)
        for track in displayed where remaining.remove(track.id) != nil {
            result.append(track)
        }
        result += selectionOrder.filter { remaining.contains($0.id) }
        return result
    }
}

/// 多选界面的文案（纯函数）。
enum TrackSelectionText {
    static func selectedCount(_ count: Int) -> String {
        String(localized: "已选 \(count) 首")
    }

    /// 加入队列后的提示，如“已将 5 首歌加入播放队列（1 首无法播放，已跳过）”。
    static func queuedNotice(count: Int, skipped: Int, next: Bool) -> String {
        let base = next
            ? String(localized: "接下来依次播放所选的 \(count) 首歌")
            : String(localized: "已将 \(count) 首歌加入播放队列")
        guard skipped > 0 else { return base }
        return base + String(localized: "（\(skipped) 首无法播放，已跳过）")
    }

    static var nothingPlayable: String {
        String(localized: "所选歌曲目前都无法播放")
    }
}
