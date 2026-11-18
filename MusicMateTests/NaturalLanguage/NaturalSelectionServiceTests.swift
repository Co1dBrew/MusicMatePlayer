import Foundation
import FoundationModels
import MusicMateCore
import Testing
@testable import MusicMate

/// 可控的生成器：记录调用（含天气上下文与据此拼出的提示），返回预设结果。
@MainActor
final class StubSelectionGenerator: SelectionDraftGenerating {
    struct Call {
        var text: String
        var genreHints: [String]
        var weatherContext: String?
        /// 真实生成器会交给模型的那段提示（`NaturalSelectionPrompt.prompt`）。
        var prompt: String
    }

    var availability: NaturalSelectionAvailability = .available
    var result: Result<SelectionDraft, any Error> = .success(SelectionDraft())
    private(set) var calls: [Call] = []

    func generate(from text: String, genreHints: [String], weatherContext: String?) async throws -> SelectionDraft {
        calls.append(Call(
            text: text, genreHints: genreHints, weatherContext: weatherContext,
            prompt: NaturalSelectionPrompt.prompt(for: text, genreHints: genreHints, weatherContext: weatherContext)
        ))
        return try result.get()
    }
}

/// 服务管线：检查输入 → 可用性 → 流派候选 → 生成 → 校验。
@MainActor
struct NaturalSelectionServiceTests {
    let generator = StubSelectionGenerator()
    let log = AppLog()

    func makeService(genres: [String] = []) -> NaturalSelectionService {
        NaturalSelectionService(generator: generator, log: log) { genres }
    }

    // MARK: 流派候选按出现次数

    private static func genreTrack(_ index: Int, _ genres: [String]) -> TrackItem {
        TrackItem(
            id: "genre-song-\(index)",
            ref: TrackRef(libraryId: "i.genre.\(index)")!,
            title: "歌曲 \(index)",
            artistName: "艺人",
            genreNames: genres,
            source: .library
        )
    }

    @Test func snapshotGenresByCountPutMostFrequentFirstThenByName() {
        let snapshot = LibrarySnapshot(items: [
            Self.genreTrack(1, ["Pop", "Rock"]),
            Self.genreTrack(2, ["Rock"]),
            Self.genreTrack(3, ["Jazz", " Rock "]),
            Self.genreTrack(4, ["Ambient", "Jazz"]),
            Self.genreTrack(5, ["Blues", "Pop", "Pop"]),  // 同一首歌重复列出只算一次
        ], loadedAt: .now, isTruncated: false)
        #expect(snapshot.genresByCount == ["Rock", "Jazz", "Pop", "Ambient", "Blues"])
        #expect(snapshot.genres == ["Ambient", "Blues", "Jazz", "Pop", "Rock"])  // 编辑器仍按名称
    }

    @Test func genreHintsAreTheFortyMostFrequentGenres() async throws {
        // 第 i 个流派出现在 45 - i 首歌里，名称编号倒过来：按名称取前 40 个会拿到最少见的那些。
        let names = (0..<45).map { String(format: "Genre %02d", 44 - $0) }
        let items = (0..<45).map { Self.genreTrack($0, Array(names[...$0])) }
        let snapshot = LibrarySnapshot(items: items, loadedAt: .now, isTruncated: false)
        let expected = Array(names.prefix(NaturalSelectionService.maxGenreHints))
        #expect(NaturalSelectionService.genreHints(from: snapshot.genresByCount) == expected)

        _ = try await makeService(genres: snapshot.genresByCount).interpret("适合深夜写代码的歌")
        #expect(generator.calls.last?.genreHints == expected)
    }

    @Test func rejectsEmptyInputWithoutGenerating() async {
        let service = makeService()
        await #expect(throws: NaturalSelectionError.emptyInput) {
            try await service.interpret(" \n\t ")
        }
        #expect(generator.calls.isEmpty)
    }

    @Test func rejectsTooLongInputWithoutGenerating() async {
        let service = makeService()
        let text = String(repeating: "歌", count: NaturalSelectionService.maxInputLength + 1)
        await #expect(throws: NaturalSelectionError.inputTooLong(limit: NaturalSelectionService.maxInputLength)) {
            try await service.interpret(text)
        }
        #expect(generator.calls.isEmpty)
    }

    @Test func trimsInputAndAcceptsTheLimit() async throws {
        generator.result = .success(SelectionDraft(searchTerms: ["lofi"]))
        let text = String(repeating: "歌", count: NaturalSelectionService.maxInputLength)
        let result = try await makeService().interpret("  \(text)\n")
        #expect(generator.calls.map { $0.text } == [text])
        #expect(result.selection.searchTerms == ["lofi"])
    }

    @Test func unavailableModelThrowsWithoutGenerating() async {
        generator.availability = .appleIntelligenceNotEnabled
        let service = makeService()
        #expect(service.availability == .appleIntelligenceNotEnabled)
        await #expect(throws: NaturalSelectionError.unavailable(.appleIntelligenceNotEnabled)) {
            try await service.interpret("适合深夜写代码的歌")
        }
        #expect(generator.calls.isEmpty)
    }

    @Test func validatesTheGeneratedDraft() async throws {
        generator.result = .success(SelectionDraft(
            summary: "深夜写代码",
            conditions: [
                ConditionDraft(.genre, textValue: "Electronic"),
                ConditionDraft(.artist, textValue: "某艺人", isNegated: true),
                ConditionDraft(.notPlayedWithinDays, numberValue: 99_999),
                ConditionDraft(kind: "mood", textValue: "chill"),
            ],
            searchTerms: ["lofi", "https://example.com"],
            targetCount: 20
        ))
        let result = try await makeService().interpret("适合深夜写代码的歌")
        #expect(result.selection.summary == "深夜写代码")
        #expect(result.selection.predicates == [
            .genre(.contains, "Electronic"),
            .artist(.notEquals, "某艺人"),
            .notPlayedWithinLastDays(SelectionDraftValidator.dayRange.upperBound),
        ])
        #expect(result.selection.searchTerms == ["lofi"])
        #expect(result.selection.targetCount == 20)
        // 天数钳制、无法识别的类型、含网址的搜索词各一条说明。
        #expect(result.selection.notes.count == 3)
    }

    @Test func passesOnlySanitizedCachedGenres() async throws {
        let genres = ["Pop", " Rock ", "", "pop", String(repeating: "x", count: NaturalSelectionService.maxGenreHintLength + 1)]
            + (1...60).map { "G\($0)" }
        _ = try await makeService(genres: genres).interpret("随便来点")
        let hints = try #require(generator.calls.first?.genreHints)
        #expect(hints.count == NaturalSelectionService.maxGenreHints)
        #expect(Array(hints.prefix(3)) == ["Pop", "Rock", "G1"])
    }

    @Test func mapsGeneratorErrors() async {
        let service = makeService()
        generator.result = .failure(LanguageModelSession.GenerationError.guardrailViolation(.init(debugDescription: "test")))
        await #expect(throws: NaturalSelectionError.contentNotAllowed(code: "guardrailViolation")) {
            try await service.interpret("一段描述")
        }
        generator.result = .failure(CancellationError())
        await #expect(throws: NaturalSelectionError.cancelled) {
            try await service.interpret("一段描述")
        }
    }

    @Test func logsNeitherInputNorGeneratedContent() async throws {
        let secret = "晴天娃娃乐队"
        generator.result = .success(SelectionDraft(
            summary: secret,
            conditions: [ConditionDraft(.artist, textValue: secret)],
            searchTerms: [secret]
        ))
        let service = makeService(genres: [secret])
        _ = try await service.interpret("想听\(secret)")
        generator.result = .failure(URLError(.timedOut))
        _ = try? await service.interpret("想听\(secret)")

        // 带天气的路径（FR-WX-06）：日志只多记“是否带天气上下文”，“现在的天气”取不到天气时只记错误码；天气上下文也不记。
        let weather = StubWeatherSource(.available(try NaturalSelectionWeatherTests.lightRain()))
        let weatherService = NaturalSelectionService(generator: generator, log: log, weatherSource: { weather.read() })
        generator.result = .success(SelectionDraft(summary: secret, searchTerms: [secret]))
        _ = try await weatherService.interpret("适合现在的天气听的\(secret)")
        #expect(generator.calls.last?.weatherContext != nil)
        weather.status = .noLocation
        _ = try? await weatherService.interpret("适合现在的天气听的\(secret)")

        let messages = log.entries().map(\.message)
        #expect(messages.count >= 7)
        #expect(messages.allSatisfy { !$0.contains(secret) && !$0.contains("天气") })
        #expect(messages.contains { $0.contains("weather context: no") })
        #expect(messages.contains { $0.contains("weather context: yes") })
        #expect(messages.contains { $0.contains("weatherUnavailable:noLocation") })
    }
}

#if DEBUG_PANEL
/// 模拟生成器的关键词分支、可用性与故障注入，以及调试开关。
@MainActor
struct MockSelectionGeneratorTests {
    @Test func focusKeywordsPickFocusGenreAndLofiTerms() {
        let draft = MockSelectionGenerator.draft(for: "适合深夜写代码的歌", genreHints: ["Pop", "Ambient", "Dance/Electronic"])
        #expect(draft.conditions == [ConditionDraft(.genre, textValue: "Dance/Electronic")])
        #expect(draft.searchTerms == ["lofi", "chillhop"])
        #expect(draft.targetCount == nil)
    }

    @Test func focusWithoutMatchingGenreGivesOnlySearchTerms() {
        let draft = MockSelectionGenerator.draft(for: "专注学习", genreHints: ["Pop"])
        #expect(draft.conditions.isEmpty)
        #expect(draft.searchTerms == ["lofi", "chillhop"])
    }

    @Test func longTimeNoListenGivesDaysAndPlayCount() {
        let draft = MockSelectionGenerator.draft(for: "很久没听的老歌", genreHints: [])
        #expect(draft.conditions == [
            ConditionDraft(.notPlayedWithinDays, numberValue: 90),
            ConditionDraft(.minPlayCount, numberValue: 5),
        ])
        #expect(draft.searchTerms.isEmpty)
    }

    @Test func reviewDemoTextOffersPickSearchAndSave() async throws {
        let text = AppDemoScreen.naturalSelectionText(review: true)
        let draft = MockSelectionGenerator.draft(for: text, genreHints: [])
        #expect(draft.conditions == [
            ConditionDraft(.notPlayedWithinDays, numberValue: 90),
            ConditionDraft(.minPlayCount, numberValue: 5),
        ])
        #expect(draft.searchTerms == MockSelectionGenerator.nostalgiaSearchTerms)

        let service = NaturalSelectionService(generator: MockSelectionGenerator(delay: .zero), log: AppLog())
        let selection = try await service.interpret(text).selection
        let review = NaturalSelectionReview(selection: selection)
        #expect(review.canPickFromLibrary && review.canSearch && review.canSaveAsRule)
    }

    @Test func excludedArtistIsNegated() {
        let draft = MockSelectionGenerator.draft(for: "很久没听的歌，不要周杰伦的", genreHints: [])
        #expect(draft.conditions.count == 3)
        #expect(draft.conditions.last == ConditionDraft(.artist, textValue: "周杰伦", isNegated: true))
        #expect(MockSelectionGenerator.excludedName(in: "不要 Taylor Swift") == "Taylor Swift")
        #expect(MockSelectionGenerator.excludedName(in: "不要，") == nil)
    }

    @Test func otherTextGivesOnlySearchTermAndCount() {
        let draft = MockSelectionGenerator.draft(for: "开心的夏天来 20 首", genreHints: ["Pop"])
        #expect(draft.conditions.isEmpty)
        #expect(draft.searchTerms == ["开心的夏天来 20 首"])
        #expect(draft.targetCount == 20)
    }

    @Test func simulatesUnavailabilityAndInjectedFailures() async throws {
        let mock = MockSelectionGenerator(delay: .zero)
        mock.availability = .modelNotReady
        await #expect(throws: NaturalSelectionError.unavailable(.modelNotReady)) {
            try await mock.generate(from: "专注", genreHints: [], weatherContext: nil)
        }
        mock.availability = .available
        mock.failNextRequest(with: LanguageModelSession.GenerationError.rateLimited(.init(debugDescription: "test")))
        let service = NaturalSelectionService(generator: mock, log: AppLog()) { ["Ambient"] }
        await #expect(throws: NaturalSelectionError.busy(code: "rateLimited")) {
            try await service.interpret("专注")
        }
        let result = try await service.interpret("专注")
        #expect(result.selection.predicates == [.genre(.contains, "Ambient")])
        #expect(result.selection.searchTerms == ["lofi", "chillhop"])
        #expect(mock.requestCount == 3)
        #expect(mock.lastGenreHints == ["Ambient"])
    }

    @Test func debugSwitchReplacesGenerator() {
        let environment = makeDebugTestEnvironment()
        let model = DebugPanelModel(environment: environment)
        #expect(!model.useMockNaturalSelection)
        #expect(environment.naturalSelection.generator is FoundationModelsSelectionGenerator)

        model.useMockNaturalSelection = true
        #expect(environment.naturalSelection.generator is MockSelectionGenerator)
        model.mockNaturalSelectionAvailability = .deviceNotEligible
        #expect(environment.naturalSelection.availability == .deviceNotEligible)

        model.useMockNaturalSelection = false
        #expect(environment.naturalSelection.generator is FoundationModelsSelectionGenerator)
    }
}
#endif
