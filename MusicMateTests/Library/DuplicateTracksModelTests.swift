#if DEBUG_PANEL
import Foundation
import MusicMateCore
import Testing
@testable import MusicMate

/// 测试用的可调时钟。
@MainActor
private final class DuplicateTestClock {
    var now = Date(timeIntervalSince1970: 1_800_000_000)
}

/// 重复歌曲页（PRD FR-LIB-04）：读快照 → 主线程外检测 → 分区与计数；空状态；读取失败可重试；刷新重新拉取。
@MainActor
struct DuplicateTracksModelTests {
    private static let referenceDate = Date(timeIntervalSince1970: 1_800_000_000)

    private static func song(
        _ number: Int,
        title: String,
        artist: String = "测试艺人",
        album: String? = "专辑",
        duration: TimeInterval? = 200,
        isrc: String? = nil
    ) -> TrackItem {
        let id = "i.test-\(number)"
        return TrackItem(
            id: id,
            ref: TrackRef(libraryId: id, isrc: isrc)!,
            title: title,
            artistName: artist,
            albumTitle: album,
            duration: duration,
            source: .library
        )
    }

    private static func snapshot(_ items: [TrackItem]) -> LibrarySnapshot {
        LibrarySnapshot(items: items, loadedAt: referenceDate, isTruncated: false)
    }

    /// 假数据资料库：分区、计数与摘要和检测器一致；Mock 里的样例（原专辑 + 精选集、Remastered 标点不同）都在。
    @Test func loadPartitionsMockLibrary() async throws {
        let repository = MockMusicRepository(latency: .zero)
        let model = DuplicateTracksModel(provider: LibrarySnapshotProvider())
        #expect(model.status == .idle)
        await model.load(from: repository)

        let snapshot = try #require(model.library)
        let result = try #require(model.result)
        let expected = DuplicateDetector().groups(in: snapshot.ruleTracks)
        #expect(snapshot.items.count == repository.data.librarySongs.count)
        #expect(model.status == .results)
        #expect(result.sameRecording.map(\.id) == expected.filter { $0.kind == .sameRecording }.map(\.id))
        #expect(result.possibleDuplicates.map(\.id) == expected.filter { $0.kind == .possibleDuplicate }.map(\.id))
        #expect(result.groupCount == expected.count)
        #expect(result.trackCount == expected.reduce(0) { $0 + $1.tracks.count })
        #expect(DuplicateTracksText.summary(result) == "找到 \(expected.count) 组可能重复的歌曲（共 \(result.trackCount) 首）")

        let compilation = result.sameRecording.filter { group in group.items.contains { $0.albumTitle == "精选集" } }
        #expect(compilation.count == 2)
        #expect(compilation.allSatisfy { group in
            group.items.count == 2 && Set(group.items.map(\.ref.isrc)).count == 1 && Set(group.items.compactMap(\.albumTitle)).count == 2
        })
        let remastered = try #require(result.possibleDuplicates.first { group in group.items.contains { $0.title.hasSuffix(" (Remastered)") } })
        #expect(remastered.items.count == 2)
        #expect(remastered.items.allSatisfy { $0.ref.isrc == nil })
        #expect(remastered.items.contains { $0.title.hasSuffix(" - Remastered") })

        // 组内就是资料库里的条目（可空字段保持 nil，不填 0）。
        let songsByID = Dictionary(uniqueKeysWithValues: repository.data.librarySongs.map { ($0.id, $0) })
        #expect(result.displayedItems.allSatisfy { songsByID[$0.id] == $0 })
    }

    /// 假快照：ISRC 相同 → 同一录音；无 ISRC、标题只差大小写与标点、时长相近（逐个不超过 2 秒）→ 可能重复；版本标记不同不算。
    @Test func fakeSnapshotCountsGroupsAndTracks() async throws {
        let items = [
            Self.song(1, title: "Night Swim", album: "原专辑", isrc: "USTST2600001"),
            Self.song(2, title: "Unrelated", duration: 180),
            Self.song(3, title: "Coastline - Remastered", duration: 240),
            Self.song(4, title: "Night Swim", album: "精选集", isrc: "USTST2600001"),
            Self.song(5, title: "coastline (remastered)", duration: 241.5),
            Self.song(6, title: "Coastline – Remastered", duration: 243),
            Self.song(7, title: "Coastline (Live)", duration: 240),
        ]
        let model = DuplicateTracksModel(provider: LibrarySnapshotProvider())
        await model.show(Self.snapshot(items))

        let result = try #require(model.result)
        #expect(model.status == .results)
        #expect(!model.isComputing)
        #expect(result.sameRecording.map { $0.items.map(\.id) } == [["i.test-1", "i.test-4"]])
        #expect(result.sameRecording.allSatisfy { $0.kind == .sameRecording })
        #expect(result.possibleDuplicates.map { $0.items.map(\.id) } == [["i.test-3", "i.test-5", "i.test-6"]])
        #expect(result.groupCount == 2)
        #expect(result.trackCount == 5)
        #expect(DuplicateTracksText.summary(result) == "找到 2 组可能重复的歌曲（共 5 首）")
        #expect(result.displayedItems.map(\.id) == ["i.test-1", "i.test-4", "i.test-3", "i.test-5", "i.test-6"])
    }

    @Test func noDuplicatesShowsEmptyState() async throws {
        let items = [
            Self.song(1, title: "A"),
            Self.song(2, title: "B"),
            // 同名同艺人但时长差 60 秒：不算重复。
            Self.song(3, title: "A", duration: 260),
            // 两边 ISRC 不同：已确定是不同录音。
            Self.song(4, title: "C", isrc: "USTST2600002"),
            Self.song(5, title: "C", isrc: "USTST2600003"),
        ]
        let model = DuplicateTracksModel(provider: LibrarySnapshotProvider())
        await model.show(Self.snapshot(items))
        let result = try #require(model.result)
        #expect(model.status == .empty)
        #expect(result.isEmpty)
        #expect(result.groupCount == 0 && result.trackCount == 0)
        #expect(result.displayedItems.isEmpty)
    }

    @Test func snapshotFailureCanBeRetried() async throws {
        let repository = MockMusicRepository(latency: .zero)
        let model = DuplicateTracksModel(provider: LibrarySnapshotProvider())
        repository.failNextRequest(with: .network)
        await model.load(from: repository)
        #expect(model.status == .failed(.network))
        #expect(model.result == nil)
        #expect(model.library == nil)
        #expect(model.refreshFailure == nil)

        // "重试"
        await model.refresh(from: repository)
        #expect(model.status == .results)
        #expect(try #require(model.result).groupCount >= 3)

        // 已有结果时刷新失败：保留旧结果，另给出失败原因。
        repository.failNextRequest(with: .network)
        await model.refresh(from: repository)
        #expect(model.status == .results)
        #expect(model.refreshFailure == .network)
    }

    @Test func refreshRefetchesLibrary() async throws {
        let repository = MockMusicRepository(latency: .zero)
        let clock = DuplicateTestClock()
        let model = DuplicateTracksModel(provider: LibrarySnapshotProvider(now: { clock.now }))
        await model.load(from: repository)
        let first = try #require(model.result)
        let pages = repository.requestCount
        #expect(pages > 0)

        // 缓存有效期内再次打开：不重新拉取。
        clock.now += 5
        await model.load(from: repository)
        #expect(repository.requestCount == pages)
        #expect(model.library?.loadedAt == Self.referenceDate)

        // "刷新"：重新拉取全部分页并重新检测。
        await model.refresh(from: repository)
        #expect(repository.requestCount == pages * 2)
        #expect(model.library?.loadedAt == clock.now)
        #expect(model.result == first)
    }

    @Test func attributeTextNeverShowsMissingValuesAsZero() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let formatter = LibraryAttributeFormatter(now: Self.referenceDate, calendar: calendar, locale: Locale(identifier: "zh_CN"))
        var track = Self.song(1, title: "A", duration: nil)
        #expect(DuplicateTracksText.attributeLines(for: track, formatter: formatter) == ["时长未知", "播放次数未知", "加入时间未知"])
        #expect(DuplicateTracksText.accessibilityDescription(for: track, formatter: formatter) == "时长未知，播放次数未知，加入时间未知")

        track.duration = 185
        track.playCount = 0
        track.libraryAddedDate = Self.referenceDate
        #expect(DuplicateTracksText.attributeLines(for: track, formatter: formatter) == ["3:05", "未播放过", "今天加入"])
        #expect(DuplicateTracksText.accessibilityDescription(for: track, formatter: formatter) == "时长 3:05，未播放过，今天加入")
        #expect(DuplicateTracksText.duration(0) == "时长未知")
    }

    @Test func demoScreenParsesDuplicates() {
        #expect(AppDemoScreen.parse("duplicates") == .duplicates)
    }
}
#endif
