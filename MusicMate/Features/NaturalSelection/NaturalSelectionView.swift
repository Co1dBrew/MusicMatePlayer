import MusicMateCore
import SwiftUI

/// 自然语言选曲（1.2，PRD FR-REC-04；sheet，自带 NavigationStack，由搜索页的入口卡片打开）：
/// 输入描述 → 端上模型生成（“正在理解…”，可取消）→ 审核（摘要、条件、搜索词、目标数量、提示）→
/// 用户点按才执行：在资料库中挑选（免费）/ 搜索 Apple Music（关闭面板、切到搜索标签）/ 保存为智能歌单（Pro）/ 重新描述。
///
/// 输入页、审核页和审核页里的大分组是独立的 View 结构体，避免全部内联进 `body` 的类型（F1d：body 值过大会在
/// 真机上栈溢出，上限见 `ViewBodySizeTests`）。要关闭面板、弹出编辑器或购买页的操作留在本视图，经
/// `NaturalSelectionReviewActions` 传给审核页。
struct NaturalSelectionView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(EntitlementStore.self) private var entitlements
    @Environment(PlayerCoordinator.self) private var player
    @Environment(AppRouter.self) private var router
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss
    @State private var model: NaturalSelectionModel
    @State private var editor: SmartRuleEditorRequest?
    @State private var paywallFeature: ProFeature?
    @State private var didStart = false
    /// 点了“设置天气位置”：面板消失后再切到 设置 > 天气（FR-WX-06）。
    @State private var opensWeatherSettingsOnDisappear = false
    private let generatesOnAppear: Bool

    init(request: NaturalSelectionRequest) {
        _model = State(initialValue: NaturalSelectionModel(text: request.initialText))
        generatesOnAppear = request.generatesOnAppear
    }

    var body: some View {
        NavigationStack {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .themedBackground()
                .navigationTitle(Text("用一句话选曲"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("关闭") { dismiss() }
                    }
                }
                .sheet(item: $editor) { request in
                    // 与规则列表相同的保存路径：编辑器自己写入 env.smartRules。
                    SmartRuleEditorView(rule: request.rule, template: request.template) { rule in
                        model.didSaveRule(rule)
                    }
                }
        }
        .proPaywall(feature: $paywallFeature)
        .task {
            guard !didStart else { return }
            didStart = true
            environment.naturalSelection.prewarm()
            if generatesOnAppear {
                model.generate(with: environment.naturalSelection)
            }
        }
        .onDisappear {
            model.cancel()
            if opensWeatherSettingsOnDisappear {
                opensWeatherSettingsOnDisappear = false
                router.openSettings(.weather)
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .editing:
            NaturalSelectionInputForm(model: model)
        case .generating:
            generatingView
        case let .failed(error):
            failureView(error)
        case .review:
            if let review = model.review {
                NaturalSelectionReviewList(review: review, model: model, actions: reviewActions)
            }
        }
    }

    // MARK: 生成中 / 失败

    private var generatingView: some View {
        VStack(spacing: 16) {
            ProgressView()
                .controlSize(.large)
            Text("正在理解…")
                .themedFont(.title3, weight: .semibold)
                .foregroundStyle(theme.colors.textPrimary)
            Text(verbatim: "“\(model.submittedText)”")
                .themedFont(.subheadline)
                .foregroundStyle(theme.colors.textSecondary)
                .multilineTextAlignment(.center)
                .lineLimit(4)
            Button("取消") { model.cancel() }
                .buttonStyle(.bordered)
                .frame(minWidth: 44, minHeight: 44)
        }
        .padding(24)
    }

    private func failureView(_ error: NaturalSelectionError) -> some View {
        let action = model.failureAction ?? .retry
        return VStack(spacing: 8) {
            MusicStatusView(
                systemImage: action == .openWeatherSettings ? "location.slash" : "exclamationmark.triangle",
                title: String(localized: "没能生成"),
                message: error.message,
                actionTitle: action.title,
                action: { performFailureAction(action) }
            )
            Button("重新描述") { model.revise() }
                .buttonStyle(.borderless)
                .frame(minHeight: 44)
        }
        .padding(24)
    }

    /// 失败页主按钮：重试；或（还没有设置天气位置时）关闭面板，等面板消失后再切到 设置 > 天气（见 `.onDisappear`），
    /// 不在关面板的同时切标签。
    private func performFailureAction(_ action: NaturalSelectionModel.FailureAction) {
        switch action {
        case .retry:
            model.generate(with: environment.naturalSelection)
        case .openWeatherSettings:
            opensWeatherSettingsOnDisappear = true
            dismiss()
        }
    }

    // MARK: 操作（都由用户点按触发）

    private var reviewActions: NaturalSelectionReviewActions {
        NaturalSelectionReviewActions(
            pick: { refresh in Task { await pick(refresh: refresh) } },
            search: { search($0) },
            play: { play($0, shuffled: $1) },
            save: { save($0) }
        )
    }

    private func pick(refresh: Bool) async {
        let provider = environment.librarySnapshot
        let repository = environment.repository
        await model.pickFromLibrary {
            refresh ? await provider.refresh(from: repository) : await provider.load(from: repository)
        }
    }

    /// 关闭面板，切到搜索标签并在曲库中搜索（`AppRouter.pendingSearchQuery`，由 `SearchView` 取走）。
    private func search(_ term: String) {
        router.requestSearch(term)
        dismiss()
    }

    /// 先关闭面板再播放：播放失败、需要订阅时的提示由主界面的反馈宿主展示。
    private func play(_ tracks: [TrackItem], shuffled: Bool) {
        dismiss()
        Task { await TrackListPlayback.play(tracks, shuffled: shuffled, player: player, router: router) }
    }

    private func save(_ review: NaturalSelectionReview) {
        switch review.saveRoute(isUnlocked: entitlements.isUnlocked(.smartRules)) {
        case .paywall?:
            paywallFeature = .smartRules
        case let .editor(template)?:
            editor = SmartRuleEditorRequest(template: template)
        case nil:
            break
        }
    }
}

// MARK: - 输入

private struct NaturalSelectionInputForm: View {
    @Bindable var model: NaturalSelectionModel
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.theme) private var theme

    var body: some View {
        Form {
            Section {
                TextField(text: $model.text, prompt: Text("例如：适合深夜写代码的歌"), axis: .vertical) {
                    Text("描述想听的音乐")
                }
                .lineLimit(3 ... 8)
                .themedFont(.body)
                Text(verbatim: NaturalSelectionText.characterCount(model.characterCount))
                    .themedFont(.caption)
                    .foregroundStyle(model.isOverLimit ? theme.colors.danger : theme.colors.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .accessibilityLabel(Text("已输入 \(model.characterCount) 个字，最多 \(NaturalSelectionService.maxInputLength) 个字"))
            } header: {
                Text("想听什么样的音乐？")
            } footer: {
                if model.isOverLimit {
                    Text("描述最多 \(NaturalSelectionService.maxInputLength) 个字，请精简一些。")
                        .foregroundStyle(theme.colors.danger)
                }
            }
            .themedListRowBackground()

            Section {
                NaturalSelectionChipRow(
                    titles: NaturalSelectionModel.examples,
                    systemImage: "text.quote",
                    hint: Text("填入这句示例")
                ) { model.applyExample($0) }
                    .listRowInsets(EdgeInsets())
            } header: {
                Text("试试这样说")
            }
            .themedListRowBackground()

            Section {
                Button {
                    model.generate(with: environment.naturalSelection)
                } label: {
                    Label("生成", systemImage: "sparkles")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.themedPrimary)
                .disabled(!model.canGenerate)
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            } footer: {
                Text("描述只在这台设备上处理，不会上传。模型只给出筛选条件和搜索词，挑选、搜索和播放都由你确认后再进行。")
            }
        }
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.interactively)
    }
}

// MARK: - 审核

/// 审核页上由用户点按触发的操作；实现在 `NaturalSelectionView`（要关闭面板、弹出编辑器或购买页）。
private struct NaturalSelectionReviewActions {
    /// 在资料库中挑选；`refresh` 为 true 时重新读取资料库。
    let pick: (_ refresh: Bool) -> Void
    /// 关闭面板，在 Apple Music 中搜索这个词。
    let search: (_ term: String) -> Void
    /// 关闭面板后播放挑出的歌曲。
    let play: (_ tracks: [TrackItem], _ shuffled: Bool) -> Void
    /// 保存为智能歌单（未解锁时打开购买页）。
    let save: (_ review: NaturalSelectionReview) -> Void
}

private struct NaturalSelectionReviewList: View {
    let review: NaturalSelectionReview
    let model: NaturalSelectionModel
    let actions: NaturalSelectionReviewActions
    @Environment(\.theme) private var theme

    var body: some View {
        let selection = review.selection
        return List {
            if let note = review.weatherNote {
                // 参考了当前天气（FR-WX-06）：说明 + Apple 天气标识与法律说明链接（凡显示天气数据的地方都要有）。
                Section {
                    Label(note, systemImage: review.weather?.scene.symbolName ?? "cloud.sun")
                        .themedFont(.subheadline, weight: .semibold)
                        .foregroundStyle(theme.colors.textPrimary)
                    WeatherAttributionView()
                }
                .themedListRowBackground()
            }
            NaturalSelectionSummarySection(review: review, model: model)

            if !selection.predicates.isEmpty {
                Section {
                    ForEach(selection.predicates.indices, id: \.self) { index in
                        Label(NaturalSelectionText.condition(selection.predicates[index]), systemImage: "line.3.horizontal.decrease.circle")
                            .themedFont(.body)
                            .foregroundStyle(theme.colors.textPrimary)
                    }
                    if let count = selection.targetCount {
                        LabeledContent {
                            Text("\(count) 首")
                        } label: {
                            Text("目标数量")
                        }
                        .themedFont(.body)
                    }
                } header: {
                    Text("资料库筛选条件")
                } footer: {
                    Text("条件需同时满足。")
                }
                .themedListRowBackground()
            }

            if review.canSearch {
                Section {
                    NaturalSelectionChipRow(
                        titles: selection.searchTerms,
                        systemImage: "magnifyingglass",
                        hint: Text("关闭面板，在 Apple Music 中搜索这个词")
                    ) { actions.search($0) }
                        .listRowInsets(EdgeInsets())
                } header: {
                    Text("搜索词")
                } footer: {
                    Text("轻点搜索词，在 Apple Music 中搜索。")
                }
                .themedListRowBackground()
            }

            if !selection.notes.isEmpty {
                Section {
                    ForEach(selection.notes.indices, id: \.self) { index in
                        Label(selection.notes[index], systemImage: "info.circle")
                            .themedFont(.footnote)
                            .foregroundStyle(theme.colors.textSecondary)
                    }
                } header: {
                    Text("提示")
                }
                .themedListRowBackground()
            }

            NaturalSelectionActionsSection(review: review, model: model, actions: actions)
            NaturalSelectionPickSection(model: model, actions: actions)
        }
        .scrollContentBackground(.hidden)
    }
}

/// 审核页顶部：说明、原始描述与摘要；没有可用结果时给出提示。
private struct NaturalSelectionSummarySection: View {
    let review: NaturalSelectionReview
    let model: NaturalSelectionModel
    @Environment(\.theme) private var theme

    var body: some View {
        let selection = review.selection
        return Section {
            Label {
                Text(NaturalSelectionText.disclaimer)
                    .themedFont(.footnote, weight: .semibold)
                    .foregroundStyle(theme.colors.textPrimary)
            } icon: {
                Image(systemName: "sparkles")
                    .foregroundStyle(theme.colors.accent)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: "“\(model.submittedText)”")
                    .themedFont(.subheadline)
                    .foregroundStyle(theme.colors.textSecondary)
                if !selection.summary.isEmpty {
                    Text(verbatim: selection.summary)
                        .themedFont(.headline)
                        .foregroundStyle(theme.colors.textPrimary)
                }
            }
            .accessibilityElement(children: .combine)
            if review.isEmpty {
                Label(NaturalSelectionText.emptyResult, systemImage: "questionmark.bubble")
                    .themedFont(.subheadline)
                    .foregroundStyle(theme.colors.danger)
            }
        }
        .themedListRowBackground()
    }
}

private struct NaturalSelectionActionsSection: View {
    let review: NaturalSelectionReview
    let model: NaturalSelectionModel
    let actions: NaturalSelectionReviewActions
    @Environment(EntitlementStore.self) private var entitlements
    @Environment(\.theme) private var theme

    var body: some View {
        Section {
            if review.isSearchOnly {
                Label(NaturalSelectionText.searchOnlyReason, systemImage: "info.circle")
                    .themedFont(.footnote)
                    .foregroundStyle(theme.colors.textSecondary)
            }
            if review.canPickFromLibrary {
                actionButton(String(localized: "在资料库中挑选"), systemImage: "music.note.list") {
                    actions.pick(false)
                }
                .disabled(model.isPicking)
            }
            if let term = review.primarySearchTerm {
                actionButton(String(localized: "搜索 Apple Music：\(term)"), systemImage: "magnifyingglass") {
                    actions.search(term)
                }
            }
            if review.canSaveAsRule {
                actionButton(
                    String(localized: "保存为智能歌单"),
                    systemImage: "wand.and.stars",
                    locked: !entitlements.isUnlocked(.smartRules)
                ) {
                    actions.save(review)
                }
            }
            if let title = model.savedRuleTitle {
                Label(String(localized: "已保存为智能歌单“\(title)”，可在资料库 > 智能歌单中查看。"), systemImage: "checkmark.circle")
                    .themedFont(.footnote)
                    .foregroundStyle(theme.colors.textSecondary)
            }
            actionButton(String(localized: "重新描述"), systemImage: "arrow.uturn.backward") {
                model.revise()
            }
        } header: {
            Text("确认后再执行")
        } footer: {
            if review.canSaveAsRule {
                Text("在资料库中挑选与搜索免费；保存为智能歌单是 Pro 功能。")
            }
        }
        .themedListRowBackground()
    }

    private func actionButton(
        _ title: String,
        systemImage: String,
        locked: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Label(title, systemImage: systemImage)
                    .themedFont(.body, weight: .semibold)
                if locked {
                    Image(systemName: "lock.fill")
                        .imageScale(.small)
                        .accessibilityHidden(true)
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityHint(locked ? Text("Pro 功能，轻点查看购买页") : Text(verbatim: ""))
    }
}

/// 审核页底部：在资料库中挑选的进度与结果。
private struct NaturalSelectionPickSection: View {
    let model: NaturalSelectionModel
    let actions: NaturalSelectionReviewActions
    @Environment(AppEnvironment.self) private var environment
    @Environment(PlayerCoordinator.self) private var player
    @Environment(\.theme) private var theme

    var body: some View {
        switch model.pick {
        case .idle:
            EmptyView()
        case .loadingLibrary, .libraryUnavailable, .computing:
            Section {
                SmartRuleLibraryStatusView(provider: environment.librarySnapshot) {
                    actions.pick(true)
                }
            } header: {
                Text("资料库中的歌曲")
            }
            .themedListRowBackground()
        case let .ready(result):
            Section {
                Text(NaturalSelectionText.pickSummary(result))
                    .themedFont(.headline)
                    .foregroundStyle(theme.colors.textPrimary)
                if let note = NaturalSelectionText.unknownNote(result) {
                    Text(note)
                        .themedFont(.footnote)
                        .foregroundStyle(theme.colors.textSecondary)
                }
                SmartRuleLibraryFooterRow(library: result.library, isLoading: environment.librarySnapshot.isLoading) {
                    actions.pick(true)
                }
                HStack(spacing: 12) {
                    Button {
                        actions.play(result.tracks, false)
                    } label: {
                        Label("播放", systemImage: "play.fill").frame(maxWidth: .infinity)
                    }
                    Button {
                        actions.play(result.tracks, true)
                    } label: {
                        Label("随机播放", systemImage: "shuffle").frame(maxWidth: .infinity)
                    }
                }
                .buttonStyle(.themedPrimary)
                .disabled(result.tracks.isEmpty)
                if result.tracks.isEmpty {
                    Text("资料库里没有符合这些条件的歌曲。")
                        .themedFont(.subheadline)
                        .foregroundStyle(theme.colors.textSecondary)
                }
                ForEach(result.tracks.indices, id: \.self) { index in
                    let track = result.tracks[index]
                    TrackRowLabel(track: track, playability: player.playability(of: track), detail: .artist) {
                        EmptyView()
                    }
                }
            } header: {
                Text("资料库中的歌曲")
            } footer: {
                Text("轻点“播放”或“随机播放”后才会开始播放。")
            }
            .themedListRowBackground()
        }
    }
}

// MARK: - 入口卡片与 chips

/// 搜索页（搜索框为空时）的入口卡片；端上模型不可用时整张不显示（`NaturalSelectionEntry`）。
struct NaturalSelectionEntryCard: View {
    let action: () -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: "sparkles")
                    .themedFont(.title2)
                    .foregroundStyle(theme.colors.accent)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("用一句话描述想听的")
                        .themedFont(.headline)
                        .foregroundStyle(theme.colors.textPrimary)
                    Text("例如“适合深夜写代码的歌”“很久没听的老歌”")
                        .themedFont(.subheadline)
                        .foregroundStyle(theme.colors.textSecondary)
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .foregroundStyle(theme.colors.textSecondary)
                    .accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .themedCard()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint(Text("设备上的模型把描述变成筛选条件和搜索词，确认后再使用"))
    }
}

/// 一行可横向滚动的 chips（示例描述、搜索词），点按执行 `action`。
struct NaturalSelectionChipRow: View {
    let titles: [String]
    let systemImage: String
    let hint: Text
    let action: (String) -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(titles, id: \.self) { title in
                    Button {
                        action(title)
                    } label: {
                        Label(title, systemImage: systemImage)
                            .themedFont(.subheadline, weight: .medium)
                            .foregroundStyle(theme.colors.accent)
                            .padding(.horizontal, 14)
                            .frame(minHeight: 44)
                            .background(theme.colors.accent.opacity(0.12), in: Capsule())
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint(hint)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
        .scrollIndicators(.hidden)
    }
}
