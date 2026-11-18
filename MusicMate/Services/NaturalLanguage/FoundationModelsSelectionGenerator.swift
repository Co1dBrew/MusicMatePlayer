import Foundation
import FoundationModels
import MusicMateCore

/// 端上模型实现：Apple 智能的系统语言模型（FoundationModels，iOS 26+）。
///
/// - 每次请求新建会话：同一会话一次只能处理一个请求，选曲也不需要保留上下文。
/// - greedy 采样（同样的描述得到同样的结果），输出限长 ``maximumResponseTokens``。
/// - 只用端上的 `SystemLanguageModel`，不用服务器端模型（`PrivateCloudComputeLanguageModel`）与 Adapter。
/// - 结构化生成：模型填 ``GeneratedSelection``，再逐字段转成 Core 的 `SelectionDraft`（清洗、校验由服务做）。
final class FoundationModelsSelectionGenerator: SelectionDraftGenerating {
    /// 输出上限（token）：6 个条件 + 3 个搜索词 + 一句概括绰绰有余，也防止异常输出拖太久。
    static let maximumResponseTokens = 600

    private let model: SystemLanguageModel
    private let locale: Locale
    /// `prewarm()` 预热好的会话：下一次 `generate` 直接用它，用过即丢（仍是每次请求一个新会话）。
    private var preparedSession: LanguageModelSession?

    init(model: SystemLanguageModel = .default, locale: Locale = .current) {
        self.model = model
        self.locale = locale
    }

    var availability: NaturalSelectionAvailability {
        .from(model.availability, supportsLocale: model.supportsLocale(locale))
    }

    /// 打开输入界面时调用：建好会话并 `prewarm()`（系统提前载入模型）。模型不可用或已有预热的会话时不做。
    func prewarm() {
        guard preparedSession == nil, case .available = model.availability else { return }
        let session = makeSession()
        session.prewarm()
        preparedSession = session
    }

    func generate(from text: String, genreHints: [String], weatherContext: String?) async throws -> SelectionDraft {
        let session = preparedSession ?? makeSession()
        preparedSession = nil
        let response = try await session.respond(
            to: NaturalSelectionPrompt.prompt(for: text, genreHints: genreHints, weatherContext: weatherContext),
            generating: GeneratedSelection.self,
            includeSchemaInPrompt: true,
            options: GenerationOptions(samplingMode: .greedy, maximumResponseTokens: Self.maximumResponseTokens)
        )
        return response.content.draft
    }

    private func makeSession() -> LanguageModelSession {
        LanguageModelSession(model: model, instructions: NaturalSelectionPrompt.instructions)
    }
}

// MARK: - 结构化生成的镜像类型

/// 结构化生成用的选曲草稿，逐字段镜像 Core 的 `SelectionDraft`；属性顺序就是生成顺序。
/// 默认 MainActor 隔离下必须写 `nonisolated`：`Generable` 要求非隔离的一致性。
@Generable(description: "根据用户对想听的音乐的描述得到的选曲草稿")
nonisolated struct GeneratedSelection {
    @Guide(description: "一句简短的中文概括，说明用户想听什么")
    var summary: String

    @Guide(description: "资料库筛选条件，需同时满足；描述无法表达成条件时留空", .maximumCount(6))
    var conditions: [GeneratedCondition]

    @Guide(description: "1 到 3 个适合在 Apple Music 搜索的简短关键词（风格、情绪或场景）", .maximumCount(3))
    var searchTerms: [String]

    @Guide(description: "用户明确说了歌曲数量时填写，否则不填")
    var targetCount: Int?

    init(summary: String, conditions: [GeneratedCondition] = [], searchTerms: [String] = [], targetCount: Int? = nil) {
        self.summary = summary
        self.conditions = conditions
        self.searchTerms = searchTerms
        self.targetCount = targetCount
    }

    /// 转成 Core 的草稿：只搬字段，不清洗（交给 `SelectionDraftValidator`）。
    var draft: SelectionDraft {
        SelectionDraft(
            summary: summary,
            conditions: conditions.map(\.draft),
            searchTerms: searchTerms,
            targetCount: targetCount
        )
    }
}

/// 结构化生成用的筛选条件，镜像 Core 的 `ConditionDraft`；`kind` 只能取 `ConditionDraft.Kind` 的 rawValue。
@Generable(description: "一个资料库筛选条件")
nonisolated struct GeneratedCondition {
    @Guide(description: "条件类型", .anyOf(ConditionDraft.Kind.allCases.map(\.rawValue)))
    var kind: String

    @Guide(description: "genre、artist 的名称；其他类型不填")
    var textValue: String?

    @Guide(description: "天数或播放次数；genre、artist 不填")
    var numberValue: Int?

    @Guide(description: "只有排除某个流派或艺人时填 true；其他情况不填")
    var isNegated: Bool?

    init(kind: String, textValue: String? = nil, numberValue: Int? = nil, isNegated: Bool? = nil) {
        self.kind = kind
        self.textValue = textValue
        self.numberValue = numberValue
        self.isNegated = isNegated
    }

    var draft: ConditionDraft {
        ConditionDraft(kind: kind, textValue: textValue, numberValue: numberValue, isNegated: isNegated)
    }
}
