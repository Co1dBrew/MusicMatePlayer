import MusicMateCore
import SwiftUI

/// 资料库页的"智能歌单"入口门控：规则式歌单是 Pro 功能（`ProFeature.smartRules`）。
enum SmartRulesEntry {
    static func isLocked(_ entitlements: EntitlementStore) -> Bool {
        !entitlements.isUnlocked(.smartRules)
    }
}

/// 资料库页工具栏里的"智能歌单"入口：未解锁时点按弹出购买页（`ProLockedButton`）。
struct SmartRulesEntryButton: View {
    @Binding var isShowingRules: Bool

    var body: some View {
        ProLockedButton(.smartRules) {
            isShowingRules = true
        } label: {
            Label("智能歌单", systemImage: "wand.and.stars")
                .labelStyle(.titleAndIcon)
        }
    }
}

/// 打开编辑器的请求：修改已保存的规则，或新建（可带预填模板）。
struct SmartRuleEditorRequest: Identifiable {
    let id = UUID()
    var rule: SmartRule?
    var template: SmartRule?
}

/// 已保存的智能歌单规则：标题、条件摘要、上次计算时间、同步状态；新建、删除（确认后同时清除同步记录）。
/// 不带 NavigationStack，由资料库页推入。
struct SmartRuleListView: View {
    /// 截图钩子：打开后直接弹出示例规则的编辑器（`-MMDemoScreen smartRuleEditor`）。
    var presentsSampleEditor = false

    @Environment(AppEnvironment.self) private var environment
    @Environment(\.theme) private var theme
    @State private var model: SmartRuleListModel?
    @State private var editor: SmartRuleEditorRequest?
    @State private var pendingDeletion: SmartRule?
    @State private var didPresentSample = false

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .themedBackground()
            .navigationTitle(Text("智能歌单"))
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        editor = SmartRuleEditorRequest()
                    } label: {
                        Label("新建规则", systemImage: "plus")
                    }
                }
            }
            // 竖向栏时竖条里的导航栏按钮：返回、新建规则（F5，主界面的听歌识曲按钮据此避开）。
            .sideBarToolbarItems(2)
            .sheet(item: $editor) { request in
                SmartRuleEditorView(rule: request.rule, template: request.template) { _ in
                    model?.reload()
                }
            }
            .alert(
                Text("删除规则“\(pendingDeletion?.title ?? "")”？"),
                isPresented: Binding(get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } }),
                presenting: pendingDeletion
            ) { rule in
                Button("删除", role: .destructive) { _ = model?.delete(rule) }
                Button("取消", role: .cancel) {}
            } message: { _ in
                Text("规则保存在本机（开启 iCloud 同步时存到你自己的 iCloud），删除后它的同步记录一并清除。已同步的 Apple Music 歌单会留在资料库，如需删除请在“音乐”App 中操作。")
            }
            .alert(
                Text("无法删除"),
                isPresented: Binding(get: { model?.errorMessage != nil }, set: { if !$0 { model?.errorMessage = nil } })
            ) {
                Button("好", role: .cancel) {}
            } message: {
                Text(model?.errorMessage ?? "")
            }
            .task {
                if model == nil {
                    model = SmartRuleListModel(store: environment.smartRules, sync: environment.smartSync)
                }
                model?.reload()
                #if DEBUG_PANEL
                if presentsSampleEditor, !didPresentSample {
                    didPresentSample = true
                    editor = SmartRuleEditorRequest(template: .demoSample)
                }
                #endif
            }
    }

    @ViewBuilder
    private var content: some View {
        if let model {
            if model.rules.isEmpty {
                ContentUnavailableView {
                    Label("还没有智能歌单", systemImage: "wand.and.stars")
                } description: {
                    Text("按条件自动挑选资料库里的歌曲，例如“最近 90 天没听、播放次数超过 5 次”。")
                } actions: {
                    Button("新建规则") { editor = SmartRuleEditorRequest() }
                        .buttonStyle(.themedPrimary)
                }
            } else {
                List {
                    Section {
                        ForEach(model.rules) { rule in
                            NavigationLink {
                                SmartRuleDetailView(rule: rule)
                                    .extendsToDockedPlayer()
                            } label: {
                                SmartRuleRow(rule: rule, status: model.statuses[rule.id])
                            }
                            .swipeActions {
                                Button {
                                    pendingDeletion = rule
                                } label: {
                                    Label("删除", systemImage: "trash")
                                }
                                .tint(theme.colors.danger)
                            }
                            .contextMenu {
                                Button(role: .destructive) {
                                    pendingDeletion = rule
                                } label: {
                                    Label("删除规则", systemImage: "trash")
                                }
                            }
                        }
                    } footer: {
                        Text(SmartSyncText.staticPlaylistNote)
                    }
                    .themedListRowBackground()
                }
                .scrollContentBackground(.hidden)
            }
        } else {
            ProgressView()
        }
    }
}

private struct SmartRuleRow: View {
    let rule: SmartRule
    let status: SmartRuleListModel.SyncStatus?
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(rule.title.isEmpty ? String(localized: "未命名规则") : rule.title)
                .themedFont(.headline)
                .foregroundStyle(theme.colors.textPrimary)
            Text(SmartRuleText.summary(of: rule.predicates))
                .themedFont(.subheadline)
                .foregroundStyle(theme.colors.textSecondary)
                .lineLimit(2)
            Text(evaluatedText)
                .themedFont(.caption)
                .foregroundStyle(theme.colors.textSecondary)
            Label {
                Text(syncText)
            } icon: {
                Image(systemName: status == nil ? "music.note.list" : "checkmark.circle")
            }
            .themedFont(.caption)
            .foregroundStyle(theme.colors.textSecondary)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    private var evaluatedText: String {
        guard let date = rule.lastEvaluatedAt else { return String(localized: "尚未计算") }
        return String(localized: "上次计算：\(date.formatted(date: .abbreviated, time: .shortened))")
    }

    private var syncText: String {
        guard let status else { return String(localized: "未同步到 Apple Music 歌单") }
        let time = status.lastSyncAt.formatted(date: .abbreviated, time: .shortened)
        return status.isPartial
            ? String(localized: "同步到“\(status.playlistName)”未完成 · \(time)")
            : String(localized: "已同步到“\(status.playlistName)” · \(time)")
    }
}
