import Foundation
import MusicMateCore
import Testing
@testable import MusicMate

// MARK: - 测试辅助

private enum F {
    static let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

    static func ref(_ n: Int) -> TrackRef { TrackRef(libraryId: "i.\(n)", catalogId: String(format: "c%03d", n))! }

    static func item(_ n: Int, artist: String, genre: String = "Rock") -> TrackItem {
        TrackItem(
            id: "i.\(n)", ref: ref(n), title: "Song \(n)", artistName: artist, albumTitle: "\(artist) Album",
            genreNames: [genre], source: .library
        )
    }

    static func favorite(_ n: Int, artist: String) -> SavedTrackSignal {
        SavedTrackSignal(track: ref(n), title: "Song \(n)", artistName: artist, addedAt: now, isFavorite: true)
    }

    /// A 的两首（Rock）+ B 的一首（Jazz），收藏了 A 的第 1 首：A 的两首有“收藏”理由，B 没有任何信号、不推荐。
    static let library = [item(1, artist: "A"), item(2, artist: "A"), item(3, artist: "B", genre: "Jazz")]
    static let favoriteSignals = PreferenceSignals(library: library.map(\.ruleTrack), savedTracks: [favorite(1, artist: "A")])
    static let favoriteReason = "你收藏过 A 的歌（还没怎么听过）"

    static func entry(_ n: Int, reason: String = "理由") -> GuessYouLikeEntry {
        GuessYouLikeEntry(track: item(n, artist: "A"), reason: reason)
    }
}

/// 假的信号来源与资料库快照；`suspends` 时 `collect()` 停住，由测试按指定顺序放行（测 generation 防过期）。
@MainActor
private final class FakeSources {
    var signals = PreferenceSignals(library: [])
    var resolvable: [TrackRef: TrackItem] = Dictionary(uniqueKeysWithValues: F.library.map { ($0.ref, $0) })
    var libraryFailure: String?
    var listeningEnabled = true
    var signalsEnabled = true
    var changeToken = 0
    var suspends = false
    private(set) var collectCount = 0
    private var pending: [CheckedContinuation<PreferenceSignals, Never>] = []

    var pendingCount: Int { pending.count }

    func collect() async -> PreferenceSignals {
        collectCount += 1
        guard suspends else { return signals }
        return await withCheckedContinuation { pending.append($0) }
    }

    func waitForPending(_ count: Int) async {
        while pending.count < count { await Task.yield() }
    }

    func resume(_ index: Int, with signals: PreferenceSignals) {
        pending[index].resume(returning: signals)
    }

    func makeModel() -> GuessYouLikeModel {
        GuessYouLikeModel(
            sources: GuessYouLikeModel.Sources(
                collect: { await self.collect() },
                resolve: { self.resolvable[$0] },
                libraryFailure: { self.libraryFailure },
                isListeningLogEnabled: { self.listeningEnabled },
                areRecommendationSignalsEnabled: { self.signalsEnabled },
                changeToken: { self.changeToken }
            ),
            now: { F.now }
        )
    }
}

@MainActor
struct GuessYouLikeModelTests {
    // MARK: 结果

    @Test func loadsResolvedEntriesWithReasons() async throws {
        let fake = FakeSources()
        fake.signals = F.favoriteSignals
        let model = fake.makeModel()
        #expect(model.phase == .idle)

        await model.loadIfNeeded()

        let entries = model.entries
        #expect(entries.map(\.track.id).sorted() == ["i.1", "i.2"], "B 没有信号，不推荐")
        #expect(entries.allSatisfy { $0.reason == F.favoriteReason })
        #expect(entries.first?.track == F.library[0], "换回的是快照里的 TrackItem")
        #expect(model.isSettled)
        let summary = try #require(model.summary)
        #expect(summary.signalCounts[.favorite] == 1)
        #expect(summary.topArtists == ["A"])
        #expect(summary.topGenres == ["Rock"])
        #expect(summary.sourcesLine == "根据你的收藏 1 首")
        #expect(summary.tasteLine == "常听：A · 流派：Rock")
    }

    @Test func emptyLibraryAndTooFewSignalsAreUnavailable() async {
        let fake = FakeSources()
        let model = fake.makeModel()
        await model.loadIfNeeded()
        #expect(model.phase == .unavailable(GuessYouLikeUnavailableReason.emptyLibrary.message))
        #expect(model.entries.isEmpty)

        // 有歌、没有任何信号（也没有播放次数等资料库统计）。
        fake.signals = PreferenceSignals(library: F.library.map(\.ruleTrack))
        await model.refresh()
        #expect(model.phase == .unavailable(GuessYouLikeUnavailableReason.insufficientSignals.message))
        #expect(model.summary?.sourcesLine == nil)
        #expect(model.summary?.tasteLine == nil)
    }

    @Test func tracksMissingFromSnapshotAreDropped() async {
        let fake = FakeSources()
        fake.signals = F.favoriteSignals
        fake.resolvable = [F.ref(2): F.library[1]]
        let model = fake.makeModel()
        await model.loadIfNeeded()
        #expect(model.entries.map(\.track.id) == ["i.2"])

        // 一首也换不到：不显示空列表，给说明。
        fake.resolvable = [:]
        await model.refresh()
        #expect(model.phase == .unavailable(GuessYouLikeModel.unresolvedMessage))
    }

    @Test func libraryFailureShowsFailedButRefreshKeepsShownContent() async {
        let fake = FakeSources()
        fake.libraryFailure = "网络不可用"
        let model = fake.makeModel()
        await model.loadIfNeeded()
        #expect(model.phase == .failed("网络不可用"))
        #expect(model.isSettled)

        // 失败后再出现会重试。
        fake.libraryFailure = nil
        fake.signals = F.favoriteSignals
        await model.loadIfNeeded()
        #expect(model.entries.count == 2)

        // 已有内容时刷新失败：保留内容。
        fake.signals = PreferenceSignals(library: [])
        fake.libraryFailure = "网络不可用"
        await model.refresh()
        #expect(model.entries.count == 2)
    }

    // MARK: 何时重算

    @Test func loadIfNeededOnlyRecomputesWhenInputsChange() async {
        let fake = FakeSources()
        fake.signals = F.favoriteSignals
        let model = fake.makeModel()
        let repository = ObjectIdentifier(fake)

        await model.loadIfNeeded(repository: repository)
        await model.loadIfNeeded(repository: repository)
        #expect(fake.collectCount == 1, "输入没变，不重算")

        fake.changeToken += 1
        await model.loadIfNeeded(repository: repository)
        #expect(fake.collectCount == 2, "信号变了")

        await model.loadIfNeeded(repository: nil)
        #expect(fake.collectCount == 3, "换了数据仓库")

        await model.refresh(repository: nil)
        #expect(fake.collectCount == 4, "下拉刷新总是重算")
    }

    @Test func refreshKeepsShownContentUntilNewResult() async {
        let fake = FakeSources()
        fake.signals = F.favoriteSignals
        let model = fake.makeModel()
        await model.loadIfNeeded()

        fake.suspends = true
        let refresh = Task { await model.refresh() }
        await fake.waitForPending(1)
        #expect(model.entries.count == 2, "刷新期间不回到加载中")
        fake.resume(0, with: PreferenceSignals(library: []))
        await refresh.value
        #expect(model.phase == .unavailable(GuessYouLikeUnavailableReason.emptyLibrary.message))
    }

    @Test func staleResultIsDiscarded() async {
        let fake = FakeSources()
        fake.suspends = true
        let model = fake.makeModel()

        let older = Task { await model.refresh() }
        await fake.waitForPending(1)
        #expect(model.phase == .loading)
        let newer = Task { await model.refresh() }
        await fake.waitForPending(2)

        // 后发起的先完成；先发起的那次（空资料库）随后完成，不能覆盖。
        fake.resume(1, with: F.favoriteSignals)
        await newer.value
        #expect(model.entries.count == 2)
        fake.resume(0, with: PreferenceSignals(library: []))
        await older.value
        #expect(model.entries.count == 2)
        #expect(model.summary?.signalCounts[.favorite] == 1)
    }

    // MARK: 开关与摘要

    @Test func signalsFullyEnabledNeedsBothSwitches() {
        let fake = FakeSources()
        let model = fake.makeModel()
        #expect(model.areSignalsFullyEnabled)
        fake.listeningEnabled = false
        #expect(!model.areSignalsFullyEnabled)
        fake.listeningEnabled = true
        fake.signalsEnabled = false
        #expect(!model.areSignalsFullyEnabled)
    }

    @Test func summaryLinesListOnlyPresentSources() {
        let full = GuessYouLikeSummary(
            signalCounts: [.listening: 12, .favorite: 8, .search: 5, .recognition: 2, .libraryStats: 30],
            topArtists: ["X", "Y"],
            topGenres: ["G"]
        )
        #expect(full.sourcesLine == "根据你的收听 12 次、收藏 8 首、搜索 5 次、识曲 2 次")
        #expect(full.tasteLine == "常听：X、Y · 流派：G")

        let playlistOnly = GuessYouLikeSummary(signalCounts: [.playlist: 3, .listening: 0], topArtists: [], topGenres: ["G", "H"])
        #expect(playlistOnly.sourcesLine == "根据你的歌单 3 首")
        #expect(playlistOnly.tasteLine == "流派：G、H")

        let statsOnly = GuessYouLikeSummary(signalCounts: [.libraryStats: 4], topArtists: ["X"], topGenres: [])
        #expect(statsOnly.sourcesLine == "根据你资料库里的播放次数与最近加入的歌")
        #expect(statsOnly.tasteLine == "常听：X")

        let none = GuessYouLikeSummary(signalCounts: [:], topArtists: [], topGenres: [])
        #expect(none.sourcesLine == nil)
        #expect(none.tasteLine == nil)
    }

    // MARK: 首页区块

    @Test func homeContentShowsFirstEightOrOneLineMessage() {
        #expect(HomeGuessYouLikeContent(phase: .idle) == .loading)
        #expect(HomeGuessYouLikeContent(phase: .loading) == .loading)
        let entries = (1 ... 12).map { F.entry($0) }
        #expect(HomeGuessYouLikeContent(phase: .loaded(entries)) == .entries(Array(entries.prefix(8))))
        #expect(HomeGuessYouLikeContent(phase: .loaded(Array(entries.prefix(3)))) == .entries(Array(entries.prefix(3))))
        #expect(HomeGuessYouLikeContent(phase: .loaded([])) == .message(GuessYouLikeModel.unresolvedMessage))
        #expect(HomeGuessYouLikeContent(phase: .unavailable("说明")) == .message("说明"))
        #expect(HomeGuessYouLikeContent(phase: .failed("原因")) == .failed("原因"))
        #expect(HomeGuessYouLikeContent.detailLine(for: F.entry(1, reason: "你常听 A")) == "A · 你常听 A")
    }

    #if DEBUG_PANEL
    @Test func demoScreenParsesGuessYouLike() {
        #expect(AppDemoScreen.parse("guessYouLike") == .guessYouLike)
        #expect(AppDemoScreen.parse("guessYouLike:x") == nil)
    }
    #endif
}
