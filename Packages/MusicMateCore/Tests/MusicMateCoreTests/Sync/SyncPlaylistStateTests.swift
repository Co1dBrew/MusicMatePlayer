import Foundation
import Testing
@testable import MusicMateCore

/// 歌单同步（FR-SYNC-01、E2E-30）：按条目合并、删除同步、两边加同一首只留一条、删除歌单胜出。
struct SyncPlaylistStateTests {
    private typealias F = SyncFixture

    @Test("E2E-30：两边离线各加不同的歌、各删一首，双向合并后一致：新增的都在，删掉的都不在")
    func offlineEditsConverge() {
        var a = F.basePlaylist()
        var b = F.basePlaylist()
        a.addEntry(F.seed(5, entry: 205, at: 50, device: "A"), origin: "A")
        a.removeEntry(id: F.uuid(102), at: F.date(51), origin: "A")
        b.addEntry(F.seed(6, entry: 306, at: 40, device: "B"), origin: "B")
        b.removeEntry(id: F.uuid(103), at: F.date(41), origin: "B")

        let onA = a.merged(with: b)
        let onB = b.merged(with: a)
        #expect(onA == onB)
        #expect(F.titles(onA) == ["s5", "s6", "s4", "s1"])
    }

    @Test("两边删同一首、一边删另一边没动的：合并后都不在，新加的在；删掉的只留墓碑")
    func removalsOfSameAndUntouchedEntries() {
        var a = F.basePlaylist()
        var b = F.basePlaylist()
        a.removeEntry(id: F.uuid(102), at: F.date(30), origin: "A")
        a.addEntry(F.seed(5, entry: 205, at: 33, device: "A"), origin: "A")
        b.removeEntry(id: F.uuid(102), at: F.date(31), origin: "B")
        b.removeEntry(id: F.uuid(104), at: F.date(32), origin: "B")

        let onA = a.merged(with: b)
        #expect(onA == b.merged(with: a))
        #expect(F.titles(onA) == ["s5", "s3", "s1"])
        #expect(onA.entries[F.uuid(102)]?.isDeleted == true)
        #expect(onA.entries[F.uuid(102)]?.content == nil)
        #expect(onA.entries[F.uuid(104)]?.isDeleted == true)
    }

    @Test("两边离线都加了同一首（资料库 ID 不同、曲库 ID 相同）：合并后只留一条，两边留的是同一条")
    func concurrentAddsOfSameSongKeepOne() {
        var a = F.basePlaylist()
        var b = F.basePlaylist()
        a.addEntry(F.seed(7, entry: 207, at: 60, device: "A"), origin: "A")
        b.addEntry(F.seed(7, entry: 307, at: 65, device: "B"), origin: "B")

        let onA = a.merged(with: b)
        let onB = b.merged(with: a)
        #expect(onA == onB)
        #expect(F.titles(onA) == ["s7", "s4", "s3", "s2", "s1"])
        // 留加入较早的一条（A 的）。
        #expect(onA.liveEntries.first?.id == F.uuid(207))
        #expect(onB.liveEntries.first?.id == F.uuid(207))

        // 加入时间相同时按条目 UUID 裁决，结果同样确定。
        var c = F.basePlaylist()
        var d = F.basePlaylist()
        c.addEntry(F.seed(7, entry: 407, at: 70, device: "A"), origin: "A")
        d.addEntry(F.seed(7, entry: 408, at: 70, device: "B"), origin: "B")
        #expect(c.merged(with: d).liveEntries.first?.id == F.uuid(407))
        #expect(d.merged(with: c).liveEntries.first?.id == F.uuid(407))
        #expect(F.titles(c.merged(with: d)).filter { $0 == "s7" }.count == 1)
    }

    @Test("删掉显示的那条时，被去重隐藏的同一首一起删掉；和旧状态再合并也不会冒出来")
    func removingDeduplicatedSongRemovesHiddenCopies() {
        var a = F.basePlaylist()
        var b = F.basePlaylist()
        a.addEntry(F.seed(7, entry: 207, at: 60, device: "A"), origin: "A")
        b.addEntry(F.seed(7, entry: 307, at: 65, device: "B"), origin: "B")
        var merged = a.merged(with: b)
        merged.removeEntry(id: F.uuid(207), at: F.date(80), origin: "A")

        #expect(!F.titles(merged).contains("s7"))
        #expect(merged.entries[F.uuid(307)]?.isDeleted == true)
        #expect(!F.titles(merged.merged(with: b)).contains("s7"))
        #expect(!F.titles(b.merged(with: merged)).contains("s7"))
    }

    @Test("一边删除歌单、另一边离线加歌改名：删除胜出，两边一致，之后的修改也不会让它复活")
    func playlistDeletionWins() {
        var a = F.basePlaylist()
        var b = F.basePlaylist()
        a.delete(at: F.date(100), origin: "A")
        b.addEntry(F.seed(8, entry: 308, at: 200, device: "B"), origin: "B")
        b.rename(to: "新名字", at: F.date(201), origin: "B")

        let onA = a.merged(with: b)
        #expect(onA == b.merged(with: a))
        #expect(onA.isDeleted)
        #expect(onA.liveEntries.isEmpty)
        #expect(onA.entries.isEmpty)

        var later = onA
        later.addEntry(F.seed(9, entry: 309, at: 300), origin: "A")
        later.rename(to: "再改", at: F.date(301), origin: "A")
        #expect(later == onA)
    }

    @Test("改名与排序按 LWW，较晚的胜出；默认新加的在前，手动排序改排序键")
    func renameAndMoveAreLastWriterWins() {
        var a = F.basePlaylist()
        var b = F.basePlaylist()
        a.rename(to: "早上", at: F.date(10), origin: "A")
        b.rename(to: "晚上", at: F.date(20), origin: "B")
        // A 把 s1 移到最上面；B 稍后把 s1 移到 s3 与 s2 之间。
        a.moveEntry(id: F.uuid(101), to: SyncPlaylistState.defaultPosition(for: F.date(1_000)), at: F.date(30), origin: "A")
        let between = (SyncPlaylistState.defaultPosition(for: F.date(3)) + SyncPlaylistState.defaultPosition(for: F.date(2))) / 2
        b.moveEntry(id: F.uuid(101), to: between, at: F.date(40), origin: "B")

        #expect(F.titles(a) == ["s1", "s4", "s3", "s2"])
        let merged = a.merged(with: b)
        #expect(merged == b.merged(with: a))
        #expect(merged.name.value == "晚上")
        #expect(F.titles(merged) == ["s4", "s3", "s1", "s2"])
    }

    @Test("从本机数据建初始状态：保持给定的显示顺序（加入时间相同也不乱）")
    func fromLocalKeepsGivenOrder() {
        let state = SyncPlaylistState.fromLocal(
            id: F.uuid(2),
            name: "专辑",
            createdAt: F.date(0),
            entries: [F.seed(1, entry: 11, at: 5), F.seed(2, entry: 12, at: 5), F.seed(3, entry: 13, at: 5), F.seed(4, entry: 14, at: 1)],
            origin: "B"
        )
        #expect(F.titles(state) == ["s1", "s2", "s3", "s4"])
        #expect(state.name.value == "专辑")
        #expect(state.name.origin == "B")
        #expect(state.liveEntries.map(\.id) == [11, 12, 13, 14].map(F.uuid))
    }

    @Test("删掉本机还不认识的条目：记一个墓碑，之后合并进来的这条仍是删除状态")
    func removingUnknownEntryLeavesTombstone() {
        var a = F.basePlaylist()
        var b = F.basePlaylist()
        b.addEntry(F.seed(5, entry: 205, at: 50, device: "B"), origin: "B")
        a.removeEntry(id: F.uuid(205), at: F.date(60), origin: "A")

        #expect(a.entries[F.uuid(205)]?.isDeleted == true)
        #expect(!F.titles(a.merged(with: b)).contains("s5"))
        #expect(a.merged(with: b) == b.merged(with: a))
    }
}
