import Foundation
import MusicMateCore
import Testing
@testable import MusicMate

@MainActor
@Suite("歌曲多选")
struct TrackSelectionModelTests {
    static func track(_ number: Int) -> TrackItem {
        TrackItem(
            id: "i.\(number)",
            ref: TrackRef(libraryId: "i.\(number)")!,
            title: "歌曲 \(number)",
            artistName: "艺人",
            source: .library
        )
    }

    static func tracks(_ numbers: [Int]) -> [TrackItem] {
        numbers.map(track)
    }

    @Test("点按切换选中，数量随之变化")
    func togglesSelection() {
        let selection = TrackSelectionModel()
        selection.begin()
        selection.toggle(Self.track(1))
        selection.toggle(Self.track(2))
        #expect(selection.isSelecting)
        #expect(selection.count == 2)
        #expect(selection.isSelected(Self.track(1)))

        selection.toggle(Self.track(1))
        #expect(!selection.isSelected(Self.track(1)))
        #expect(selection.count == 1)
        #expect(selection.selectedTracks(orderedBy: Self.tracks([1, 2, 3])).map(\.id) == ["i.2"])
    }

    @Test("全选只选传入（已加载）的条目，之前选的保留")
    func selectAllCoversOnlyLoadedTracks() {
        let selection = TrackSelectionModel()
        selection.begin()
        selection.toggle(Self.track(9))
        let loaded = Self.tracks([1, 2, 3])
        #expect(!selection.containsAll(loaded))

        selection.selectAll(loaded)
        #expect(selection.count == 4)
        #expect(selection.containsAll(loaded))
        #expect(!selection.containsAll(Self.tracks([1, 2, 3, 4])))
        #expect(!selection.containsAll([]))

        selection.selectAll(loaded)
        #expect(selection.count == 4)
    }

    @Test("按显示顺序返回；不在当前列表里的按选中先后排在最后")
    func returnsTracksInDisplayOrder() {
        let selection = TrackSelectionModel()
        selection.begin()
        for number in [3, 7, 1, 5] {
            selection.toggle(Self.track(number))
        }
        // 改排序后的显示顺序：5、3、1；7 已被筛掉。
        let displayed = Self.tracks([5, 4, 3, 2, 1])
        #expect(selection.selectedTracks(orderedBy: displayed).map(\.id) == ["i.5", "i.3", "i.1", "i.7"])
        #expect(selection.selectedTracks(orderedBy: []).map(\.id) == ["i.3", "i.7", "i.1", "i.5"])
    }

    @Test("清空保留选择模式；完成退出选择模式并清空")
    func clearAndEnd() {
        let selection = TrackSelectionModel()
        selection.begin()
        selection.selectAll(Self.tracks([1, 2]))
        selection.clear()
        #expect(selection.isSelecting)
        #expect(selection.isEmpty)
        #expect(selection.selectedTracks(orderedBy: Self.tracks([1, 2])).isEmpty)

        selection.selectAll(Self.tracks([1, 2]))
        selection.end()
        #expect(!selection.isSelecting)
        #expect(selection.count == 0)
        #expect(selection.selectedTracks(orderedBy: []).isEmpty)
    }

    @Test("加入队列提示文案")
    func queuedNoticeText() {
        #expect(TrackSelectionText.queuedNotice(count: 3, skipped: 0, next: false) == "已将 3 首歌加入播放队列")
        #expect(TrackSelectionText.queuedNotice(count: 2, skipped: 1, next: true) == "接下来依次播放所选的 2 首歌（1 首无法播放，已跳过）")
    }
}
