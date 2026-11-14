import Foundation
import FoundationModels
import MusicMateCore

// MARK: - 生成器

/// 把用户对想听的音乐的描述转成选曲草稿（PRD FR-REC-04）。
///
/// 只生成条件与搜索词，不搜索、不播放；草稿由 ``NaturalSelectionService`` 交给 Core 的 `SelectionDraftValidator`
/// 校验后给用户审核。实现：`FoundationModelsSelectionGenerator`（端上模型）、`MockSelectionGenerator`（仅 DEBUG_PANEL）。
protocol SelectionDraftGenerating: AnyObject {
    /// 当前能否使用。每次读取都重新判断（用户可能刚开启 Apple 智能，模型可能刚下载完）。
    var availability: NaturalSelectionAvailability { get }

    /// 生成草稿。`text` 已去掉首尾空白、长度已检查；`genreHints` 是资料库里的流派名（可为空），提示模型原样使用。
    /// 抛出的错误由调用方经 ``NaturalSelectionError/map(_:)`` 归类。
    func generate(from text: String, genreHints: [String]) async throws -> SelectionDraft

    /// 预热（打开输入界面时调用）：提前载入模型，缩短第一次生成的等待。默认什么都不做（模拟模型、测试替身）。
    func prewarm()
}

extension SelectionDraftGenerating {
    func prewarm() {}
}

// MARK: - 可用性

/// 自然语言选曲（端上模型）能否使用。不可用时界面隐藏入口（PRD FR-REC-04）；`explanation` 给调试面板 / 诊断用。
nonisolated enum NaturalSelectionAvailability: String, CaseIterable, Hashable, Sendable {
    case available
    /// 设备不支持 Apple 智能。
    case deviceNotEligible
    /// 设备支持，但没有开启 Apple 智能。
    case appleIntelligenceNotEnabled
    /// 模型还没准备好（如正在下载）。
    case modelNotReady
    /// 模型可用，但不支持当前语言或地区。
    case unsupportedLocale
    /// 其他原因（如系统新增的不可用原因）。
    case unknown

    var isAvailable: Bool { self == .available }

    /// 中文说明（调试面板、诊断用）。
    var explanation: String {
        switch self {
        case .available: "可用"
        case .deviceNotEligible: "此设备不支持 Apple 智能"
        case .appleIntelligenceNotEnabled: "未开启 Apple 智能（设置 > Apple 智能与 Siri）"
        case .modelNotReady: "端上模型尚未就绪（可能正在下载）"
        case .unsupportedLocale: "端上模型不支持当前语言或地区"
        case .unknown: "端上模型不可用（原因未知）"
        }
    }

    /// 系统语言模型的可用性 → 自有枚举（纯函数，可单测）。模型可用时才看是否支持当前语言（`supportsLocale` 只在这时求值）。
    static func from(
        _ availability: SystemLanguageModel.Availability,
        supportsLocale: @autoclosure () -> Bool
    ) -> NaturalSelectionAvailability {
        switch availability {
        case .available:
            return supportsLocale() ? .available : .unsupportedLocale
        case .unavailable(let reason):
            switch reason {
            case .deviceNotEligible: return .deviceNotEligible
            case .appleIntelligenceNotEnabled: return .appleIntelligenceNotEnabled
            case .modelNotReady: return .modelNotReady
            @unknown default: return .unknown
            }
        }
    }
}

// MARK: - 错误

/// 自然语言选曲的错误。`message` 是给用户看的中文；`code` 是不含内容的错误码（可选），`logCode` 写日志用。
nonisolated enum NaturalSelectionError: Error, Hashable, Sendable, LocalizedError {
    /// 输入为空（去掉首尾空白后）。
    case emptyInput
    /// 输入超过 `limit` 个字符（生成前就拦下）。
    case inputTooLong(limit: Int)
    /// 端上模型当前不可用。
    case unavailable(NaturalSelectionAvailability)
    /// 内容不适合处理（安全护栏拦下或模型拒绝）。
    case contentNotAllowed(code: String)
    /// 不支持描述所用的语言或当前地区设置。
    case unsupportedLanguage
    /// 描述加上提示超出了模型的上下文长度。
    case descriptionTooLong
    /// 模型忙或暂时用不了（限流、并发请求、模型资源未就绪、超时），稍后再试。
    case busy(code: String)
    /// 模型的输出无法解析成草稿。
    case notUnderstood(code: String)
    /// 调用方已取消；界面不提示。
    case cancelled
    /// 其他错误（`code` 为错误码）。
    case unknown(code: String)

    var message: String {
        switch self {
        case .emptyInput: "请先描述想听什么样的音乐。"
        case .inputTooLong(let limit): "描述太长了，请控制在 \(limit) 个字以内。"
        case .unavailable(let availability): "此设备当前无法使用自然语言选曲：\(availability.explanation)。"
        case .contentNotAllowed: "这段描述不适合处理，请换一种说法。"
        case .unsupportedLanguage: "暂不支持这种语言或当前的地区设置，请换一种说法再试。"
        case .descriptionTooLong: "描述太长，模型处理不了，请精简后再试。"
        case .busy: "模型正忙，请稍后再试。"
        case .notUnderstood: "没能理解这段描述，请换一种说法再试。"
        case .cancelled: "已取消。"
        case .unknown(let code): "出了点问题，请稍后再试（错误码：\(code)）。"
        }
    }

    var errorDescription: String? { message }

    /// 错误码：来源错误的类别（如 `guardrailViolation`、`rateLimited`）、不可用原因或未知错误的 `<domain>#<code>`；其余为 nil。
    var code: String? {
        switch self {
        case .contentNotAllowed(let code), .busy(let code), .notUnderstood(let code), .unknown(let code): code
        case .unavailable(let availability): availability.rawValue
        case .emptyInput, .inputTooLong, .unsupportedLanguage, .descriptionTooLong, .cancelled: nil
        }
    }

    /// 写日志用：类别加错误码，不含用户输入与生成内容。
    var logCode: String {
        let name = switch self {
        case .emptyInput: "emptyInput"
        case .inputTooLong: "inputTooLong"
        case .unavailable: "unavailable"
        case .contentNotAllowed: "contentNotAllowed"
        case .unsupportedLanguage: "unsupportedLanguage"
        case .descriptionTooLong: "descriptionTooLong"
        case .busy: "busy"
        case .notUnderstood: "notUnderstood"
        case .cancelled: "cancelled"
        case .unknown: "unknown"
        }
        return code.map { "\(name):\($0)" } ?? name
    }

    /// 任意错误 → 自有错误。端上模型的两套错误都接：iOS 26 运行时抛 `LanguageModelSession.GenerationError`
    /// （27.0 起弃用）；用 27 SDK 编译、在 iOS 27 上运行时改抛 `LanguageModelError`、`SystemLanguageModel.Error`、
    /// `LanguageModelSession.Error`、`GeneratedContent.ParsingError`。弃用的类型只在这一组函数里出现；其余归为未知（带错误码）。
    static func map(_ error: any Error) -> NaturalSelectionError {
        if let error = error as? NaturalSelectionError { return error }
        if error is CancellationError { return .cancelled }
        if #available(iOS 27, *), let mapped = mapCurrent(error) { return mapped }
        if let error = error as? LanguageModelSession.GenerationError { return mapLegacy(error) }
        return .unknown(code: AppLog.code(of: error))
    }

    /// iOS 27 起的错误类型；不是这些类型时返回 nil。
    @available(iOS 27, *)
    private static func mapCurrent(_ error: any Error) -> NaturalSelectionError? {
        if let error = error as? LanguageModelError {
            switch error {
            case .contextSizeExceeded: return .descriptionTooLong
            case .rateLimited: return .busy(code: "rateLimited")
            case .guardrailViolation: return .contentNotAllowed(code: "guardrailViolation")
            case .refusal: return .contentNotAllowed(code: "refusal")
            case .unsupportedLanguageOrLocale: return .unsupportedLanguage
            case .timeout: return .busy(code: "timeout")
            case .unsupportedCapability: return .unknown(code: "unsupportedCapability")
            case .unsupportedTranscriptContent: return .unknown(code: "unsupportedTranscriptContent")
            case .unsupportedGenerationGuide: return .unknown(code: "unsupportedGenerationGuide")
            @unknown default: return .unknown(code: AppLog.code(of: error))
            }
        }
        if let error = error as? SystemLanguageModel.Error {
            switch error {
            case .assetsUnavailable: return .busy(code: "assetsUnavailable")
            @unknown default: return .unknown(code: AppLog.code(of: error))
            }
        }
        if let error = error as? LanguageModelSession.Error {
            switch error {
            case .concurrentRequests: return .busy(code: "concurrentRequests")
            case .transcriptMutationWhileResponding: return .unknown(code: "transcriptMutationWhileResponding")
            @unknown default: return .unknown(code: AppLog.code(of: error))
            }
        }
        if error is GeneratedContent.ParsingError { return .notUnderstood(code: "parsing") }
        return nil
    }

    /// iOS 26 的错误类型（27.0 起弃用，iOS 26 运行时仍会抛）。
    private static func mapLegacy(_ error: LanguageModelSession.GenerationError) -> NaturalSelectionError {
        switch error {
        case .exceededContextWindowSize: return .descriptionTooLong
        case .assetsUnavailable: return .busy(code: "assetsUnavailable")
        case .guardrailViolation: return .contentNotAllowed(code: "guardrailViolation")
        case .refusal: return .contentNotAllowed(code: "refusal")
        case .unsupportedLanguageOrLocale: return .unsupportedLanguage
        case .decodingFailure: return .notUnderstood(code: "decodingFailure")
        case .rateLimited: return .busy(code: "rateLimited")
        case .concurrentRequests: return .busy(code: "concurrentRequests")
        case .unsupportedGuide: return .unknown(code: "unsupportedGuide")
        @unknown default: return .unknown(code: AppLog.code(of: error))
        }
    }
}
