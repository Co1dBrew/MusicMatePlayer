#if DEBUG_PANEL
import Foundation
import MusicMateCore
import Testing
@testable import MusicMate

/// 一直等到被取消的生成器（测“取消”）。
@MainActor
private final class SuspendingSelectionGenerator: SelectionDraftGenerating {
    var availability: NaturalSelectionAvailability = .available

    func generate(from text: String, genreHints: [String], weatherContext: String?) async throws -> SelectionDraft {
        try await Task.sleep(for: .seconds(60))
        return SelectionDraft(summary: "晚到的结果", conditions: [], searchTerms: ["late"], targetCount: nil)
    }
}

/// 记录预热次数的生成器。
@MainActor
private final class PrewarmCountingGenerator: SelectionDraftGenerating {
    var availability: NaturalSelectionAvailability = .available
    private(set) var prewarmCount = 0

    func generate(from text: String, genreHints: [String], weatherContext: String?) async throws -> SelectionDraft {
        SelectionDraft()
    }

    func prewarm() {
        prewarmCount += 1
    }
}

/// 自然语言选曲界面（N3b，PRD FR-REC-04）：状态流转、操作可用性、待搜索词交接、Pro 边界、资料库挑选、入口与钩子。
@MainActor
struct NaturalSelectionModelTests {
    static let now = Date(timeIntervalSince1970: 1_800_000_000)
    static let day: TimeInterval = 86_400
    static let focusDraft = SelectionDraft(
        summary: "深夜专注",
        conditions: [ConditionDraft(.notPlayedWithinDays, numberValue: 90)],
        searchTerms: ["lofi", "chillhop"],
        targetCount: nil
    )

    let generator = StubSelectionGenerator()

    func makeService(_ generator: any SelectionDraftGenerating) -> NaturalSelectionService {
        NaturalSelectionService(generator: generator, log: AppLog())
    }

    static func track(_ index: Int, playCount: Int?, lastPlayed: Date? = nil) -> TrackItem {
        TrackItem(
            id: "song-\(index)",
            ref: TrackRef(libraryId: "i.\(index)")!,
            title: "歌曲 \(index)",
            artistName: "艺人",
            genreNames: ["电子"],
            playCount: playCount,
            lastPlayedDate: lastPlayed,
            source: .library
        )
    }

    // MARK: 状态流转

    @Test func generateEntersReviewAndReviseKeepsText() async throws {
        generator.result = .success(Self.focusDraft)
        let model = NaturalSelectionModel(text: "  适合深夜写代码的歌 ")
        #expect(model.phase == .editing)
        #expect(model.canGenerate)

        model.generate(with: makeService(generator))
        #expect(model.phase == .generating)
        #expect(!model.canGenerate)
        await model.waitUntilIdle()

        let review = try #require(model.review)
        #expect(review.selection == SelectionDraftValidator.validate(Self.focusDraft))
        #expect(model.submittedText == "适合深夜写代码的歌")
        #expect(generator.calls.map(\.text) == ["适合深夜写代码的歌"])

        model.revise()
        #expect(model.phase == .editing)
        #expect(model.text == "  适合深夜写代码的歌 ")
        #expect(model.review == nil)
    }

    @Test func failureShowsMessageAndRetrySucceeds() async {
        let error = NaturalSelectionError.busy(code: "rateLimited")
        generator.result = .failure(error)
        let service = makeService(generator)
        let model = NaturalSelectionModel(text: "很久没听的老歌")

        model.generate(with: service)
        await model.waitUntilIdle()
        #expect(model.phase == .failed(error))
        #expect(model.failure?.message == error.message)
        #expect(model.canGenerate)

        generator.result = .success(Self.focusDraft)
        model.generate(with: service)
        await model.waitUntilIdle()
        #expect(model.review != nil)
        #expect(model.failure == nil)
    }

    @Test func cancelReturnsToEditingWithoutError() async {
        let model = NaturalSelectionModel(text: "适合深夜写代码的歌")
        model.generate(with: makeService(SuspendingSelectionGenerator()))
        #expect(model.phase == .generating)
        model.cancel()
        #expect(model.phase == .editing)
        await model.waitUntilIdle()
        #expect(model.phase == .editing)
        #expect(model.failure == nil)
        #expect(model.text == "适合深夜写代码的歌")

        // 不是用户点的取消（服务抛 .cancelled）也不提示错误。
        generator.result = .failure(CancellationError())
        model.generate(with: makeService(generator))
        await model.waitUntilIdle()
        #expect(model.phase == .editing)
    }

    @Test func inputLimitAndExamples() {
        let model = NaturalSelectionModel()
        #expect(!model.canGenerate)
        model.text = " \n "
        #expect(!model.canGenerate)
        model.applyExample(NaturalSelectionModel.examples[1])
        #expect(model.text == "很久没听的老歌")
        #expect(model.canGenerate)

        model.text = String(repeating: "歌", count: NaturalSelectionService.maxInputLength)
        #expect(model.canGenerate)
        #expect(!model.isOverLimit)
        model.text += "歌"
        #expect(model.isOverLimit)
        #expect(!model.canGenerate)
        #expect(NaturalSelectionText.characterCount(12) == "12/200")
    }

    // MARK: 操作可用性与 Pro 边界

    @Test func actionsFollowTheContent() {
        let both = NaturalSelectionReview(selection: ValidatedSelection(
            summary: "深夜专注", predicates: [.genre(.contains, "电子")], searchTerms: ["lofi", "chillhop"], targetCount: 20
        ))
        #expect(both.canPickFromLibrary && both.canSearch && both.canSaveAsRule)
        #expect(!both.isEmpty && !both.isSearchOnly)
        #expect(both.primarySearchTerm == "lofi")

        let termsOnly = NaturalSelectionReview(selection: ValidatedSelection(summary: "按描述搜索", searchTerms: ["city pop"]))
        #expect(termsOnly.isSearchOnly && termsOnly.canSearch)
        #expect(!termsOnly.canPickFromLibrary && !termsOnly.canSaveAsRule)
        #expect(termsOnly.ruleTemplate.warnings.contains(.noPredicates))

        let conditionsOnly = NaturalSelectionReview(selection: ValidatedSelection(predicates: [.notPlayedWithinLastDays(90)]))
        #expect(conditionsOnly.canPickFromLibrary && conditionsOnly.canSaveAsRule)
        #expect(!conditionsOnly.canSearch && conditionsOnly.primarySearchTerm == nil)

        let empty = NaturalSelectionReview(selection: ValidatedSelection(notes: ["没有得到条件"]))
        #expect(empty.isEmpty && !empty.isSearchOnly)
        #expect(!empty.canPickFromLibrary && !empty.canSearch && !empty.canSaveAsRule)
    }

    @Test func savingAsRuleRequiresPro() {
        let review = NaturalSelectionReview(selection: ValidatedSelection(
            summary: "深夜专注", predicates: [.genre(.contains, "电子")], searchTerms: ["lofi"]
        ))
        #expect(review.saveRoute(isUnlocked: false) == .paywall)
        guard case let .editor(template)? = review.saveRoute(isUnlocked: true) else {
            Issue.record("已解锁时应打开编辑器")
            return
        }
        #expect(template.title == "深夜专注")
        #expect(template.predicates == [.genre(.contains, "电子")])
        let hasBlockingWarning = template.warnings.contains(where: \.isBlocking)
        #expect(!hasBlockingWarning)

        let termsOnly = NaturalSelectionReview(selection: ValidatedSelection(summary: "搜索", searchTerms: ["lofi"]))
        #expect(termsOnly.saveRoute(isUnlocked: true) == nil)
        #expect(termsOnly.saveRoute(isUnlocked: false) == nil)

        let long = NaturalSelectionReview(selection: ValidatedSelection(
            summary: String(repeating: "长", count: 60), predicates: [.notPlayedWithinLastDays(30)]
        ))
        #expect(long.ruleTemplate.title.count <= NaturalSelectionText.ruleTitleLimit)
        let untitled = NaturalSelectionReview(selection: ValidatedSelection(predicates: [.notPlayedWithinLastDays(30)]))
        #expect(untitled.ruleTemplate.title == ValidatedSelection.defaultRuleTitle)
    }

    @Test func conditionTextReusesRuleWordingAndMarksExclusions() {
        #expect(NaturalSelectionText.condition(.artist(.notEquals, "周杰伦")) == "不含艺人“周杰伦”")
        #expect(NaturalSelectionText.condition(.genre(.notEquals, "摇滚")) == "不含流派“摇滚”")
        #expect(NaturalSelectionText.condition(.genre(.contains, "电子")) == SmartRuleText.describe(.genre(.contains, "电子")))
        #expect(NaturalSelectionText.condition(.notPlayedWithinLastDays(90)) == "最近 90 天未播放")
    }

    // MARK: 待搜索词交接

    @Test func pendingSearchIsConsumedOnceAndSearchesImmediately() async {
        let store = JSONFileStore(directory: URL.temporaryDirectory.appending(
            path: "NaturalSelectionModelTests/\(UUID().uuidString)", directoryHint: .isDirectory
        ))
        let router = AppRouter(store: store, log: AppLog())
        router.requestSearch("   ")
        #expect(router.pendingSearchQuery == nil)
        #expect(router.selectedTab == .home)

        router.requestSearch("  lofi ")
        #expect(router.pendingSearchQuery == "lofi")
        #expect(router.selectedTab == .search)

        // 防抖设得很长：交接后的搜索必须立即发出，不等防抖。
        let search = SearchModel(repository: MockMusicRepository(latency: .zero), debounce: .seconds(30))
        search.scope = .library
        let clock = ContinuousClock()
        let start = clock.now
        #expect(search.consumePendingSearch(from: router))
        #expect(router.pendingSearchQuery == nil)
        #expect(search.query == "lofi")
        #expect(search.scope == .catalog)
        #expect(search.activeTerm == "lofi")
        await search.waitUntilIdle()
        #expect(start.duration(to: clock.now) < .seconds(10))
        #expect(search.phase != .idle && search.phase != .loading)
        #expect(!search.consumePendingSearch(from: router))

        // 已在曲库范围：先设搜索词（进入防抖）再 submit() 立即搜索。
        router.requestSearch("city pop")
        let second = clock.now
        #expect(search.consumePendingSearch(from: router))
        #expect(search.activeTerm == "city pop")
        await search.waitUntilIdle()
        #expect(second.duration(to: clock.now) < .seconds(10))
        #expect(router.pendingSearchQuery == nil)
    }

    // MARK: 资料库挑选

    @Test func libraryPickCountsUnknownAndHonorsTargetCount() async {
        // 7 首：播放次数 > 5 的 4 首命中，2 首次数未知，1 首不匹配。
        let counts: [Int?] = [10, 8, nil, 2, 7, nil, 9]
        let library = LibrarySnapshot(
            items: counts.enumerated().map { Self.track($0.offset, playCount: $0.element) },
            loadedAt: Self.now,
            isTruncated: false
        )
        let predicates: [RulePredicate] = [.playCount(.greaterThan, 5)]

        let limited = await NaturalSelectionPick.make(
            selection: ValidatedSelection(predicates: predicates, targetCount: 3), library: library, now: Self.now
        )
        #expect(limited.matchedCount == 4)
        #expect(limited.tracks.map(\.id) == ["song-0", "song-1", "song-4"])
        #expect(limited.isLimitedByTarget)
        #expect(limited.unknownCount == 2)
        #expect(NaturalSelectionText.pickSummary(limited) == "命中 4 首，按你说的数量取前 3 首")
        #expect(NaturalSelectionText.unknownNote(limited) == "另有 2 首缺少条件需要的数据（播放次数未知），无法判定，没有列入。")

        let all = await NaturalSelectionPick.make(selection: ValidatedSelection(predicates: predicates), library: library, now: Self.now)
        #expect(all.tracks.map(\.id) == ["song-0", "song-1", "song-4", "song-6"])
        #expect(!all.isLimitedByTarget)
        #expect(NaturalSelectionText.pickSummary(all) == "命中 4 首")
    }

    @Test func pickFromLibraryOnlyOnRequestAndRetriesMissingSnapshot() async throws {
        generator.result = .success(SelectionDraft(
            summary: "久未听", conditions: [ConditionDraft(.notPlayedWithinDays, numberValue: 90)], searchTerms: [], targetCount: nil
        ))
        let model = NaturalSelectionModel(text: "很久没听的老歌", now: { Self.now })
        model.generate(with: makeService(generator))
        await model.waitUntilIdle()
        let review = try #require(model.review)
        guard case .idle = model.pick else {
            Issue.record("审核页不应自动挑选")
            return
        }

        await model.pickFromLibrary { nil }
        guard case .libraryUnavailable = model.pick else {
            Issue.record("读不到快照时应停在可重试的状态")
            return
        }

        let items = [
            Self.track(0, playCount: 3, lastPlayed: Self.now - 200 * Self.day),
            Self.track(1, playCount: 3, lastPlayed: Self.now - 10 * Self.day),
            Self.track(2, playCount: 3, lastPlayed: nil),
        ]
        let snapshot = LibrarySnapshot(items: items, loadedAt: Self.now, isTruncated: false)
        await model.pickFromLibrary { snapshot }
        guard case let .ready(pick) = model.pick else {
            Issue.record("应得到挑选结果")
            return
        }
        #expect(pick.predicates == review.selection.predicates)
        #expect(pick.tracks.map(\.id) == ["song-0"])
        #expect(pick.unknownCount == 1)
        #expect(pick.evaluation.notMatchedCount == 1)

        model.revise()
        guard case .idle = model.pick else {
            Issue.record("重新描述应丢弃挑选结果")
            return
        }
    }

    // MARK: 入口、预热、钩子

    @Test func entryOnlyWhenModelAvailableAndSearchIsEmpty() {
        #expect(NaturalSelectionEntry.isVisible(availability: .available, searchPhase: .idle))
        for availability in NaturalSelectionAvailability.allCases where availability != .available {
            #expect(!NaturalSelectionEntry.isVisible(availability: availability, searchPhase: .idle))
        }
        #expect(!NaturalSelectionEntry.isVisible(availability: .available, searchPhase: .loading))
        #expect(!NaturalSelectionEntry.isVisible(availability: .available, searchPhase: .results))

        // 入口读服务的 availability（每次读取重新判断）。
        let service = makeService(generator)
        generator.availability = .appleIntelligenceNotEnabled
        #expect(!NaturalSelectionEntry.isVisible(availability: service.availability, searchPhase: .idle))
        generator.availability = .available
        #expect(NaturalSelectionEntry.isVisible(availability: service.availability, searchPhase: .idle))
    }

    @Test func prewarmOnlyWhenAvailable() {
        let counting = PrewarmCountingGenerator()
        let service = makeService(counting)
        service.prewarm()
        #expect(counting.prewarmCount == 1)
        counting.availability = .modelNotReady
        service.prewarm()
        #expect(counting.prewarmCount == 1)
    }

    @Test func demoScreenParsing() {
        #expect(AppDemoScreen.parse("naturalSelection") == .naturalSelection(review: false))
        #expect(AppDemoScreen.parse("naturalSelection:review") == .naturalSelection(review: true))
        #expect(AppDemoScreen.parse("naturalSelection:other") == nil)
        #expect(AppDemoScreen.naturalSelectionText(review: false) == "适合深夜写代码的歌")
        #expect(AppDemoScreen.naturalSelectionText(review: true) == "很久没听、以前常听的歌")
        #expect(AppDemoScreen.fromLaunchArguments(["MusicMate", "-MMDemoScreen", "naturalSelection:review"]) == .naturalSelection(review: true))
    }
}
#endif
