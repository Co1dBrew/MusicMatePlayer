import MusicMateCore
import SwiftUI
import UniformTypeIdentifiers

extension View {
    /// 主题包导入面板：`ThemeImportCoordinator.phase != .idle` 时以 sheet 弹出
    /// （主题中心的“导入主题包”、从“文件”App / 分享菜单打开的 `.mtheme`）。挂在根视图上。
    func themeImportPresenter() -> some View {
        modifier(ThemeImportPresenter())
    }
}

private struct ThemeImportPresenter: ViewModifier {
    @Environment(ThemeImportCoordinator.self) private var themeImport

    func body(content: Content) -> some View {
        content.sheet(isPresented: isPresented) {
            ThemeImportSheet()
        }
    }

    /// 关闭面板 = `cancel()`（放弃暂存；安装进行中无效，面板也不允许下滑关闭）。
    private var isPresented: Binding<Bool> {
        Binding(
            get: { themeImport.phase != .idle },
            set: { presented in
                if !presented { themeImport.cancel() }
            }
        )
    }
}

/// 导入面板：检查中 → 待决定（主题信息、预览、警告 / 回退、冲突与安装方式）→ 完成（立即应用）/ 失败（原因、错误码、重新选择文件）。
/// 未解锁“导入主题包”时显示购买页，购买成功后继续导入（`resumeAfterUnlock()`）。
struct ThemeImportSheet: View {
    @Environment(ThemeImportCoordinator.self) private var themeImport
    @Environment(ThemeStore.self) private var themes
    @Environment(EntitlementStore.self) private var entitlements
    @Environment(AppIconManager.self) private var icons
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var colorScheme

    @State private var isPickingFile = false
    @State private var paywallFeature: ProFeature? = nil

    var body: some View {
        NavigationStack {
            phaseContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .themedBackground()
                .navigationTitle(Text("导入主题"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        if themeImport.phase.outcome == nil {
                            Button("取消") { themeImport.cancel() }
                                .disabled(isCommitting)
                        }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        if themeImport.phase.outcome != nil {
                            Button("完成") { themeImport.cancel() }
                        }
                    }
                }
        }
        .interactiveDismissDisabled(isCommitting)
        .fileImporter(isPresented: $isPickingFile, allowedContentTypes: UTType.musicMateThemeImportTypes) { result in
            guard case .success(let url) = result else { return }
            Task { await themeImport.beginImport(from: url) }
        }
        .proPaywall(feature: $paywallFeature)
        .onChange(of: entitlements.isUnlocked(.importThemes), initial: true) { _, unlocked in
            guard unlocked, themeImport.phase == .requiresPro else { return }
            Task { await themeImport.resumeAfterUnlock() }
        }
    }

    private var isCommitting: Bool {
        if case .committing = themeImport.phase { return true }
        return false
    }

    @ViewBuilder
    private var phaseContent: some View {
        switch themeImport.phase {
        case .idle:
            Color.clear
        case .requiresPro:
            ProView(highlightedFeature: .importThemes)
        case .inspecting(let fileName):
            inspectingView(fileName: fileName)
        case .awaitingDecision(let review):
            reviewView(review, isCommitting: false)
        case .committing(let review):
            reviewView(review, isCommitting: true)
        case .finished(let outcome):
            finishedView(outcome)
        case .failed(let failure):
            failedView(failure)
        }
    }

    // MARK: 检查中

    private func inspectingView(fileName: String) -> some View {
        VStack(spacing: 16) {
            ProgressView()
                .controlSize(.large)
            Text("正在检查“\(fileName)”…")
                .themedFont(.headline)
                .foregroundStyle(theme.colors.textPrimary)
                .multilineTextAlignment(.center)
            Text("正在解包并校验主题包，请稍候。")
                .themedFont(.subheadline)
                .foregroundStyle(theme.colors.textSecondary)
                .multilineTextAlignment(.center)
        }
        .padding(32)
        .accessibilityElement(children: .combine)
    }

    // MARK: 待决定 / 安装中

    private func reviewView(_ review: ThemeImportCoordinator.Review, isCommitting: Bool) -> some View {
        let definition = review.preview
        let tokens = themes.resolvedTokens(for: definition, systemIsDark: colorScheme == .dark)
        let state = ThemeCardState(theme: definition, activeThemeID: themes.activeThemeID, isPro: true)
        return ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                ThemeThumbnailView(definition: definition, tokens: tokens)
                    .aspectRatio(4.0 / 3.0, contentMode: .fit)
                    .frame(maxWidth: 360)
                    .clipShape(RoundedRectangle(cornerRadius: theme.shape.cornerRadius, style: .continuous))
                    .frame(maxWidth: .infinity)
                VStack(alignment: .leading, spacing: 6) {
                    Text(review.manifest.name)
                        .themedFont(.title2, weight: .bold)
                        .foregroundStyle(theme.colors.textPrimary)
                    if let author = state.author {
                        Text("作者：\(author)")
                            .themedFont(.subheadline)
                            .foregroundStyle(theme.colors.textSecondary)
                    }
                    if let description = ThemeText.trimmedNonEmpty(review.manifest.description) {
                        Text(description)
                            .themedFont(.body)
                            .foregroundStyle(theme.colors.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                VStack(spacing: 0) {
                    ThemeInfoRow(title: "版本", value: state.version)
                    ThemeInfoRow(title: "布局", value: state.layoutName)
                    ThemeInfoRow(title: "外观", value: ThemeText.appearanceName(review.manifest.appearance))
                    if let fileName = review.sourceFileName {
                        ThemeInfoRow(title: "文件", value: fileName)
                    }
                }
                .themedCard()
                if let conflict = ThemeText.conflictMessage(review.conflict, incomingVersion: review.manifest.version) {
                    ThemeNoteRow(text: conflict, systemImage: "doc.on.doc")
                }
                notes(review)
                decisionButtons(review, isCommitting: isCommitting)
            }
            .padding()
        }
    }

    /// 警告与对比度回退。回退已逐条列出时，不再重复对应的 contrastFallback 警告。
    @ViewBuilder
    private func notes(_ review: ThemeImportCoordinator.Review) -> some View {
        let warnings = review.contrastFallbacks.isEmpty
            ? review.warnings
            : review.warnings.filter { $0.code != .contrastFallback }
        if !warnings.isEmpty || !review.contrastFallbacks.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                ThemeSectionHeader(title: "注意事项")
                ForEach(Array(warnings.enumerated()), id: \.offset) { _, warning in
                    ThemeNoteRow(text: warning.message, detail: warning.path)
                }
                ForEach(Array(review.contrastFallbacks.enumerated()), id: \.offset) { _, fallback in
                    ThemeNoteRow(text: ThemeText.fallbackMessage(fallback), systemImage: "circle.lefthalf.filled")
                }
            }
        }
    }

    private func decisionButtons(_ review: ThemeImportCoordinator.Review, isCommitting: Bool) -> some View {
        VStack(spacing: 12) {
            if isCommitting {
                ProgressView {
                    Text("正在安装…")
                }
            }
            ForEach(Array(review.resolutions.enumerated()), id: \.offset) { index, resolution in
                let button = Button {
                    Task { await themeImport.confirm(resolution: resolution) }
                } label: {
                    Text(ThemeText.resolutionTitle(resolution))
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                if index == 0 {
                    button.buttonStyle(.themedPrimary)
                } else {
                    button.buttonStyle(.bordered)
                }
            }
            Button("取消", role: .cancel) { themeImport.cancel() }
                .frame(minHeight: 44)
        }
        .disabled(isCommitting)
    }

    // MARK: 完成

    private func finishedView(_ outcome: ThemeImportCoordinator.Outcome) -> some View {
        let name = outcome.theme.displayName
        let title = outcome.resolution == .replace
            ? String(localized: "已更新“\(name)”")
            : String(localized: "已安装“\(name)”")
        let isActive = themes.activeThemeID == outcome.theme.id
        return ScrollView {
            VStack(spacing: 16) {
                Image(systemName: "checkmark.circle.fill")
                    .themedFont(.largeTitle)
                    .foregroundStyle(theme.colors.accent)
                    .accessibilityHidden(true)
                Text(title)
                    .themedFont(.title3, weight: .semibold)
                    .foregroundStyle(theme.colors.textPrimary)
                    .multilineTextAlignment(.center)
                if outcome.suggestsApplying {
                    Text("要立即使用这个主题吗？")
                        .themedFont(.subheadline)
                        .foregroundStyle(theme.colors.textSecondary)
                    Button {
                        applyImported()
                    } label: {
                        Label("立即应用", systemImage: "paintbrush")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.themedPrimary)
                } else if isActive {
                    Text("这个主题正在使用。")
                        .themedFont(.subheadline)
                        .foregroundStyle(theme.colors.textSecondary)
                }
                if isActive, let followNotice = icons.followNotice {
                    ThemeNoteRow(text: followNotice.message, systemImage: "app.badge")
                }
                Button("完成") { themeImport.cancel() }
                    .frame(minHeight: 44)
            }
            .padding(24)
        }
    }

    private func applyImported() {
        // 旧的“图标没跟随”提示与这次应用无关；AppIconManager 随后按新主题重新判断。
        icons.dismissFollowNotice()
        if !themeImport.applyImported(), !entitlements.isUnlocked(.importThemes) {
            paywallFeature = .importThemes
        }
    }

    // MARK: 失败

    private func failedView(_ failure: ThemeImportCoordinator.Failure) -> some View {
        ScrollView {
            VStack(spacing: 16) {
                Image(systemName: "exclamationmark.octagon.fill")
                    .themedFont(.largeTitle)
                    .foregroundStyle(theme.colors.danger)
                    .accessibilityHidden(true)
                Text("无法导入主题")
                    .themedFont(.title3, weight: .semibold)
                    .foregroundStyle(theme.colors.textPrimary)
                Text(failure.message)
                    .themedFont(.body)
                    .foregroundStyle(theme.colors.textPrimary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                Text("错误码：\(failure.code)")
                    .themedFont(.footnote)
                    .foregroundStyle(theme.colors.textSecondary)
                    .textSelection(.enabled)
                if let detail = failure.detail {
                    DisclosureGroup {
                        Text(detail)
                            .themedFont(.footnote)
                            .foregroundStyle(theme.colors.textSecondary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } label: {
                        Text("技术细节")
                            .themedFont(.subheadline)
                            .foregroundStyle(theme.colors.textPrimary)
                    }
                    .themedCard()
                }
                Button {
                    isPickingFile = true
                } label: {
                    Label("重新选择文件", systemImage: "doc.badge.plus")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.themedPrimary)
                Button("关闭") { themeImport.cancel() }
                    .frame(minHeight: 44)
            }
            .padding(24)
        }
    }
}
