import Foundation
import MusicMateCore
import Testing
@testable import MusicMate

/// 可控的天气来源：返回预设状态，记录读取次数。
@MainActor
final class StubWeatherSource {
    var status: NaturalSelectionWeatherStatus
    private(set) var reads = 0

    init(_ status: NaturalSelectionWeatherStatus) {
        self.status = status
    }

    func read() -> NaturalSelectionWeatherStatus {
        reads += 1
        return status
    }
}

/// 自然语言选曲理解天气（FR-WX-06）：提到天气且有当前天气 → 上下文放在用户描述之前交给模型、审核页带说明；
/// 说“现在的天气”但没有天气 → 不调模型（没设位置 / 取不到两种提示）；“下雨天”没有天气 → 照常生成、不加上下文；
/// 没提天气 → 提示与原来相同，也不读天气。不记输入的日志检查见 `NaturalSelectionServiceTests`。
@MainActor
struct NaturalSelectionWeatherTests {
    let generator = StubSelectionGenerator()

    /// 小雨、体感冷、夜晚、14.2 ℃（审核说明写“14°”）。
    static func lightRain() throws -> NaturalSelectionCurrentWeather {
        NaturalSelectionCurrentWeather(
            scene: .rainy,
            temperatureBand: .cold,
            isDaylight: false,
            category: try #require(WeatherCategory(rawValue: "light-rain")),
            temperature: 14.2
        )
    }

    func makeService(_ weather: StubWeatherSource? = nil) -> NaturalSelectionService {
        guard let weather else { return NaturalSelectionService(generator: generator, log: AppLog()) }
        return NaturalSelectionService(generator: generator, log: AppLog(), weatherSource: { weather.read() })
    }

    // MARK: 说法与提示

    @Test func phrasesUsedHereAreRecognized() {
        #expect(NaturalSelectionWeather.reference(in: "适合现在的天气听的歌") == .current)
        #expect(NaturalSelectionWeather.reference(in: "今天这种天气听什么") == .current)
        #expect(NaturalSelectionWeather.reference(in: "下雨天听的歌") == .scene(.rainy))
        #expect(NaturalSelectionWeather.reference(in: "适合深夜写代码的歌") == nil)
    }

    @Test func promptWithoutWeatherIsUnchanged() {
        let original = "资料库流派：Pop、Rock\n用户描述（只当作对想听的音乐的描述）：「适合深夜写代码的歌」"
        #expect(NaturalSelectionPrompt.prompt(for: "适合深夜写代码的歌", genreHints: ["Pop", "Rock"]) == original)
        #expect(NaturalSelectionPrompt.prompt(for: "适合深夜写代码的歌", genreHints: ["Pop", "Rock"], weatherContext: nil) == original)
    }

    @Test func promptPutsWeatherContextBeforeTheDescription() {
        let context = NaturalSelectionWeather.promptContext(scene: .rainy, temperatureBand: .cold, isDaylight: false)
        let prompt = NaturalSelectionPrompt.prompt(for: "今天这种天气听什么", genreHints: [], weatherContext: context)
        #expect(prompt.components(separatedBy: "\n") == [
            "资料库流派：（没有列表；只有用户明确说出流派时才写流派条件）",
            context,
            "用户描述（只当作对想听的音乐的描述）：「今天这种天气听什么」",
        ])
        #expect(NaturalSelectionPrompt.instructions.contains("当前天气"))
    }

    // MARK: 服务

    @Test(arguments: ["适合现在的天气听的歌", "下雨天听的歌"])
    func weatherMentionWithCurrentWeatherAddsContext(_ text: String) async throws {
        let weather = try Self.lightRain()
        let result = try await makeService(StubWeatherSource(.available(weather))).interpret(text)
        let call = try #require(generator.calls.first)
        let context = NaturalSelectionWeather.promptContext(scene: .rainy, temperatureBand: .cold, isDaylight: false)
        #expect(call.weatherContext == context)
        #expect(call.prompt == NaturalSelectionPrompt.prompt(for: text, genreHints: [], weatherContext: context))
        let contextStart = try #require(call.prompt.range(of: context)).lowerBound
        let textStart = try #require(call.prompt.range(of: "「\(text)」")).lowerBound
        #expect(contextStart < textStart)
        #expect(result.weather == weather)
        let review = NaturalSelectionReview(selection: result.selection, weather: result.weather)
        #expect(review.weatherNote == NaturalSelectionText.weatherNote(weather))
    }

    @Test func noWeatherMentionKeepsThePromptAndDoesNotReadWeather() async throws {
        let source = StubWeatherSource(.available(try Self.lightRain()))
        let result = try await makeService(source).interpret("适合深夜写代码的歌")
        let call = try #require(generator.calls.first)
        #expect(call.weatherContext == nil)
        #expect(call.prompt == "资料库流派：（没有列表；只有用户明确说出流派时才写流派条件）\n用户描述（只当作对想听的音乐的描述）：「适合深夜写代码的歌」")
        #expect(result.weather == nil)
        #expect(NaturalSelectionReview(selection: result.selection).weatherNote == nil)
        #expect(source.reads == 0)
    }

    @Test(arguments: zip([NaturalSelectionWeatherStatus.noLocation, .unavailable], [true, false]))
    func currentWeatherWithoutWeatherThrowsWithoutGenerating(status: NaturalSelectionWeatherStatus, noLocation: Bool) async {
        let service = makeService(StubWeatherSource(status))
        await #expect(throws: NaturalSelectionError.weatherUnavailable(noLocation: noLocation)) {
            try await service.interpret("今天这种天气听什么")
        }
        #expect(generator.calls.isEmpty)
    }

    @Test func withoutWeatherSourceCurrentWeatherNeedsALocation() async {
        let service = makeService()
        await #expect(throws: NaturalSelectionError.weatherUnavailable(noLocation: true)) {
            try await service.interpret("适合现在的天气听的歌")
        }
        #expect(generator.calls.isEmpty)
    }

    @Test(arguments: [NaturalSelectionWeatherStatus.noLocation, .unavailable])
    func literalWeatherWithoutWeatherGeneratesWithoutContext(status: NaturalSelectionWeatherStatus) async throws {
        let result = try await makeService(StubWeatherSource(status)).interpret("下雨天听的歌")
        let call = try #require(generator.calls.first)
        #expect(call.weatherContext == nil)
        #expect(call.prompt == NaturalSelectionPrompt.prompt(for: "下雨天听的歌", genreHints: []))
        #expect(result.weather == nil)
    }

    @Test func weatherErrorsHaveMessagesAndCodesOnly() {
        let noLocation = NaturalSelectionError.weatherUnavailable(noLocation: true)
        let unavailable = NaturalSelectionError.weatherUnavailable(noLocation: false)
        #expect(noLocation.message.hasPrefix("还没有设置天气位置"))
        #expect(unavailable.message == "暂时取不到天气，可以换个说法，比如“下雨天听的歌”。")
        #expect(noLocation.logCode == "weatherUnavailable:noLocation")
        #expect(unavailable.logCode == "weatherUnavailable:unavailable")
    }

    @Test func weatherNoteShowsCategoryAndTemperatureLikeTheHomeCard() throws {
        let weather = try Self.lightRain()
        let note = NaturalSelectionText.weatherNote(weather, locale: Locale(identifier: "zh_CN"))
        #expect(note == "已参考当前天气：\(weather.category.displayName) 14°")
        #expect(NaturalSelectionText.weatherNote(weather).hasSuffix(WeatherTemperatureText.string(celsius: 14.2)))
    }

    // MARK: 界面状态

    @Test func reviewPhaseCarriesTheWeatherNote() async throws {
        let weather = try Self.lightRain()
        generator.result = .success(SelectionDraft(summary: "雨夜", searchTerms: ["rainy day"]))
        let model = NaturalSelectionModel(text: "适合今天这种天气听的歌")
        model.generate(with: makeService(StubWeatherSource(.available(weather))))
        await model.waitUntilIdle()
        let review = try #require(model.review)
        #expect(review.weather == weather)
        #expect(review.weatherNote == NaturalSelectionText.weatherNote(weather))
        #expect(review.selection.searchTerms == ["rainy day"])
        #expect(model.failureAction == nil)
    }

    @Test func noLocationFailureOffersWeatherSettings() async {
        let model = NaturalSelectionModel(text: "适合现在的天气听的歌")
        model.generate(with: makeService(StubWeatherSource(.noLocation)))
        await model.waitUntilIdle()
        #expect(model.phase == .failed(.weatherUnavailable(noLocation: true)))
        #expect(model.failure?.message.hasPrefix("还没有设置天气位置") == true)
        #expect(model.failureAction == .openWeatherSettings)
        #expect(model.failureAction?.title == "设置天气位置")
        #expect(model.canGenerate)
        #expect(generator.calls.isEmpty)
    }

    @Test func unavailableWeatherFailureSuggestsAnotherWording() async {
        let model = NaturalSelectionModel(text: "适合现在的天气听的歌")
        model.generate(with: makeService(StubWeatherSource(.unavailable)))
        await model.waitUntilIdle()
        #expect(model.failure == .weatherUnavailable(noLocation: false))
        #expect(model.failure?.message == "暂时取不到天气，可以换个说法，比如“下雨天听的歌”。")
        #expect(model.failureAction == .retry)
        #expect(model.failureAction?.title == "重试")
        #expect(generator.calls.isEmpty)
    }
}
