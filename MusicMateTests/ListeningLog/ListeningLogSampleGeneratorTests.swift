#if DEBUG_PANEL
import Foundation
import MusicMateCore
import Testing
@testable import MusicMate

@MainActor
struct ListeningLogSampleGeneratorTests {
    /// 假数据参考时间之后 12 天上午 9 点（UTC）。
    private let now = MockMusicData.referenceDate.addingTimeInterval(12 * 86_400 + 9 * 3_600)

    /// 与调试面板一致：Mock 资料库按标题排序的前 100 首。
    private func mockLibrary() async throws -> [TrackItem] {
        let repository = MockMusicRepository(latency: .zero)
        return try await repository.librarySongs(LibraryQuery(limit: ListeningLogSampleGenerator.librarySampleSize)).items
    }

    @Test func eventsComeFromLibraryWithinLast30Days() async throws {
        let library = try await mockLibrary()
        let events = ListeningLogSampleGenerator.events(library: library, now: now, seed: 7)

        #expect(events.count >= 30)
        let refs = Set(library.map(\.ref))
        #expect(events.allSatisfy { refs.contains($0.track) })
        let earliest = now.addingTimeInterval(-30 * 86_400)
        #expect(events.allSatisfy { $0.startAt >= earliest && $0.startAt <= now })
        #expect(events.map(\.startAt) == events.map(\.startAt).sorted())
        // 结束方式与时长多样；前一条听完才开始下一条（不重叠）；分布在多天。
        #expect(Set(events.map(\.endReason)) == Set(ListeningEndReason.allCases))
        #expect(Set(events.map(\.observedSeconds)).count >= 20)
        for (earlier, later) in zip(events, events.dropFirst()) {
            #expect(earlier.startAt.addingTimeInterval(earlier.observedSeconds) <= later.startAt)
        }
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        #expect(Set(events.map { utc.startOfDay(for: $0.startAt) }).count >= 5)
        #expect(ListeningLogSampleGenerator.events(library: library, now: now, seed: 7, count: 10).count == 30)
    }

    @Test func sameSeedIsStable() async throws {
        let library = try await mockLibrary()
        let first = ListeningLogSampleGenerator.events(library: library, now: now, seed: 42)
        let second = ListeningLogSampleGenerator.events(library: library, now: now, seed: 42)
        #expect(first == second)
        #expect(first != ListeningLogSampleGenerator.events(library: library, now: now, seed: 43))
    }

    /// 1.2 用这批示例演示本地推荐：同一批资料库歌曲（以及完整的 Mock 资料库）都至少出 2 张卡片。
    @Test(arguments: [1, 2, 3, 42, ListeningLogSampleGenerator.defaultSeed] as [UInt64])
    func mockLibraryYieldsLocalRecommendationCards(seed: UInt64) async throws {
        let library = try await mockLibrary()
        let events = ListeningLogSampleGenerator.events(library: library, now: now, seed: seed)

        let result = LocalRecommender.recommend(events: events, library: library.map(LibrarySnapshot.ruleTrack(from:)), now: now)
        #expect(result.cards.count >= 2)
        #expect(Set(result.cards.map(\.kind)).isSuperset(of: [.recentArtist, .highCompletionGenres, .exploration]))

        let full = MockMusicData(seed: MockMusicRepository.defaultSeed).librarySongs.map(LibrarySnapshot.ruleTrack(from:))
        #expect(LocalRecommender.recommend(events: events, library: full, now: now).cards.count >= 2)
    }

    @Test func singleArtistLibraryStillYieldsTwoCards() {
        let library = (1 ... 3).map { index in
            TrackItem(
                id: "i.\(index)", ref: TrackRef(libraryId: "i.\(index)", isrc: nil)!, title: "歌 \(index)",
                artistName: "某乐队", duration: 200, genreNames: ["爵士", "音乐"], source: .library
            )
        }
        let events = ListeningLogSampleGenerator.events(library: library, now: now, seed: 5)
        #expect(events.count >= 30)
        let result = LocalRecommender.recommend(events: events, library: library.map(LibrarySnapshot.ruleTrack(from:)), now: now)
        #expect(Set(result.cards.map(\.kind)).isSuperset(of: [.recentArtist, .highCompletionGenres]))
    }

    @Test func emptyLibraryYieldsNoEvents() {
        #expect(ListeningLogSampleGenerator.events(library: [], now: now, seed: 1).isEmpty)
    }
}
#endif
