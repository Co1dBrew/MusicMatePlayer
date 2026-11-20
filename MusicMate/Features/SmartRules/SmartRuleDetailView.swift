import MusicMateCore
import SwiftUI

/// 动态规则视图：每次打开按当前资料库重新计算；播放全部 / 随机；"同步到 Apple Music 歌单"（准备 → 确认 → 执行 → 结果）。
/// 不带 NavigationStack，由规则列表推入。
struct SmartRuleDetailView: View {
    let rule: SmartRule

    @Environment(AppEnvironment.self) private var environment
    @Environment(PlayerCoordinator.self) private var player
    @Environment(AppRouter.self) private var router
    @Environment(\.theme) private var theme
    @State private var model: SmartRuleDetailModel?
    @State private var isEditing = false

    /// "未知"列表最多显示的条数。
    private static let unknownLimit = 50

    var body: some View {
        Group {
            if let model {
                if model.isMissing {
                    ContentUnavailableView("这条规则已被删除", systemImage: "trash")
                } else {
                    content(model)
                }
            } else {
                ProgressView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .themedBackground()
        .navigationTitle(Text(model?.rule.title ?? rule.title))
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("编辑") { isEditing = true }
                    .disabled(model == nil || model?.isMissing == true)
            }
        }
        // 竖向栏时竖条里的导航栏按钮：返回、编辑（F5，主界面的听歌识曲按钮据此避开）。
        .sideBarToolbarItems(2)
        .sheet(isPresented: $isEditing) {
            if let model {
                SmartRuleEditorView(rule: model.rule) { _ in
                    model.reloadRule()
                    Task { await evaluate(refresh: false) }
                }
            }
        }
        .task {
            if model == nil {
                model = SmartRuleDetailModel(
                    rule: rule,
                    store: environment.smartRules,
                    sync: environment.smartSync,
                    listening: SmartRuleListeningSource(recorder: environment.listening)
                )
            }
            await evaluate(refresh: false)
        }
    }

    private func content(_ model: SmartRuleDetailModel) -> some View {
        List {
            summarySection(model)
            if let evaluation = model.evaluation {
                let degradations = evaluation.warnings.filter { !$0.isBlocking }
                if !degradations.isEmpty {
                    Section {
                        ForEach(degradations, id: \.self) { warning in
                            SmartRuleWarningRow(
                                text: SmartRuleText.warning(warning, predicates: model.rule.predicates),
                                isBlocking: false
                            )
                        }
                    } header: {
                        Text("提示")
                    }
                    .themedListRowBackground()
                }
                Section {
                    if model.matchedItems.isEmpty {
                        Text("当前没有命中的歌曲。")
                            .themedFont(.subheadline)
                            .foregroundStyle(theme.colors.textSecondary)
                    }
                    ForEach(model.matchedItems.indices, id: \.self) { index in
                        TrackRow(tracks: model.matchedItems, index: index, detail: .artist)
                    }
                } header: {
                    Text("命中（\(evaluation.matchedCount) 首）")
                }
                .themedListRowBackground()
                if evaluation.unknownCount > 0 {
                    Section {
                        SmartRuleUnknownList(entries: model.unknownEntries(limit: Self.unknownLimit))
                        if evaluation.unknownCount > Self.unknownLimit {
                            Text("另有 \(evaluation.unknownCount - Self.unknownLimit) 首无法判定")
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
        }
        .scrollContentBackground(.hidden)
        .refreshable { await evaluate(refresh: true) }
        .sheet(isPresented: Binding(get: { model.syncFlow.isPresented }, set: { if !$0 { model.syncFlow.dismiss() } })) {
            SmartRuleSyncSheet(flow: model.syncFlow)
        }
    }

    private func summarySection(_ model: SmartRuleDetailModel) -> some View {
        Section {
            Text(SmartRuleText.summary(of: model.rule.predicates))
                .themedFont(.subheadline)
                .foregroundStyle(theme.colors.textSecondary)
            if let evaluation = model.evaluation {
                Text(SmartRuleText.counts(evaluation))
                    .themedFont(.headline)
                    .foregroundStyle(theme.colors.textPrimary)
            } else {
                SmartRuleLibraryStatusView(provider: environment.librarySnapshot) {
                    Task { await evaluate(refresh: true) }
                }
            }
            if let library = model.library {
                SmartRuleLibraryFooterRow(library: library, isLoading: environment.librarySnapshot.isLoading) {
                    Task { await evaluate(refresh: true) }
                }
            }
            HStack(spacing: 12) {
                Button {
                    play(model.matchedItems, shuffled: false)
                } label: {
                    Label("播放全部", systemImage: "play.fill").frame(maxWidth: .infinity)
                }
                Button {
                    play(model.matchedItems, shuffled: true)
                } label: {
                    Label("随机播放", systemImage: "shuffle").frame(maxWidth: .infinity)
                }
            }
            .buttonStyle(.themedPrimary)
            .disabled(model.matchedItems.isEmpty)
            Button {
                model.beginSync()
            } label: {
                Label("同步到 Apple Music 歌单", systemImage: "square.and.arrow.down.on.square")
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            }
            .buttonStyle(.borderless)
            .disabled(model.evaluation == nil || environment.smartSync.isSyncing(ruleID: model.rule.id))
            Text(syncStatusText(model))
                .themedFont(.caption)
                .foregroundStyle(theme.colors.textSecondary)
        } footer: {
            Text(SmartSyncText.staticPlaylistNote)
        }
        .themedListRowBackground()
    }

    private func syncStatusText(_ model: SmartRuleDetailModel) -> String {
        guard let status = model.syncStatus else {
            return String(localized: "尚未同步。同步会在你的资料库中新建一个歌单。")
        }
        let time = status.lastSyncAt.formatted(date: .abbreviated, time: .shortened)
        return status.isPartial
            ? String(localized: "上次同步到“\(status.playlistName)”未完成（\(time)），再次同步会补写剩下的歌曲。")
            : String(localized: "已同步到“\(status.playlistName)”（\(time)）。")
    }

    private func play(_ tracks: [TrackItem], shuffled: Bool) {
        Task { await TrackListPlayback.play(tracks, shuffled: shuffled, player: player, router: router) }
    }

    private func evaluate(refresh: Bool) async {
        guard let model else { return }
        let provider = environment.librarySnapshot
        let repository = environment.repository
        let snapshot = refresh ? await provider.refresh(from: repository) : await provider.load(from: repository)
        if let snapshot {
            await model.evaluate(with: snapshot)
        }
    }
}

// MARK: - 同步面板

/// 同步面板：确认（影响范围、分支说明、另存为新歌单、二次确认）→ 写入中 → 结果（每批明细、失败原因、重试 / 去设置）；
/// 不需要写入时给出说明（已是最新 / 没有命中 / 规则需修改）。
struct SmartRuleSyncSheet: View {
    @Bindable var flow: SmartRuleSyncFlow
    @Environment(\.theme) private var theme
    @Environment(\.openURL) private var openURL

    var body: some View {
        NavigationStack {
            List {
                stageContent
            }
            .scrollContentBackground(.hidden)
            .themedBackground()
            .navigationTitle(Text("同步到 Apple Music 歌单"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(flow.result == nil ? "取消" : "完成") { flow.dismiss() }
                        .disabled(flow.isSyncing)
                }
            }
            .alert(Text("确认同步？"), isPresented: $flow.isAwaitingFinalConfirmation) {
                Button("同步") { Task { await flow.confirm() } }
                Button("取消", role: .cancel) {}
            } message: {
                Text(flow.preparation.map { SmartSyncText.confirmationMessage($0, playlistName: flow.playlistName) } ?? "")
            }
        }
        .interactiveDismissDisabled(flow.isSyncing)
    }

    @ViewBuilder
    private var stageContent: some View {
        switch flow.stage {
        case .idle:
            EmptyView()
        case let .reviewing(preparation):
            review(preparation)
        case let .notice(preparation):
            Section {
                Text(SmartSyncText.noticeMessage(preparation))
                    .themedFont(.body)
                if flow.offersSaveAsNew {
                    saveAsNewButton
                }
            } header: {
                Text(SmartSyncText.title(preparation))
            }
            .themedListRowBackground()
        case let .syncing(preparation):
            Section {
                HStack(spacing: 12) {
                    ProgressView()
                    Text("正在写入资料库，请保持 App 打开…").themedFont(.body)
                }
            } header: {
                Text(SmartSyncText.title(preparation))
            }
            .themedListRowBackground()
        case let .finished(result):
            finished(result)
        }
    }

    @ViewBuilder
    private func review(_ preparation: SyncPreparation) -> some View {
        Section {
            if case .createPlaylist = preparation.kind {
                TextField(text: $flow.playlistName, prompt: Text("歌单名称")) {
                    Text("歌单名称")
                }
                .themedFont(.body)
            }
            Text(SmartSyncText.impact(preparation.impact))
                .themedFont(.headline)
                .foregroundStyle(theme.colors.textPrimary)
            if preparation.unknownCount > 0 {
                Text("另有 \(preparation.unknownCount) 首无法判定的歌曲不会写入。")
                    .themedFont(.footnote)
                    .foregroundStyle(theme.colors.textSecondary)
            }
        } header: {
            Text(SmartSyncText.title(preparation))
        }
        .themedListRowBackground()
        Section {
            Text(preparation.mode.branchExplanation)
                .themedFont(.footnote)
            Text(SmartSyncText.staticPlaylistNote)
                .themedFont(.footnote)
                .foregroundStyle(theme.colors.textSecondary)
        } header: {
            Text("同步方式：\(preparation.mode.branchTitle)")
        }
        .themedListRowBackground()
        Section {
            Button {
                flow.requestConfirmation()
            } label: {
                Text("同步").frame(maxWidth: .infinity)
            }
            .buttonStyle(.themedPrimary)
            if flow.offersSaveAsNew {
                saveAsNewButton
            }
        } footer: {
            if flow.offersSaveAsNew {
                Text("另存为新歌单：新建一个只含当前命中歌曲的歌单，之后同步到新歌单；原歌单留在资料库。")
            }
        }
        .themedListRowBackground()
    }

    private var saveAsNewButton: some View {
        Button {
            flow.beginSaveAsNew()
        } label: {
            Label("另存为新歌单", systemImage: "plus.rectangle.on.rectangle")
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        }
        .buttonStyle(.borderless)
    }

    @ViewBuilder
    private func finished(_ result: SmartSyncResult) -> some View {
        Section {
            Text(result.summary)
                .themedFont(.body)
                .foregroundStyle(result.status == .failed ? theme.colors.danger : theme.colors.textPrimary)
        } header: {
            Text(SmartSyncText.resultTitle(result))
        }
        .themedListRowBackground()
        if !result.batches.isEmpty {
            Section {
                ForEach(result.batches) { batch in
                    Label {
                        Text(SmartSyncText.batchLine(batch)).themedFont(.footnote)
                    } icon: {
                        batchIcon(batch.status)
                    }
                }
            } header: {
                Text("每批结果")
            }
            .themedListRowBackground()
        }
        if result.canRetry || flow.offersSettings {
            Section {
                if result.canRetry {
                    Button {
                        Task { await flow.retry() }
                    } label: {
                        Label("重试", systemImage: "arrow.clockwise")
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    }
                    .buttonStyle(.borderless)
                }
                if flow.offersSettings {
                    Button {
                        openURL.openAppSettings()
                    } label: {
                        Label("去设置", systemImage: "gear")
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    }
                    .buttonStyle(.borderless)
                }
            } footer: {
                if result.canRetry {
                    Text("重试只补写还没写入的歌曲，不会重复添加。")
                }
            }
            .themedListRowBackground()
        }
    }

    @ViewBuilder
    private func batchIcon(_ status: PlaylistWriteBatch.Status) -> some View {
        switch status {
        case .succeeded:
            Image(systemName: "checkmark.circle.fill").foregroundStyle(theme.colors.accent)
        case .failed:
            Image(systemName: "xmark.octagon.fill").foregroundStyle(theme.colors.danger)
        case .notAttempted:
            Image(systemName: "circle.dashed").foregroundStyle(theme.colors.textSecondary)
        }
    }
}
