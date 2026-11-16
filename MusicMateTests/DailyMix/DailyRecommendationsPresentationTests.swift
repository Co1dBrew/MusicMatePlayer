import Foundation
import MusicMateCore
import Testing
@testable import MusicMate

/// 每日推荐页与入口卡片的显示规则（`DailyRecommendationsPresentation`）。
@MainActor
struct DailyRecommendationsPresentationTests {
    private typealias P = DailyRecommendationsPresentation

    /// Mock 资料库的前几首歌的引用（各不相同）。
    private static let refs = MockMusicRepository(latency: .zero).data.librarySongs.prefix(4).map(\.ref)

    private static func item(_ index: Int, inLibrary: Bool, source: DailyMixSource) -> DailyMixItem {
        DailyMixItem(track: refs[index], title: "歌 \(index)", artistName: "艺人 \(index)", isInLibrary: inLibrary, source: source)
    }

    private static func entry(_ index: Int, resolved: Bool, inLibrary: Bool = true) -> DailyRecommendationEntry {
        let item = item(
            index, inLibrary: inLibrary,
            source: inLibrary ? .library(reasonMessage: "你常听") : .artistTopSongs(artistName: "艺人")
        )
        return DailyRecommendationEntry(track: DailyRecommendationsModel.placeholder(for: item), item: item, isResolved: resolved)
    }

    @Test func dateLineUsesMonthAndDayOfTheDayKey() {
        #expect(P.dateLine(dayKey: "2026-11-15") == "11月15日 · 每天更新")
        #expect(P.dateLine(dayKey: "2027-01-05") == "1月5日 · 每天更新")
        #expect(P.dateLine(dayKey: "2026-13-01") == "每天更新")
        #expect(P.dateLine(dayKey: "坏的日键") == "每天更新")
        #expect(P.countLine(50) == "共 50 首")
    }

    @Test func originBadgeFollowsLibraryMembershipThenCatalogSource() {
        #expect(P.Origin(item: Self.item(0, inLibrary: true, source: .library(reasonMessage: "你常听"))) == .library)
        #expect(P.Origin(item: Self.item(1, inLibrary: false, source: .chart)) == .appleMusic)
        #expect(P.Origin(item: Self.item(2, inLibrary: false, source: .similarArtist(artistName: "A", seedArtistName: "B"))) == .appleMusic)
        // 曲库来源、但歌已在资料库里：按资料库标。
        #expect(P.Origin(item: Self.item(3, inLibrary: true, source: .searchTerm(term: "爵士"))) == .library)
        #expect(P.Origin.library.label == "资料库")
        #expect(P.Origin.appleMusic.label == "Apple Music")
    }

    @Test func playButtonsAndRowsQueueOnlyResolvedEntries() throws {
        let entries = [
            Self.entry(0, resolved: true),
            Self.entry(1, resolved: false, inLibrary: false),
            Self.entry(2, resolved: true, inLibrary: false),
        ]
        let playable = P.playableTracks(entries)
        #expect(playable.map(\.id) == [entries[0].track.id, entries[2].track.id])

        let rows = P.rows(entries)
        try #require(rows.count == 3)
        #expect(rows.map(\.id) == entries.map(\.id))
        #expect(rows[0].queue.map(\.id) == playable.map(\.id))
        #expect(rows[0].queueIndex == 0)
        // 占位行：只含它自己，不把别的歌带进队列。
        #expect(rows[1].queue.map(\.id) == [entries[1].track.id])
        #expect(rows[1].queueIndex == 0)
        #expect(rows[2].queue.map(\.id) == playable.map(\.id))
        #expect(rows[2].queueIndex == 1)
        #expect(rows.map(\.origin) == [.library, .appleMusic, .appleMusic])
        #expect(P.playableTracks([Self.entry(3, resolved: false)]).isEmpty)
    }

    @Test func cardSubtitleShowsTodaysCountOnlyWhenCached() {
        #expect(P.cardSubtitle(todayCount: nil) == "每天更新 30 首")
        #expect(P.cardSubtitle(todayCount: 0) == "每天更新 30 首")
        #expect(P.cardSubtitle(todayCount: 42) == "今天 42 首 · 每天更新")

        let items = [Self.entry(0, resolved: true).item, Self.entry(1, resolved: true).item]
        let today = DailyMix(day: "2026-11-15", generatedAt: .now, items: items)
        let offline = DailyMix(day: "2026-11-15", generatedAt: .now, items: items, note: .libraryOnlyOffline)
        #expect(P.todayCount(in: DailyRecommendationsCache(current: today), day: "2026-11-15") == 2)
        // 离线兜底的当天页面也照样显示，算“已有今天的结果”。
        #expect(P.todayCount(in: DailyRecommendationsCache(current: offline), day: "2026-11-15") == 2)
        #expect(P.todayCount(in: DailyRecommendationsCache(current: today), day: "2026-11-16") == nil)
        #expect(P.todayCount(in: DailyRecommendationsCache(previous: today), day: "2026-11-15") == nil)
        #expect(P.todayCount(in: DailyRecommendationsCache(current: DailyMix(day: "2026-11-15", generatedAt: .now, items: [])), day: "2026-11-15") == nil)
        #expect(P.todayCount(in: nil, day: "2026-11-15") == nil)
    }

    @Test func toolbarProgressOnlyBesideShownContent() {
        let loaded = DailyRecommendationsPhase.loaded(entries: [Self.entry(0, resolved: true)], day: "2026-11-15", note: nil)
        #expect(P.showsToolbarProgress(phase: loaded, isWorking: true))
        #expect(!P.showsToolbarProgress(phase: loaded, isWorking: false))
        #expect(P.showsToolbarProgress(phase: .failed("x"), isWorking: true))
        #expect(!P.showsToolbarProgress(phase: .loading, isWorking: true))
        #expect(!P.showsToolbarProgress(phase: .idle, isWorking: true))
    }

    #if DEBUG_PANEL
    @Test func debugRegenerationNoticeDescribesTheOutcome() {
        let loaded = DailyRecommendationsPhase.loaded(
            entries: [Self.entry(0, resolved: true), Self.entry(1, resolved: false)], day: "2026-11-15", note: nil
        )
        #expect(DebugPanelModel.dailyRegenerationNotice(for: loaded).message == "已重新生成今天的每日推荐（2 首）")
        #expect(DebugPanelModel.dailyRegenerationNotice(for: loaded).systemImage == "checkmark.circle")
        #expect(DebugPanelModel.dailyRegenerationNotice(for: .failed("读不到资料库")).message == "重新生成每日推荐失败：读不到资料库")
        #expect(DebugPanelModel.dailyRegenerationNotice(for: .unavailable("没有歌")).message == "没有生成出每日推荐：没有歌")
    }
    #endif
}
