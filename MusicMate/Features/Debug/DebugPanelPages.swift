#if DEBUG_PANEL
import CoreTransferable
import MusicMateCore
import SwiftUI
import UniformTypeIdentifiers

// MARK: - 主题 Token 与可读性报告

/// 当前主题：ID、全部颜色 Token（hex，按当前外观解析）与 `ThemeValidator.checkReadability` 报告。
struct DebugThemeReportView: View {
    @Environment(ThemeStore.self) private var themes
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.theme) private var theme

    var body: some View {
        let active = themes.activeTheme
        let resolved = themes.resolvedTokens(systemIsDark: colorScheme == .dark)
        let report = ThemeValidator.checkReadability(active.manifest)
        List {
            Section {
                SettingsValueRow(verbatim: "ID", value: active.id)
                SettingsValueRow("名称", value: active.displayName)
                SettingsValueRow("来源", value: "\(active.origin)")
                SettingsValueRow("外观", value: resolved.mode.rawValue + (resolved.usedModeFallback ? "（回退）" : ""))
                SettingsValueRow("布局模板", value: resolved.layoutId.rawValue)
            } header: {
                Text("当前主题")
            }
            Section {
                ForEach(ThemeColorRole.allCases, id: \.self) { role in
                    let color = resolved.colors[role]
                    HStack(spacing: 12) {
                        RoundedRectangle(cornerRadius: 4)
                            .fill(DebugFormat.color(hex: color.hexString) ?? .clear)
                            .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(.secondary, lineWidth: 0.5) }
                            .frame(width: 22, height: 22)
                        Text(verbatim: role.rawValue)
                            .themedFont(.body)
                        Spacer()
                        Text(verbatim: color.hexString)
                            .font(.system(.footnote, design: .monospaced))
                            .foregroundStyle(theme.colors.textSecondary)
                            .textSelection(.enabled)
                    }
                    .themedListRowBackground()
                }
            } header: {
                Text(verbatim: "颜色 Token（\(resolved.mode.rawValue)）")
            }
            Section {
                SettingsValueRow("结论", value: readabilitySummary(report))
                ForEach(Array(report.fallbacks.enumerated()), id: \.offset) { _, fallback in
                    Text(verbatim: DebugFormat.fallback(fallback))
                        .themedFont(.footnote)
                        .themedListRowBackground()
                }
                ForEach(Array(report.warnings.enumerated()), id: \.offset) { _, warning in
                    Text(verbatim: warning.description)
                        .themedFont(.footnote)
                        .foregroundStyle(theme.colors.textSecondary)
                        .themedListRowBackground()
                }
            } header: {
                Text("ThemeValidator 可读性报告")
            }
        }
        .scrollContentBackground(.hidden)
        .themedBackground()
        .navigationTitle(Text("主题 Token"))
    }

    private func readabilitySummary(_ report: ReadabilityReport) -> String {
        if report.isFullyReadable {
            return report.warnings.isEmpty ? "全部达标" : "全部达标，\(report.warnings.count) 条警告"
        }
        let state = report.hasUnresolvedContrast ? "有未解决的对比度问题" : "已自动回退"
        return "\(report.fallbacks.count) 处回退（\(state)）"
    }
}

// MARK: - API 能力矩阵

/// API 能力矩阵（M0 / FR-LIB-03）：运行歌单写入探测，显示结果表与同步分支结论，可导出报告。
struct PlaylistCapabilityView: View {
    let model: DebugPanelModel
    @Environment(\.theme) private var theme
    @State private var isConfirming = false

    var body: some View {
        List {
            Section {
                Button {
                    isConfirming = true
                } label: {
                    Label(model.isProbing ? "正在探测…" : "运行探测", systemImage: "play.circle")
                        .themedFont(.body)
                }
                .disabled(model.isProbing)
                .themedListRowBackground()
            } footer: {
                Text("依次测试：创建歌单（带 1 首资料库歌曲）、add(_:to:) 追加、edit(_:items:) 是替换还是追加、反序 items 能否重排、edit 改名 / 描述；每步写入后读回歌单判断。需要在登录了 Apple Music 的真机上运行。")
                    .themedFont(.footnote)
                    .foregroundStyle(theme.colors.textSecondary)
            }
            if let report = model.capabilityReport {
                conclusionSection(report)
                resultsSection(report)
                Section {
                    ShareLink(
                        item: DebugTextExport(text: report.exportText),
                        preview: SharePreview("MusicMate 能力矩阵报告")
                    ) {
                        Label("导出报告", systemImage: "square.and.arrow.up")
                            .themedFont(.body)
                    }
                    .themedListRowBackground()
                }
            } else if !model.isProbing {
                Section {
                    Text("还没有运行过。")
                        .themedFont(.body)
                        .foregroundStyle(theme.colors.textSecondary)
                        .themedListRowBackground()
                }
            }
        }
        .scrollContentBackground(.hidden)
        .themedBackground()
        .navigationTitle(Text("API 能力矩阵"))
        .onAppear {
            if model.capabilityReport == nil { model.loadSavedCapabilityReport() }
        }
        .confirmationDialog("运行 API 能力矩阵探测？", isPresented: $isConfirming, titleVisibility: .visible) {
            Button("继续探测") {
                Task { await model.runCapabilityProbe() }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将在你的资料库创建一个测试歌单，App 无法删除它，需要在“音乐”App 里手动删除。")
        }
    }

    private func conclusionSection(_ report: PlaylistCapabilityReport) -> some View {
        Section {
            SettingsValueRow("结论", value: report.recommendation.title)
            SettingsValueRow(verbatim: "edit(_:items:)", value: report.editItemsBehavior?.title ?? "未测出")
            SettingsValueRow("时间", value: PlaylistCapabilityReport.timestamp(report.date))
            SettingsValueRow("环境", value: report.context)
            if let name = report.playlistName {
                SettingsValueRow("测试歌单", value: name)
            }
            if let reason = report.failureReason {
                Text(verbatim: reason)
                    .themedFont(.footnote)
                    .foregroundStyle(.red)
                    .themedListRowBackground()
            }
        } header: {
            Text("结论")
        } footer: {
            if report.playlistName != nil {
                Text("App 无法删除测试歌单，请在“音乐”App 里手动删除。")
                    .themedFont(.footnote)
                    .foregroundStyle(theme.colors.textSecondary)
            }
        }
    }

    private func resultsSection(_ report: PlaylistCapabilityReport) -> some View {
        Section {
            ForEach(report.results) { result in
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(verbatim: result.step.title)
                            .themedFont(.body)
                        Spacer()
                        Label(result.outcome.title, systemImage: DebugFormat.symbol(for: result.outcome))
                            .themedFont(.footnote)
                            .foregroundStyle(DebugFormat.tint(for: result.outcome))
                    }
                    Text(verbatim: result.note)
                        .themedFont(.footnote)
                        .foregroundStyle(theme.colors.textSecondary)
                    if let error = result.error {
                        Text(verbatim: error)
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.red)
                            .textSelection(.enabled)
                    }
                }
                .padding(.vertical, 2)
                .themedListRowBackground()
            }
        } header: {
            Text("操作 / 结果 / 说明")
        }
    }
}

// MARK: - 日志

/// 最近日志：新的在前，按最低级别 / 分类筛选，导出当前筛选结果。
struct DebugLogView: View {
    let log: AppLog
    @Environment(\.theme) private var theme
    @State private var entries: [AppLog.Entry] = []
    @State private var minimumLevel: AppLog.Level?
    @State private var category: AppLog.Category?

    var body: some View {
        let visible = DebugLogFilter.apply(entries, minimumLevel: minimumLevel, category: category)
        List {
            Section {
                Picker(selection: $minimumLevel) {
                    Text("全部").tag(AppLog.Level?.none)
                    ForEach(AppLog.Level.allCases, id: \.self) { level in
                        Text(verbatim: level.rawValue).tag(Optional(level))
                    }
                } label: {
                    Text("最低级别").themedFont(.body)
                }
                .themedListRowBackground()
                Picker(selection: $category) {
                    Text("全部").tag(AppLog.Category?.none)
                    ForEach(AppLog.Category.allCases, id: \.self) { category in
                        Text(verbatim: category.rawValue).tag(Optional(category))
                    }
                } label: {
                    Text("分类").themedFont(.body)
                }
                .themedListRowBackground()
                ShareLink(
                    item: DebugTextExport(text: DebugLogFilter.exportText(visible)),
                    preview: SharePreview("MusicMate 调试日志")
                ) {
                    Label("导出当前筛选的 \(visible.count) 条", systemImage: "square.and.arrow.up")
                        .themedFont(.body)
                }
                .themedListRowBackground()
            } footer: {
                Text("新的在前，最多显示 \(DebugLogFilter.displayLimit) 条，下拉刷新。日志只记事件类型、状态与错误码。")
                    .themedFont(.footnote)
                    .foregroundStyle(theme.colors.textSecondary)
            }
            Section {
                if visible.isEmpty {
                    Text("没有符合条件的日志")
                        .themedFont(.body)
                        .foregroundStyle(theme.colors.textSecondary)
                        .themedListRowBackground()
                }
                ForEach(Array(visible.enumerated()), id: \.offset) { _, entry in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: "\(DebugLogFilter.time(entry.date)) [\(entry.level.rawValue)] [\(entry.category.rawValue)]")
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(entry.level == .error ? AnyShapeStyle(Color.red) : AnyShapeStyle(theme.colors.textSecondary))
                        Text(verbatim: entry.message)
                            .font(.system(.footnote, design: .monospaced))
                            .textSelection(.enabled)
                    }
                    .themedListRowBackground()
                }
            }
        }
        .scrollContentBackground(.hidden)
        .themedBackground()
        .navigationTitle(Text("日志"))
        .refreshable { entries = log.entries() }
        .onAppear { entries = log.entries() }
    }
}

// MARK: - 导出

/// 调试面板导出的纯文本（能力矩阵报告、日志）。
nonisolated struct DebugTextExport: Transferable, Sendable {
    let text: String

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .utf8PlainText) { export in
            Data(export.text.utf8)
        }
        .suggestedFileName("MusicMate-Debug.txt")
    }
}
#endif
