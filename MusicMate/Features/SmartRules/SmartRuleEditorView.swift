import MusicMateCore
import SwiftUI

/// 规则编辑（sheet，自带 NavigationStack）：名称、AND 条件的增删改、即时预览（命中 / 未知 / 不匹配、样本、
/// "未知"单列并注明哪个条件无法判定）、降级警告；有阻断性警告时"保存"不可用。保存到 `env.smartRules`。
struct SmartRuleEditorView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss
    @State private var model: SmartRuleEditorModel
    private let onSave: (SmartRule) -> Void

    /// 预览里显示的命中样本、未知歌曲数。
    private static let sampleLimit = 10

    init(rule: SmartRule? = nil, template: SmartRule? = nil, onSave: @escaping (SmartRule) -> Void) {
        _model = State(initialValue: SmartRuleEditorModel(rule: rule, template: template))
        self.onSave = onSave
    }

    var body: some View {
        NavigationStack {
            Form {
                titleSection
                conditionsSection
                warningsSection
                previewSection
                unknownSection
            }
            .scrollContentBackground(.hidden)
            .themedBackground()
            .navigationTitle(model.isNew ? Text("新建规则") : Text("编辑规则"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }
                        .disabled(!model.canSave)
                        .accessibilityHint(model.saveBlockReason.map { Text($0) } ?? Text(verbatim: ""))
                }
            }
            .onChange(of: model.predicates) { model.schedulePreview() }
            .task {
                // "收听时天气"条件求值要用收听日志（日志关着时这类条件都不匹配，条件下方给出提示）。
                model.listening = SmartRuleListeningSource(recorder: environment.listening)
                await loadLibrary(refresh: false)
            }
        }
    }

    // MARK: 名称与条件

    private var titleSection: some View {
        Section {
            TextField(text: $model.title, prompt: Text("例如：久未听的常听歌")) {
                Text("规则名称")
            }
            .themedFont(.body)
        } header: {
            Text("名称")
        } footer: {
            Text("同步到 Apple Music 时用作歌单名称。")
        }
        .themedListRowBackground()
    }

    private var conditionsSection: some View {
        Section {
            ForEach($model.conditions) { $condition in
                SmartRuleConditionEditor(
                    condition: $condition,
                    number: (model.conditions.firstIndex { $0.id == condition.id } ?? 0) + 1,
                    genres: model.genreSuggestions,
                    calendar: model.calendar
                ) {
                    model.removeCondition(id: condition.id)
                }
            }
            .onDelete { model.removeConditions(atOffsets: $0) }
            if let hint = model.listeningLogHint {
                SmartRuleWarningRow(text: hint, isBlocking: false)
            }
            Menu {
                ForEach(SmartRuleCondition.Field.editable) { field in
                    Button(SmartRuleText.fieldName(field)) { model.addCondition(field) }
                }
            } label: {
                Label("添加条件", systemImage: "plus.circle.fill")
                    .themedFont(.body)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            }
        } header: {
            Text("条件（需全部满足）")
        } footer: {
            Text("条件之间是“且”的关系：歌曲要同时满足全部条件才算命中。")
        }
        .themedListRowBackground()
    }

    // MARK: 警告

    @ViewBuilder
    private var warningsSection: some View {
        let predicates = model.predicates
        let warnings = model.warnings
        if !warnings.isEmpty || model.saveError != nil {
            Section {
                ForEach(warnings, id: \.self) { warning in
                    SmartRuleWarningRow(text: SmartRuleText.warning(warning, predicates: predicates), isBlocking: warning.isBlocking)
                }
                if let error = model.saveError {
                    SmartRuleWarningRow(text: error, isBlocking: true)
                }
            } header: {
                Text("提示")
            } footer: {
                if let reason = model.saveBlockReason, model.hasBlockingWarnings {
                    Text(reason)
                }
            }
            .themedListRowBackground()
        }
    }

    // MARK: 预览

    private var previewSection: some View {
        Section {
            if let evaluation = model.evaluation {
                VStack(alignment: .leading, spacing: 4) {
                    Text(SmartRuleText.counts(evaluation))
                        .themedFont(.headline)
                        .foregroundStyle(theme.colors.textPrimary)
                    if model.isEvaluating || !model.isPreviewCurrent {
                        Text("正在更新预览…")
                            .themedFont(.caption)
                            .foregroundStyle(theme.colors.textSecondary)
                    }
                }
                .accessibilityElement(children: .combine)
                ForEach(model.unknownBreakdown()) { item in
                    Text("“\(item.condition)”：\(item.count) 首\(item.reason)")
                        .themedFont(.footnote)
                        .foregroundStyle(theme.colors.textSecondary)
                }
                let samples = model.sampleItems(limit: Self.sampleLimit)
                ForEach(samples.indices, id: \.self) { index in
                    TrackRow(tracks: samples, index: index, detail: .artist)
                }
            } else {
                SmartRuleLibraryStatusView(provider: environment.librarySnapshot) {
                    Task { await loadLibrary(refresh: true) }
                }
            }
            if let library = model.library {
                SmartRuleLibraryFooterRow(library: library, isLoading: environment.librarySnapshot.isLoading) {
                    Task { await loadLibrary(refresh: true) }
                }
            }
        } header: {
            Text("预览")
        } footer: {
            if let evaluation = model.evaluation, evaluation.matchedCount > Self.sampleLimit {
                Text("只显示前 \(Self.sampleLimit) 首命中的歌曲。")
            }
        }
        .themedListRowBackground()
    }

    @ViewBuilder
    private var unknownSection: some View {
        if let evaluation = model.evaluation, evaluation.unknownCount > 0 {
            Section {
                SmartRuleUnknownList(entries: model.unknownEntries(limit: Self.sampleLimit))
                if evaluation.unknownCount > Self.sampleLimit {
                    Text("另有 \(evaluation.unknownCount - Self.sampleLimit) 首无法判定")
                        .themedFont(.footnote)
                        .foregroundStyle(theme.colors.textSecondary)
                }
            } header: {
                Text("无法判定（\(evaluation.unknownCount) 首）")
            } footer: {
                Text("这些歌曲缺少条件需要的数据，既不算命中也不算不匹配，不会写入歌单。")
            }
            .themedListRowBackground()
        }
    }

    // MARK: 操作

    private func loadLibrary(refresh: Bool) async {
        let provider = environment.librarySnapshot
        let repository = environment.repository
        let snapshot = refresh ? await provider.refresh(from: repository) : await provider.load(from: repository)
        if let snapshot {
            await model.setLibrary(snapshot)
        }
    }

    private func save() {
        guard let rule = model.save(to: environment.smartRules) else { return }
        onSave(rule)
        dismiss()
    }
}

// MARK: - 条件行

private struct SmartRuleConditionEditor: View {
    @Binding var condition: SmartRuleCondition
    let number: Int
    let genres: [String]
    let calendar: Calendar
    let onDelete: () -> Void

    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("条件 \(number) · \(SmartRuleText.fieldName(condition.field))")
                    .themedFont(.subheadline, weight: .semibold)
                    .foregroundStyle(theme.colors.textPrimary)
                Spacer()
                Button(role: .destructive, action: onDelete) {
                    Image(systemName: "minus.circle.fill")
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .foregroundStyle(theme.colors.danger)
                .accessibilityLabel(Text("删除条件 \(number)"))
            }
            fields
            if let hint {
                Text(hint)
                    .themedFont(.footnote)
                    .foregroundStyle(theme.colors.danger)
            }
        }
        .padding(.vertical, 2)
    }

    private var hint: String? {
        let predicate = condition.predicate(calendar: calendar)
        return predicate.isValid ? nil : SmartRuleText.invalidHint(for: predicate)
    }

    @ViewBuilder
    private var fields: some View {
        switch condition.field {
        case .genre, .artist:
            Picker(selection: $condition.textOperator) {
                ForEach(RuleTextOperator.allCases, id: \.self) { op in
                    Text(SmartRuleText.operatorName(op)).tag(op)
                }
            } label: {
                Text("比较方式")
            }
            .pickerStyle(.segmented)
            HStack(spacing: 8) {
                TextField(text: $condition.text, prompt: Text(condition.field == .genre ? "流派名称" : "艺人名称")) {
                    Text(condition.field == .genre ? "流派" : "艺人")
                }
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .textFieldStyle(.roundedBorder)
                if condition.field == .genre, !genres.isEmpty {
                    Menu {
                        ForEach(genres, id: \.self) { genre in
                            Button(genre) { condition.text = genre }
                        }
                    } label: {
                        Image(systemName: "list.bullet.circle")
                            .imageScale(.large)
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .accessibilityLabel(Text("从资料库的流派中选择"))
                }
            }
        case .addedDate:
            Picker(selection: $condition.dateOperator) {
                ForEach(SmartRuleCondition.DateOperator.allCases) { op in
                    Text(SmartRuleText.operatorName(op)).tag(op)
                }
            } label: {
                Text("加入时间")
            }
            if condition.dateOperator.usesDays {
                SmartRuleNumberField(title: "天数", value: $condition.days, range: 1...36_500, unit: "天")
            } else {
                DatePicker(selection: $condition.day, displayedComponents: .date) {
                    Text("日期")
                }
            }
        case .lastPlayed:
            Picker(selection: $condition.playedOperator) {
                ForEach(SmartRuleCondition.PlayedOperator.allCases) { op in
                    Text(SmartRuleText.operatorName(op)).tag(op)
                }
            } label: {
                Text("最近播放")
            }
            SmartRuleNumberField(title: "天数", value: $condition.days, range: 1...36_500, unit: "天")
        case .playCount:
            Picker(selection: $condition.comparison) {
                ForEach(RuleComparison.allCases, id: \.self) { comparison in
                    Text(verbatim: comparison.symbol).tag(comparison)
                }
            } label: {
                Text("比较方式")
            }
            .pickerStyle(.segmented)
            SmartRuleNumberField(title: "次数", value: $condition.threshold, range: 0...1_000_000, unit: "次")
        case .listeningWeather:
            Picker(selection: $condition.scene) {
                ForEach(WeatherScene.allCases, id: \.self) { scene in
                    Text(verbatim: scene.displayName).tag(scene)
                }
            } label: {
                Text("情境")
            }
            SmartRuleNumberField(
                title: "不少于", value: $condition.scenePlays, range: SmartRuleCondition.scenePlaysRange, unit: "次"
            )
            Text(SmartRuleText.listeningWeatherNote)
                .themedFont(.footnote)
                .foregroundStyle(theme.colors.textSecondary)
        case .unsupported:
            Text("这个条件来自更新版本的 MusicMate，当前版本无法识别。")
                .themedFont(.footnote)
                .foregroundStyle(theme.colors.textSecondary)
        }
    }
}

/// 数字输入（天数、次数）：可直接输入，也可用步进器调整。
private struct SmartRuleNumberField: View {
    let title: LocalizedStringKey
    @Binding var value: Int
    let range: ClosedRange<Int>
    let unit: LocalizedStringKey

    var body: some View {
        Stepper(value: $value, in: range) {
            HStack(spacing: 6) {
                Text(title)
                TextField(value: $value, format: .number) {
                    Text(title)
                }
                .keyboardType(.numberPad)
                .multilineTextAlignment(.trailing)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 100)
                Text(unit)
            }
        }
    }
}

// MARK: - 共用的预览部件

struct SmartRuleWarningRow: View {
    let text: String
    let isBlocking: Bool
    @Environment(\.theme) private var theme

    var body: some View {
        Label {
            Text(text)
                .themedFont(.footnote)
                .foregroundStyle(isBlocking ? theme.colors.danger : theme.colors.textPrimary)
        } icon: {
            Image(systemName: isBlocking ? "exclamationmark.octagon.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(isBlocking ? theme.colors.danger : theme.colors.accent)
        }
    }
}

/// 资料库快照还没有可用结果时：读取进度（可取消）、失败（重试）、计算中。
struct SmartRuleLibraryStatusView: View {
    let provider: LibrarySnapshotProvider
    let reload: () -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        switch provider.phase {
        case let .loading(count):
            HStack(spacing: 12) {
                ProgressView()
                Text("正在读取资料库… 已读取 \(count) 首")
                    .themedFont(.subheadline)
                Spacer()
                Button("取消") { provider.cancel() }
                    .buttonStyle(.borderless)
                    .frame(minHeight: 44)
            }
        case let .failed(error):
            VStack(alignment: .leading, spacing: 8) {
                Text(error.errorDescription ?? String(localized: "读取资料库失败。"))
                    .themedFont(.subheadline)
                    .foregroundStyle(theme.colors.danger)
                Button("重试", action: reload)
                    .buttonStyle(.borderless)
                    .frame(minHeight: 44)
            }
        case .loaded:
            HStack(spacing: 12) {
                ProgressView()
                Text("正在计算…").themedFont(.subheadline)
            }
        case .idle:
            HStack {
                Text("尚未读取资料库").themedFont(.subheadline)
                Spacer()
                Button("读取资料库", action: reload)
                    .buttonStyle(.borderless)
                    .frame(minHeight: 44)
            }
        }
    }
}

/// 快照时间与"刷新"。
struct SmartRuleLibraryFooterRow: View {
    let library: LibrarySnapshot
    let isLoading: Bool
    let refresh: () -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: 8) {
            Text(note)
                .themedFont(.caption)
                .foregroundStyle(theme.colors.textSecondary)
            Spacer(minLength: 8)
            if isLoading {
                ProgressView().controlSize(.small)
            } else {
                Button(action: refresh) {
                    Label("刷新资料库", systemImage: "arrow.clockwise")
                        .labelStyle(.iconOnly)
                        .frame(minWidth: 44, minHeight: 44)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(Text("刷新资料库"))
            }
        }
    }

    private var note: String {
        let time = library.loadedAt.formatted(date: .omitted, time: .shortened)
        return library.isTruncated
            ? String(localized: "资料库读取于 \(time)；歌曲较多，只计算前 \(library.items.count) 首。")
            : String(localized: "资料库读取于 \(time)，共 \(library.items.count) 首。")
    }
}

/// "未知"歌曲：可播放的行，行尾注明无法判定的条件（如"播放次数未知"）。
struct SmartRuleUnknownList: View {
    let entries: [SmartRuleUnknownEntry]
    @Environment(\.theme) private var theme

    var body: some View {
        let items = entries.compactMap(\.item)
        ForEach(entries) { entry in
            if let item = entry.item, let index = items.firstIndex(of: item) {
                TrackRow(tracks: items, index: index, detail: .artist) {
                    reason(entry.reasonText)
                }
            } else {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.track.title).themedFont(.body).lineLimit(1)
                        Text(entry.track.artistName)
                            .themedFont(.caption)
                            .foregroundStyle(theme.colors.textSecondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    reason(entry.reasonText)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func reason(_ text: String) -> some View {
        Text(text)
            .themedFont(.caption)
            .foregroundStyle(theme.colors.textSecondary)
            .multilineTextAlignment(.trailing)
    }
}
