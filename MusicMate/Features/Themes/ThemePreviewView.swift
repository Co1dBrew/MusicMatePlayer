import MusicMateCore
import SwiftUI

/// 主题预览（主题中心点卡片后以 sheet 弹出）：在**局部**环境注入该主题的 `Theme`，展示用示例内容渲染的正在播放页（真实布局模板），
/// 不替换全局主题；下方是元信息、可读性提示与操作（应用、重命名、删除）。
struct ThemePreviewView: View {
    let themeID: String

    @Environment(ThemeStore.self) private var themes
    @Environment(EntitlementStore.self) private var entitlements
    @Environment(ThemeImportCoordinator.self) private var themeImport
    @Environment(AppIconManager.self) private var icons
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismiss

    @State private var paywallFeature: ProFeature? = nil
    /// 导入主题在主题库里的记录（来源文件、导入时间）。
    @State private var installed: InstalledTheme? = nil
    @State private var isRenaming = false
    @State private var draftName = ""
    @State private var isConfirmingDelete = false
    @State private var failure: ThemeImportCoordinator.Failure? = nil
    @State private var didApply = false

    var body: some View {
        NavigationStack {
            Group {
                if let definition = themes.theme(withID: themeID) {
                    content(for: definition)
                } else {
                    ContentUnavailableView("主题不存在", systemImage: "paintpalette", description: Text("这个主题可能已被删除。"))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .themedBackground()
            .navigationTitle(Text("主题预览"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
        .proPaywall(feature: $paywallFeature)
        .alert(Text("操作失败"), isPresented: failureBinding, presenting: failure) { _ in
            Button("好", role: .cancel) {}
        } message: { failure in
            Text("\(failure.message)（错误码：\(failure.code)）")
        }
        .task(id: themeID) { reloadInstalledRecord() }
    }

    private func content(for definition: ThemeDefinition) -> some View {
        let tokens = themes.resolvedTokens(for: definition, systemIsDark: colorScheme == .dark)
        let local = Theme(tokens: tokens, packageDirectory: definition.packageDirectory, reduceMotion: reduceMotion)
        let state = ThemeCardState(theme: definition, activeThemeID: themes.activeThemeID, isPro: entitlements.isPro)
        return ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                ThemeNowPlayingPreview()
                    .environment(\.theme, local)
                    .environment(\.colorScheme, local.colorScheme)
                    .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 24, style: .continuous)
                            .strokeBorder(theme.colors.separator, lineWidth: 1)
                    }
                    .frame(maxWidth: 320)
                    .frame(maxWidth: .infinity)
                titleBlock(definition, state: state)
                metadata(definition, state: state)
                readabilityNotes(tokens)
                actions(definition, state: state)
            }
            .padding()
        }
    }

    // MARK: 信息

    private func titleBlock(_ definition: ThemeDefinition, state: ThemeCardState) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(state.name)
                .themedFont(.title2, weight: .bold)
                .foregroundStyle(theme.colors.textPrimary)
            HStack(spacing: 8) {
                if state.isActive {
                    ThemeBadge(text: "使用中", systemImage: "checkmark.circle.fill", prominent: true)
                }
                if state.isLocked {
                    ThemeBadge(text: "需要 Pro", systemImage: "lock.fill")
                }
                ThemeTag(text: state.layoutName)
            }
            if let description = ThemeText.trimmedNonEmpty(definition.manifest.description) {
                Text(description)
                    .themedFont(.body)
                    .foregroundStyle(theme.colors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func metadata(_ definition: ThemeDefinition, state: ThemeCardState) -> some View {
        VStack(spacing: 0) {
            if let author = state.author {
                ThemeInfoRow(title: "作者", value: author)
            }
            ThemeInfoRow(title: "版本", value: state.version)
            ThemeInfoRow(title: "布局", value: state.layoutName)
            ThemeInfoRow(title: "外观", value: ThemeText.appearanceName(definition.manifest.appearance))
            if definition.isBuiltIn {
                ThemeInfoRow(title: "来源", value: String(localized: "内置主题"))
            } else {
                ThemeInfoRow(title: "来源文件", value: installed?.meta.sourceFileName ?? String(localized: "未知"))
                ThemeInfoRow(
                    title: "导入时间",
                    value: installed.map { $0.meta.importedAt.formatted(date: .abbreviated, time: .shortened) } ?? String(localized: "未知")
                )
            }
        }
        .themedCard()
    }

    /// 外观回退与对比度回退（该模式实际发生的）。
    @ViewBuilder
    private func readabilityNotes(_ tokens: ResolvedThemeTokens) -> some View {
        if tokens.usedModeFallback || !tokens.contrastFallbacks.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                ThemeSectionHeader(title: "可读性提示")
                if tokens.usedModeFallback {
                    ThemeNoteRow(
                        text: String(localized: "这个主题没有提供当前外观的配色，已改用它的\(ThemeText.modeName(tokens.mode))配色。"),
                        systemImage: "circle.lefthalf.filled"
                    )
                }
                ForEach(Array(tokens.contrastFallbacks.enumerated()), id: \.offset) { _, fallback in
                    ThemeNoteRow(text: ThemeText.fallbackMessage(fallback))
                }
            }
        }
    }

    // MARK: 操作

    private func actions(_ definition: ThemeDefinition, state: ThemeCardState) -> some View {
        VStack(spacing: 12) {
            Button {
                apply(definition, state: state)
            } label: {
                Label(
                    state.isActive ? String(localized: "正在使用") : String(localized: "应用"),
                    systemImage: state.isLocked ? "lock.fill" : "checkmark.circle"
                )
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.themedPrimary)
            .disabled(state.isActive)
            .accessibilityHint(state.isLocked ? Text("需要 Pro，点按查看购买页") : Text("设为当前主题"))

            if didApply, let followNotice = icons.followNotice {
                ThemeNoticeBanner(message: followNotice.message, systemImage: "app.badge") {
                    icons.dismissFollowNotice()
                }
            }

            if !definition.isBuiltIn {
                HStack(spacing: 12) {
                    renameButton(definition)
                    deleteButton(definition, state: state)
                }
            }
        }
    }

    private func renameButton(_ definition: ThemeDefinition) -> some View {
        Button {
            draftName = definition.displayName
            isRenaming = true
        } label: {
            Label("重命名", systemImage: "pencil")
                .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.bordered)
        .alert(Text("重命名主题"), isPresented: $isRenaming) {
            TextField("主题名称", text: $draftName)
            Button("取消", role: .cancel) {}
            Button("保存") { rename(definition) }
                .disabled(!ThemeText.isValidDisplayName(draftName))
        } message: {
            Text("名称为 1–40 个字符，不能只有空格。")
        }
    }

    private func deleteButton(_ definition: ThemeDefinition, state: ThemeCardState) -> some View {
        Button(role: .destructive) {
            isConfirmingDelete = true
        } label: {
            Label("删除", systemImage: "trash")
                .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.bordered)
        .confirmationDialog(Text("删除“\(state.name)”？"), isPresented: $isConfirmingDelete, titleVisibility: .visible) {
            Button("删除主题", role: .destructive) { delete(definition) }
            Button("取消", role: .cancel) {}
        } message: {
            if state.isActive {
                Text("这是正在使用的主题，删除后会切换回默认主题。之后需要重新导入才能再次使用。")
            } else {
                Text("删除后需要重新导入才能再次使用。")
            }
        }
    }

    private func apply(_ definition: ThemeDefinition, state: ThemeCardState) {
        guard !state.isLocked else {
            paywallFeature = state.proFeature
            return
        }
        // 旧的“图标没跟随”提示与这次应用无关；AppIconManager 随后按新主题重新判断。
        icons.dismissFollowNotice()
        didApply = themes.apply(themeID: definition.id)
    }

    private func rename(_ definition: ThemeDefinition) {
        do throws(ThemeImportCoordinator.Failure) {
            try themeImport.rename(themeID: definition.id, to: draftName)
            reloadInstalledRecord()
        } catch {
            failure = error
        }
    }

    /// 删除；删的是当前主题时 `ThemeImportCoordinator.delete` 先切回默认主题（图标跟随随之生效）。
    private func delete(_ definition: ThemeDefinition) {
        do throws(ThemeImportCoordinator.Failure) {
            try themeImport.delete(themeID: definition.id)
            dismiss()
        } catch {
            failure = error
        }
    }

    private func reloadInstalledRecord() {
        installed = themeImport.library?.theme(id: themeID)
    }

    private var failureBinding: Binding<Bool> {
        Binding(
            get: { failure != nil },
            set: { if !$0 { failure = nil } }
        )
    }
}

/// 预览里的正在播放页：真实布局模板（按被预览主题的 layoutId 选 classic / vinyl，compact 形态）+ 示例内容
/// （`.sample`：控件不触发播放，唱片不转），按 `canvas` 排版后等比缩小到预览宽度；整块不接收点按，VoiceOver 读一句说明。
/// 颜色、字体、背景、装饰图与动态封面配色全部取环境里的（被预览的）主题。
struct ThemeNowPlayingPreview: View {
    /// 排版用的画布（pt，接近常见 iPhone 竖屏的安全区）。
    static let canvas = CGSize(width: 390, height: 700)

    var body: some View {
        Color.clear
            .aspectRatio(Self.canvas.width / Self.canvas.height, contentMode: .fit)
            .overlay(alignment: .topLeading) {
                GeometryReader { proxy in
                    NowPlayingView(mode: .sample(.sample), preferredForm: .compact)
                        .frame(width: Self.canvas.width, height: Self.canvas.height)
                        .scaleEffect(proxy.size.width / Self.canvas.width, anchor: .topLeading)
                }
            }
            .allowsHitTesting(false)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("播放界面示意：示例曲目。控件仅供预览，不能播放。"))
    }
}
