import Foundation
import FoundationModels
import MusicMateCore
import Testing
@testable import MusicMate

/// 结构化生成的镜像类型 → Core 草稿。
@MainActor
struct GeneratedSelectionConversionTests {
    @Test func convertsAllFieldsIncludingNegation() {
        let generated = GeneratedSelection(
            summary: "深夜写代码，不要某艺人",
            conditions: [
                GeneratedCondition(kind: "genre", textValue: "Electronic"),
                GeneratedCondition(kind: "artist", textValue: "某艺人", isNegated: true),
                GeneratedCondition(kind: "notPlayedWithinDays", numberValue: 90),
            ],
            searchTerms: ["lofi", "chillhop"],
            targetCount: 20
        )
        let expected = SelectionDraft(
            summary: "深夜写代码，不要某艺人",
            conditions: [
                ConditionDraft(.genre, textValue: "Electronic"),
                ConditionDraft(.artist, textValue: "某艺人", isNegated: true),
                ConditionDraft(.notPlayedWithinDays, numberValue: 90),
            ],
            searchTerms: ["lofi", "chillhop"],
            targetCount: 20
        )
        #expect(generated.draft == expected)
    }

    @Test func keepsEmptyAndMissingFieldsForTheValidator() {
        let draft = GeneratedSelection(summary: "", conditions: [GeneratedCondition(kind: "minPlayCount")]).draft
        #expect(draft.summary.isEmpty)
        #expect(draft.searchTerms.isEmpty)
        #expect(draft.targetCount == nil)
        #expect(draft.conditions == [ConditionDraft(kind: "minPlayCount")])
        // 缺次数的条件由校验器丢弃并说明。
        let validated = SelectionDraftValidator.validate(draft)
        #expect(validated.isEmpty)
        #expect(validated.notes.last == SelectionDraftValidator.emptyResultNote)
    }

    /// 宏生成的 `init(_: GeneratedContent)`：可选字段缺省时为 nil。
    @Test func parsesGeneratedContentWithOmittedOptionals() throws {
        let json = #"{"summary":"很久没听的歌","conditions":[{"kind":"notPlayedWithinDays","numberValue":90},{"kind":"artist","textValue":"某艺人","isNegated":true}],"searchTerms":["怀旧"]}"#
        let generated = try GeneratedSelection(GeneratedContent(json: json))
        let expected = SelectionDraft(
            summary: "很久没听的歌",
            conditions: [
                ConditionDraft(.notPlayedWithinDays, numberValue: 90),
                ConditionDraft(.artist, textValue: "某艺人", isNegated: true),
            ],
            searchTerms: ["怀旧"]
        )
        #expect(generated.draft == expected)
    }
}

/// SystemLanguageModel.Availability → 自有枚举。
struct NaturalSelectionAvailabilityTests {
    @Test func mapsSystemModelAvailability() {
        #expect(NaturalSelectionAvailability.from(.available, supportsLocale: true) == .available)
        #expect(NaturalSelectionAvailability.from(.available, supportsLocale: false) == .unsupportedLocale)
        #expect(NaturalSelectionAvailability.from(.unavailable(.deviceNotEligible), supportsLocale: true) == .deviceNotEligible)
        #expect(
            NaturalSelectionAvailability.from(.unavailable(.appleIntelligenceNotEnabled), supportsLocale: true)
                == .appleIntelligenceNotEnabled
        )
        #expect(NaturalSelectionAvailability.from(.unavailable(.modelNotReady), supportsLocale: false) == .modelNotReady)
    }

    @Test func checksLocaleOnlyWhenModelIsAvailable() {
        var localeChecks = 0
        func supports() -> Bool {
            localeChecks += 1
            return true
        }
        _ = NaturalSelectionAvailability.from(.unavailable(.modelNotReady), supportsLocale: supports())
        #expect(localeChecks == 0)
        _ = NaturalSelectionAvailability.from(.available, supportsLocale: supports())
        #expect(localeChecks == 1)
    }

    @Test func onlyAvailableIsAvailableAndEveryCaseExplains() {
        for availability in NaturalSelectionAvailability.allCases {
            #expect(availability.isAvailable == (availability == .available))
            #expect(!availability.explanation.isEmpty)
        }
    }
}

/// 端上模型错误 → NaturalSelectionError。
struct NaturalSelectionErrorMappingTests {
    @Test func passesThroughOwnErrorsAndCancellation() {
        #expect(NaturalSelectionError.map(NaturalSelectionError.inputTooLong(limit: 200)) == .inputTooLong(limit: 200))
        #expect(NaturalSelectionError.map(CancellationError()) == .cancelled)
    }

    /// iOS 26 运行时抛的类型（27.0 起弃用）；全部 case 都能构造。
    @Test func mapsLegacyGenerationErrors() {
        typealias GenerationError = LanguageModelSession.GenerationError
        let context = GenerationError.Context(debugDescription: "test")
        let cases: [(GenerationError, NaturalSelectionError)] = [
            (.exceededContextWindowSize(context), .descriptionTooLong),
            (.assetsUnavailable(context), .busy(code: "assetsUnavailable")),
            (.guardrailViolation(context), .contentNotAllowed(code: "guardrailViolation")),
            (.unsupportedGuide(context), .unknown(code: "unsupportedGuide")),
            (.unsupportedLanguageOrLocale(context), .unsupportedLanguage),
            (.decodingFailure(context), .notUnderstood(code: "decodingFailure")),
            (.rateLimited(context), .busy(code: "rateLimited")),
            (.concurrentRequests(context), .busy(code: "concurrentRequests")),
            (.refusal(GenerationError.Refusal(transcriptEntries: []), context), .contentNotAllowed(code: "refusal")),
        ]
        for (error, expected) in cases {
            #expect(NaturalSelectionError.map(error) == expected)
        }
    }

    /// iOS 27 起的类型（27.0 新增，全部 case 都能构造；在更早的系统上跳过）。
    @Test func mapsCurrentErrors() {
        guard #available(iOS 27, *) else { return }
        let cases: [(any Error, NaturalSelectionError)] = [
            (
                LanguageModelError.contextSizeExceeded(.init(contextSize: 4096, tokenCount: 5000, debugDescription: "test")),
                .descriptionTooLong
            ),
            (LanguageModelError.rateLimited(.init(resetDate: nil, debugDescription: "test")), .busy(code: "rateLimited")),
            (LanguageModelError.guardrailViolation(.init(debugDescription: "test")), .contentNotAllowed(code: "guardrailViolation")),
            (LanguageModelError.refusal(.init(explanation: "test", debugDescription: "test")), .contentNotAllowed(code: "refusal")),
            (
                LanguageModelError.unsupportedCapability(.init(capability: .vision, debugDescription: "test")),
                .unknown(code: "unsupportedCapability")
            ),
            (
                LanguageModelError.unsupportedTranscriptContent(.init(unsupportedContent: [], debugDescription: "test")),
                .unknown(code: "unsupportedTranscriptContent")
            ),
            (
                LanguageModelError.unsupportedGenerationGuide(.init(schemaName: nil, debugDescription: "test")),
                .unknown(code: "unsupportedGenerationGuide")
            ),
            (
                LanguageModelError.unsupportedLanguageOrLocale(.init(languageCode: .chinese, debugDescription: "test")),
                .unsupportedLanguage
            ),
            (LanguageModelError.timeout(.init(debugDescription: "test")), .busy(code: "timeout")),
            (SystemLanguageModel.Error.assetsUnavailable(.init(debugDescription: "test")), .busy(code: "assetsUnavailable")),
            (LanguageModelSession.Error.concurrentRequests, .busy(code: "concurrentRequests")),
            (LanguageModelSession.Error.transcriptMutationWhileResponding, .unknown(code: "transcriptMutationWhileResponding")),
            (GeneratedContent.ParsingError(rawContent: "{", debugDescription: "test"), .notUnderstood(code: "parsing")),
        ]
        for (error, expected) in cases {
            #expect(NaturalSelectionError.map(error) == expected)
        }
    }

    @Test func otherErrorsAreUnknownWithCode() {
        let error = URLError(.timedOut)
        let code = AppLog.code(of: error)
        let mapped = NaturalSelectionError.map(error)
        #expect(mapped == .unknown(code: code))
        #expect(mapped.message.contains(code))
        #expect(mapped.logCode == "unknown:\(code)")
    }

    @Test func messagesAndCodes() {
        let errors: [NaturalSelectionError] = [
            .emptyInput, .inputTooLong(limit: 200), .unavailable(.modelNotReady), .contentNotAllowed(code: "refusal"),
            .unsupportedLanguage, .descriptionTooLong, .busy(code: "timeout"), .notUnderstood(code: "parsing"),
            .cancelled, .unknown(code: "X#1"),
        ]
        for error in errors {
            #expect(!error.message.isEmpty)
            #expect(error.errorDescription == error.message)
        }
        #expect(NaturalSelectionError.inputTooLong(limit: 200).message.contains("200"))
        #expect(NaturalSelectionError.unavailable(.modelNotReady).message.contains(NaturalSelectionAvailability.modelNotReady.explanation))
        #expect(NaturalSelectionError.emptyInput.code == nil)
        #expect(NaturalSelectionError.busy(code: "timeout").code == "timeout")
        #expect(NaturalSelectionError.emptyInput.logCode == "emptyInput")
        #expect(NaturalSelectionError.unavailable(.modelNotReady).logCode == "unavailable:modelNotReady")
    }
}
