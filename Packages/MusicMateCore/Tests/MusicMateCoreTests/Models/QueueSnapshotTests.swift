import Foundation
import Testing
@testable import MusicMateCore

struct QueueSnapshotTests {
    /// 条目 i 的 catalogId 为 "i"。
    private func makeEntries(_ count: Int, durationSeconds: Double? = 180) throws -> [QueueSnapshot.Entry] {
        try (0..<count).map { index in
            let ref = try #require(TrackRef(catalogId: String(index)))
            return QueueSnapshot.Entry(ref: ref, title: "曲目 \(index)", durationSeconds: durationSeconds)
        }
    }

    /// 2027-01-15T08:00:00Z。ISO 8601 只存到秒，往返测试用整秒时间。
    private static let fixedDate = Date(timeIntervalSince1970: 1_800_000_000)

    // MARK: - 基本属性

    @Test func defaultSnapshotIsEmpty() {
        let snapshot = QueueSnapshot()
        #expect(snapshot.isEmpty)
        #expect(snapshot.currentEntry == nil)
        #expect(snapshot.version == QueueSnapshot.currentVersion)
        #expect(snapshot.repeatMode == .off)
    }

    @Test func currentEntryRequiresIndexInRange() throws {
        let entries = try makeEntries(3)
        #expect(QueueSnapshot(entries: entries, currentIndex: 1).currentEntry == entries[1])
        #expect(QueueSnapshot(entries: entries, currentIndex: 3).currentEntry == nil)
        #expect(QueueSnapshot(entries: entries, currentIndex: -1).currentEntry == nil)
        #expect(QueueSnapshot(entries: entries, currentIndex: nil).currentEntry == nil)
        #expect(!QueueSnapshot(entries: entries).isEmpty)
    }

    // MARK: - normalized：currentIndex

    @Test func normalizedClearsIndexWhenQueueIsEmpty() {
        #expect(QueueSnapshot(entries: [], currentIndex: 2).normalized().currentIndex == nil)
    }

    @Test(arguments: [(-5, 0), (0, 0), (2, 2), (3, 2), (Int.max, 2), (Int.min, 0)])
    func normalizedClampsCurrentIndex(index: Int, expected: Int) throws {
        let entries = try makeEntries(3)
        let snapshot = QueueSnapshot(entries: entries, currentIndex: index).normalized()
        #expect(snapshot.currentIndex == expected)
    }

    @Test func normalizedKeepsNilIndexForNonEmptyQueue() throws {
        let entries = try makeEntries(3)
        #expect(QueueSnapshot(entries: entries, currentIndex: nil).normalized().currentIndex == nil)
    }

    // MARK: - normalized：播放位置与时长

    /// (原始位置, 当前曲目时长, 期望位置)
    static let positionCases: [(Double, Double?, Double)] = [
        (-5, 180, 0),
        (42.5, 180, 42.5),
        (500, 180, 180),
        (500, nil, 500),
        (.nan, 180, 0),
        (.infinity, 180, 0),
        (-.infinity, nil, 0),
    ]

    @Test(arguments: positionCases)
    func normalizedClampsPosition(position: Double, duration: Double?, expected: Double) throws {
        let entries = try makeEntries(2, durationSeconds: duration)
        let snapshot = QueueSnapshot(
            entries: entries,
            currentIndex: 1,
            positionSeconds: position
        ).normalized()
        #expect(snapshot.positionSeconds == expected)
    }

    @Test func normalizedOnlyClampsPositionAgainstCurrentEntryDuration() throws {
        var entries = try makeEntries(2, durationSeconds: 300)
        entries[0].durationSeconds = 60
        let snapshot = QueueSnapshot(entries: entries, currentIndex: 1, positionSeconds: 200).normalized()
        #expect(snapshot.positionSeconds == 200)
    }

    @Test(arguments: [Double.nan, .infinity, -1, 0])
    func normalizedTreatsInvalidDurationAsUnknown(duration: Double) throws {
        let entries = try makeEntries(2, durationSeconds: duration)
        let snapshot = QueueSnapshot(
            entries: entries,
            currentIndex: 0,
            positionSeconds: 500
        ).normalized()
        #expect(snapshot.entries.allSatisfy { $0.durationSeconds == nil })
        #expect(snapshot.positionSeconds == 500)
    }

    // MARK: - normalized：截取

    /// (总条数, 原 currentIndex, 期望首条 catalogId, 期望 currentIndex)
    static let truncationCases: [(Int, Int?, String, Int?)] = [
        (1200, 600, "350", 250),   // 中间：前 250 条、后 249 条
        (1200, 10, "0", 10),       // 靠近开头：从头保留
        (1200, 1190, "700", 490),  // 靠近结尾：保留最后 500 条
        (1200, 5000, "700", 499),  // 越界：先钳到 1199
        (1200, nil, "0", nil),     // 没有当前曲目：保留开头
        (500, 499, "0", 499),      // 恰好 500 条：不截
    ]

    @Test(arguments: truncationCases)
    func normalizedTruncatesAroundCurrentEntry(
        count: Int, index: Int?, firstCatalogId: String, expectedIndex: Int?
    ) throws {
        let entries = try makeEntries(count)
        let original = QueueSnapshot(entries: entries, currentIndex: index)
        let snapshot = original.normalized()

        #expect(snapshot.entries.count == min(count, QueueSnapshot.maxEntries))
        #expect(snapshot.entries.first?.ref.catalogId == firstCatalogId)
        #expect(snapshot.currentIndex == expectedIndex)
        if let index {
            #expect(snapshot.currentEntry == original.entries[min(index, count - 1)])
        }
    }

    @Test func normalizedIsIdempotent() throws {
        let entries = try makeEntries(800, durationSeconds: 100)
        let snapshot = QueueSnapshot(
            entries: entries,
            currentIndex: 700,
            positionSeconds: 1000
        ).normalized()
        #expect(snapshot.positionSeconds == 100)
        #expect(snapshot.normalized() == snapshot)
    }

    // MARK: - Codable

    @Test func codableRoundTrip() throws {
        var entries = try makeEntries(2)
        entries[0].artistName = "艺人"
        entries[0].albumTitle = "专辑"
        entries[0].artworkURL = URL(string: "https://example.com/artwork/1.jpg")
        entries[1].durationSeconds = nil
        let snapshot = QueueSnapshot(
            entries: entries,
            currentIndex: 1,
            positionSeconds: 12.5,
            shuffle: true,
            repeatMode: .all,
            savedAt: Self.fixedDate
        )

        let data = try JSONFileStore.makeEncoder().encode(snapshot)
        #expect(try JSONFileStore.makeDecoder().decode(QueueSnapshot.self, from: data) == snapshot)
    }

    @Test func decodesStoredFormat() throws {
        let json = #"""
        {"currentIndex":0,"entries":[{"ref":{"catalogId":"100"},"title":"曲目"}],"positionSeconds":3,
         "repeatMode":"one","savedAt":"2027-01-15T08:00:00Z","shuffle":false,"version":1}
        """#
        let snapshot = try JSONFileStore.makeDecoder().decode(QueueSnapshot.self, from: Data(json.utf8))
        #expect(snapshot.repeatMode == .one)
        #expect(snapshot.savedAt == Self.fixedDate)
        #expect(snapshot.currentEntry?.ref.catalogId == "100")
        #expect(snapshot.currentEntry?.artistName == nil)
        #expect(snapshot.currentEntry?.durationSeconds == nil)
    }

    @Test func entryWithoutValidTrackRefFailsDecoding() {
        let json = #"""
        {"entries":[{"ref":{"libraryId":" "},"title":"曲目"}],"positionSeconds":0,
         "repeatMode":"off","savedAt":"2027-01-15T08:00:00Z","shuffle":false,"version":1}
        """#
        #expect(throws: DecodingError.self) {
            try JSONFileStore.makeDecoder().decode(QueueSnapshot.self, from: Data(json.utf8))
        }
    }
}
