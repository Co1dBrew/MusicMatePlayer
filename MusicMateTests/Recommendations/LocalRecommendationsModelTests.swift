#if DEBUG_PANEL
import Foundation
import MusicMateCore
import Testing
@testable import MusicMate

// MARK: - 测试辅助

/// 临时目录里的偏好存储 + 真实 `ListeningLogStore`（`available: false` 时为 nil）+ Mock 资料库 + 新的快照提供者。
@MainActor
private struct LocalHarness {
    /// 假数据参考时间之后 12 天上午 9 点（UTC），与 `ListeningLogSampleGeneratorTests` 一致。
    let now = MockMusicData.referenceDate.addingTimeInterval(12 * 86_400 + 9 * 3_600)
    let store: JSONFileStore
    let recorder: ListeningRecorder
    let logStore: ListeningLogStore?
    let repository = MockMusicRepository(latency: .zero)
    let provider = LibrarySnapshotProvider()
    let model: LocalRecommendationsModel

    init(available: Bool = true, enabled: Bool = false, invitePending: Bool = true) {
        let root = URL.temporaryDirectory
            .appending(path: "LocalRecommendationsModelTests/\(UUID().uuidString)", directoryHint: .isDirectory)
        let store = JSONFileStore(directory: root.appending(path: "Store", directoryHint: .isDirectory))
        if !invitePending {
            var preferences = AppPreferences.default
            preferences.showsListeningLogInvite = false
            try? store.save(preferences, forKey: .preferences)
        }
        let logStore = available
            ? ListeningLogStore(directory: root.appending(path: "ListeningLog", directoryHint: .isDirectory))
            : nil
        let recorder = ListeningRecorder(logStore: logStore, store: store, log: AppLog())
        if enabled { recorder.setEnabled(true) }
        self.store = store
        self.recorder = recorder
        self.logStore = logStore
        let now = now
        model = LocalRecommendationsModel(
            provider: provider,
            recorder: recorder,
            invite: ListeningLogInvite(recorder: recorder, store: store, log: AppLog()),
            now: { now }
        )
    }

    /// 与调试面板一致：Mock 资料库按标题排序的前 100 首生成的示例记录（默认 40 条），可只取前 `count` 条。
    /// `bypassingRecorder`：直接写日志、不经记录器（`changeToken` 不变，模拟页面没收到变化）。
    @discardableResult
    func writeSampleEvents(count: Int? = nil, bypassingRecorder: Bool = false) async throws -> [ListeningEvent] {
        let library = try await repository.librarySongs(LibraryQuery(limit: ListeningLogSampleGenerator.librarySampleSize)).items
        var events = ListeningLogSampleGenerator.events(library: library, now: now, seed: ListeningLogSampleGenerator.defaultSeed)
        if let count { events = Array(events.prefix(count)) }
        if bypassingRecorder, let logStore {
            for event in events { try await logStore.append(event) }
        } else {
            try await recorder.appendSampleEvents(events)
        }
        return events
    }
}

private extension LocalRecommendationsModel.Status {
    var cards: [LocalRecommendationDisplayCard]? {
        if case let .cards(cards) = self { cards } else { nil }
    }
}

@MainActor
struct LocalRecommendationsModelTests {
    // MARK: 日志未开启 / 不可用

    @Test func disabledLogShowsInviteThenNoteAndNeverComputes() async {
        let harness = LocalHarness()
        #expect(harness.model.status == .invite)

        await harness.model.loadIfNeeded(from: harness.repository)
        #expect(harness.model.status == .invite)
        #expect(harness.model.outcome == nil)
        #expect(harness.provider.snapshot == nil)

        harness.model.declineInvite()
        #expect(harness.model.status == .logDisabled)
        #expect(!harness.recorder.isEnabled)
        #expect(harness.store.load(AppPreferences.self, forKey: .preferences)?.showsListeningLogInvite == false)
    }

    @Test func unavailableLogShowsNoteWithoutReadingLibrary() async {
        let harness = LocalHarness(available: false, enabled: true)
        #expect(harness.model.status == .logUnavailable)
        await harness.model.loadIfNeeded(from: harness.repository)
        #expect(harness.model.status == .logUnavailable)
        #expect(harness.provider.snapshot == nil)
    }

    @Test func acceptingInviteStartsRecordingAndExplainsAccumulation() async {
        let harness = LocalHarness()
        await harness.model.acceptInvite(from: harness.repository)

        #expect(harness.recorder.isEnabled)
        #expect(!harness.model.invite.isVisible)
        let reason = LocalRecommendationUnavailableReason.insufficientEvents(count: 0, required: 20)
        #expect(harness.model.status == .unavailable(reason))
        // 记录不足时不拉全量资料库快照。
        #expect(harness.provider.snapshot == nil)
        #expect(LocalRecommendationsText.title(for: reason) == "正在积累收听记录")
        #expect(LocalRecommendationsText.message(for: reason).contains("在此之前只显示 Apple Music 推荐"))
    }

    // MARK: 数据不足

    @Test func insufficientEventsMatchCoreReasonAndMessage() async throws {
        let harness = LocalHarness(enabled: true)
        let events = try await harness.writeSampleEvents(count: 5)
        await harness.model.loadIfNeeded(from: harness.repository)

        let library = harness.repository.data.librarySongs.map(LibrarySnapshot.ruleTrack(from:))
        let core = try #require(LocalRecommender.recommend(events: events, library: library, now: harness.now).unavailableReason)
        #expect(core == .insufficientEvents(count: 5, required: 20))
        #expect(harness.model.status == .unavailable(core))
        #expect(harness.provider.snapshot == nil)

        let message = LocalRecommendationsText.message(for: core)
        #expect(message.hasPrefix(core.message))
        #expect(message.contains("还差 15 条"))
        #expect(LocalRecommendationsText.title(for: core) == "收听记录还不够")
    }

    @Test func otherReasonsUseCoreMessageVerbatim() {
        for reason in [LocalRecommendationUnavailableReason.emptyLibrary, .noQualifiedCard, .listeningLogDisabled] {
            #expect(LocalRecommendationsText.message(for: reason) == reason.message)
        }
    }

    // MARK: 有卡片

    @Test func cardsResolveTracksThroughSnapshot() async throws {
        let harness = LocalHarness(enabled: true)
        try await harness.writeSampleEvents()
        await harness.model.loadIfNeeded(from: harness.repository)

        let cards = try #require(harness.model.status.cards)
        #expect(Set(cards.map(\.id)).isSuperset(of: [.recentArtist, .highCompletionGenres, .exploration]))
        let snapshot = try #require(harness.provider.snapshot)
        for card in cards {
            #expect(card.card.source == .localRules)
            #expect(!card.items.isEmpty)
            #expect(card.items == card.card.tracks.compactMap { snapshot.item(for: $0) })
            #expect(card.droppedCount == 0)
            #expect(card.previewItems == Array(card.items.prefix(LocalRecommendationDisplayCard.previewLimit)))
            #expect(!LocalRecommendationsText.statsLine(card.stats).isEmpty)
        }
    }

    @Test func unresolvableTracksAreDroppedAndEmptyCardsHidden() throws {
        let known = TrackItem(
            id: "i.known", ref: try #require(TrackRef(libraryId: "i.known")), title: "已知", artistName: "甲",
            duration: 200, genreNames: ["流行"], source: .library
        )
        let missing = try #require(TrackRef(libraryId: "i.missing"))
        let artist = LocalRecommendationCard(
            title: "最近常听的艺人：甲", reason: "近 30 天播放 6 次", tracks: [missing, known.ref],
            stats: .recentArtist(.init(artistName: "甲", windowDays: 30, playCount: 6, distinctTrackCount: 2, libraryTrackCount: 2))
        )
        let explore = LocalRecommendationCard(
            title: "探索", reason: "很少听", tracks: [missing],
            stats: .exploration(.init(maximumEvents: 2, artistCount: 1, candidateTrackCount: 1, artists: []))
        )
        let summary = LocalRecommendationSummary(eventCount: 30, matchedEventCount: 30, libraryTrackCount: 1)
        let resolve: (TrackRef) -> TrackItem? = { $0 == known.ref ? known : nil }

        let outcome = LocalRecommendationsOutcome(
            result: LocalRecommendationResult(cards: [artist, explore], unavailableReason: nil, skipped: [], summary: summary),
            resolve: resolve
        )
        guard case let .cards(cards) = outcome else {
            Issue.record("应有卡片：\(outcome)")
            return
        }
        #expect(cards.map(\.id) == [.recentArtist])
        #expect(cards[0].items == [known])
        #expect(cards[0].droppedCount == 1)

        // 全部解析不到：不显示卡片，也不编造，按“没有合格卡片”说明。
        let allDropped = LocalRecommendationsOutcome(
            result: LocalRecommendationResult(cards: [explore], unavailableReason: nil, skipped: [], summary: summary),
            resolve: resolve
        )
        #expect(allDropped == .unavailable(.noQualifiedCard))
        // Core 不生成时沿用它的原因。
        let empty = LocalRecommendationsOutcome(
            result: LocalRecommendationResult(cards: [], unavailableReason: .emptyLibrary, skipped: [], summary: summary),
            resolve: resolve
        )
        #expect(empty == .unavailable(.emptyLibrary))
    }

    @Test func refreshRecomputesWithNewEvents() async throws {
        let harness = LocalHarness(enabled: true)
        try await harness.writeSampleEvents(count: 5)
        await harness.model.loadIfNeeded(from: harness.repository)
        let insufficient = LocalRecommendationsModel.Status.unavailable(.insufficientEvents(count: 5, required: 20))
        #expect(harness.model.status == insufficient)

        try await harness.writeSampleEvents(bypassingRecorder: true)
        await harness.model.loadIfNeeded(from: harness.repository)
        #expect(harness.model.status == insufficient)  // 已有结果、记录器没报告变化：再次出现不重算

        await harness.model.refresh(from: harness.repository)
        #expect(harness.model.status.cards?.isEmpty == false)
    }

    @Test func logChangesRecomputeOnNextCheck() async throws {
        let harness = LocalHarness(enabled: true)
        try await harness.writeSampleEvents(count: 5)
        await harness.model.loadIfNeeded(from: harness.repository)
        #expect(harness.model.status == .unavailable(.insufficientEvents(count: 5, required: 20)))

        // 写入示例记录后 changeToken 变了：页面再次检查时重读日志重算（不用下拉刷新）。
        var token = harness.recorder.changeToken
        try await harness.writeSampleEvents()
        #expect(harness.recorder.changeToken != token)
        await harness.model.loadIfNeeded(from: harness.repository)
        #expect(harness.model.status.cards?.isEmpty == false)

        // 清空收听记录：旧卡片作废，按空日志重算。
        token = harness.recorder.changeToken
        try await harness.recorder.clearAll()
        #expect(harness.recorder.changeToken != token)
        await harness.model.loadIfNeeded(from: harness.repository)
        #expect(harness.model.status == .unavailable(.insufficientEvents(count: 0, required: 20)))
    }

    @Test func turningLogOffHidesCardsAndDropsResult() async throws {
        let harness = LocalHarness(enabled: true, invitePending: false)
        try await harness.writeSampleEvents()
        await harness.model.loadIfNeeded(from: harness.repository)
        #expect(harness.model.status.cards != nil)

        harness.recorder.setEnabled(false)
        #expect(harness.model.status == .logDisabled)
        await harness.model.loadIfNeeded(from: harness.repository)
        #expect(harness.model.outcome == nil)
    }

    // MARK: 失败与独立性

    @Test func libraryFailureIsRetryable() async throws {
        let harness = LocalHarness(enabled: true)
        try await harness.writeSampleEvents()
        harness.repository.failNextRequest(with: .network)
        await harness.model.loadIfNeeded(from: harness.repository)
        #expect(harness.model.status == .failed(.network))

        await harness.model.retry(from: harness.repository)
        #expect(harness.model.status.cards?.isEmpty == false)
    }

    @Test func localFailureDoesNotAffectAppleRecommendations() async throws {
        let harness = LocalHarness(enabled: true)
        try await harness.writeSampleEvents()
        let apple = RecommendationsModel()
        apple.setRepository(harness.repository)
        await apple.loadAppleIfNeeded()
        let shelves = apple.applePhase
        guard case .loaded = shelves else {
            Issue.record("Apple Music 推荐应已加载：\(shelves)")
            return
        }
        #expect(LocalRecommendationsModel.isReady(after: shelves))

        harness.repository.failNextRequest(with: .network)
        await harness.model.loadIfNeeded(from: harness.repository)
        #expect(harness.model.status == .failed(.network))
        #expect(apple.applePhase == shelves)
    }

    @Test func localPartWaitsUntilAppleSettles() {
        #expect(!LocalRecommendationsModel.isReady(after: .idle))
        #expect(!LocalRecommendationsModel.isReady(after: .loading))
        #expect(LocalRecommendationsModel.isReady(after: .empty))
        #expect(LocalRecommendationsModel.isReady(after: .failed("网络不可用")))
        #expect(LocalRecommendationsModel.isReady(after: .loaded([])))
        #expect(LocalHarness(enabled: true).model.status == .waiting)
    }

    // MARK: 文案

    @Test func statsLinePicksKeyNumbers() {
        #expect(
            LocalRecommendationsText.statsLine(.recentArtist(.init(
                artistName: "甲", windowDays: 30, playCount: 12, distinctTrackCount: 5, libraryTrackCount: 18
            ))) == "近 30 天播放 12 次 · 资料库里共 18 首"
        )
        let dormant = LocalRecommendationStats.DormantFavorites(
            days: 90, minimumPlayCount: 5, matchedCount: 23, unknownCount: 0, missingLastPlayedCount: 0, missingPlayCountCount: 0
        )
        #expect(LocalRecommendationsText.statsLine(.dormantFavorites(dormant)) == "23 首超过 90 天没播放")
        var withUnknown = dormant
        withUnknown.unknownCount = 4
        #expect(LocalRecommendationsText.statsLine(.dormantFavorites(withUnknown)) == "23 首超过 90 天没播放 · 另有 4 首缺少播放数据，未纳入")
        #expect(
            LocalRecommendationsText.statsLine(.highCompletionGenres(.init(windowDays: 90, minimumSessions: 5, genres: [
                .init(name: "摇滚", sessionCount: 10, completedCount: 8),
                .init(name: "爵士", sessionCount: 7, completedCount: 5),
                .init(name: "古典", sessionCount: 6, completedCount: 4),
            ]))) == "近 90 天播完率：摇滚 80%、爵士 71%"
        )
        #expect(
            LocalRecommendationsText.statsLine(.exploration(.init(maximumEvents: 2, artistCount: 6, candidateTrackCount: 40, artists: [])))
                == "6 位很少听的艺人 · 共 40 首"
        )
    }

    // MARK: 首页入口与截图钩子

    @Test func homeEntryOnlyWhenLogIsOn() {
        #expect(HomeLocalRecommendationsEntry.isVisible(isListeningLogEnabled: true, isListeningLogAvailable: true))
        #expect(!HomeLocalRecommendationsEntry.isVisible(isListeningLogEnabled: false, isListeningLogAvailable: true))
        #expect(!HomeLocalRecommendationsEntry.isVisible(isListeningLogEnabled: true, isListeningLogAvailable: false))
        #expect(!HomeLocalRecommendationsEntry.isVisible(isListeningLogEnabled: false, isListeningLogAvailable: false))
    }

    @Test func demoScreenParsesLocalMode() {
        #expect(AppDemoScreen.parse("recommendations:local") == .recommendations(.local))
        #expect(RecommendationsDemoMode.local.mockMode == .empty)
        #expect(RecommendationsDemoMode.local.writesSampleListeningLog)
        for mode in [RecommendationsDemoMode.normal, .empty, .failed] {
            #expect(!mode.writesSampleListeningLog)
        }
    }
}
#endif
