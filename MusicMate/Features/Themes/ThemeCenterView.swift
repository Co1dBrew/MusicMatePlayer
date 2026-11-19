import MusicMateCore
import SwiftUI
import UniformTypeIdentifiers

/// 主题中心内的导航目的地。
enum ThemeCenterRoute: Hashable {
    /// App 图标选择（`AppIconPickerView`）。
    case appIcon
}

/// 预览 sheet 的目标主题。
struct ThemePreviewTarget: Identifiable, Hashable {
    let id: String
}

/// 主题中心（PRD 4 节）：当前主题、内置 / 已导入主题网格、导入主题包、外观模式、App 图标入口、恢复默认主题。
/// 点卡片打开预览（`ThemePreviewView`），应用、重命名、删除都在预览里。导入面板由根视图的 `.themeImportPresenter()` 弹出。
/// 自身不带 NavigationStack：由设置标签推入（设置 > 外观 > 主题，`SettingsRoute`；主题不是单独的标签）。
///
/// 提示、当前主题、主题网格、已导入主题、App 图标这几块是独立的 View 结构体，避免全部内联进 `body` 的类型
/// （F1d：body 值过大会在真机上栈溢出，上限见 `ViewBodySizeTests`）；预览与导入面板的状态在本视图，经 Binding 传入。
struct ThemeCenterView: View {
    @Environment(ThemeStore.self) private var themes
    @Environment(ThemeImportCoordinator.self) private var themeImport

    /// 推入后立即打开预览的主题（`SettingsRoute.themePreview`）；nil 不打开。
    private let initialPreviewThemeID: String?
    @State private var previewTarget: ThemePreviewTarget? = nil
    @State private var didOpenInitialPreview = false
    @State private var isPickingFile = false

    init(initialPreviewThemeID: String? = nil) {
        self.initialPreviewThemeID = initialPreviewThemeID
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                ThemeCenterNotices()
                ThemeCenterCurrentThemeSection(previewTarget: $previewTarget)
                builtInSection
                ThemeCenterImportedSection(previewTarget: $previewTarget, isPickingFile: $isPickingFile)
                appearanceSection
                ThemeCenterIconSection()
                restoreSection
            }
            .padding()
        }
        .themedBackground()
        .navigationTitle(Text("主题"))
        .navigationDestination(for: ThemeCenterRoute.self) { route in
            switch route {
            case .appIcon: AppIconPickerView().extendsToDockedPlayer()
            }
        }
        .sheet(item: $previewTarget) { target in
            ThemePreviewView(themeID: target.id)
        }
        .onAppear {
            guard let initialPreviewThemeID, !didOpenInitialPreview else { return }
            didOpenInitialPreview = true
            previewTarget = ThemePreviewTarget(id: initialPreviewThemeID)
        }
        // 导入开始（含从其他 App 打开 .mtheme）时收起预览：根视图的导入面板要等别的 sheet 关闭后才能弹出。
        .onChange(of: themeImport.phase == .idle) { _, isIdle in
            if !isIdle { previewTarget = nil }
        }
        .fileImporter(isPresented: $isPickingFile, allowedContentTypes: UTType.musicMateThemeImportTypes) { result in
            guard case .success(let url) = result else { return }
            Task { await themeImport.beginImport(from: url) }
        }
    }

    // MARK: 主题网格

    private var builtInSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            ThemeSectionHeader(title: "内置主题")
            ThemeCenterGrid(themes.builtInThemes, previewTarget: $previewTarget)
        }
    }

    // MARK: 外观、恢复默认

    private var appearanceSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            ThemeSectionHeader(title: "外观模式")
            Picker(selection: appearanceBinding) {
                Text("跟随系统").tag(AppearanceMode.system)
                Text("浅色").tag(AppearanceMode.light)
                Text("深色").tag(AppearanceMode.dark)
            } label: {
                Text("外观模式")
            }
            .pickerStyle(.segmented)
        }
    }

    private var restoreSection: some View {
        Button {
            _ = themes.apply(themeID: BuiltInThemes.defaultID)
        } label: {
            Label("恢复默认主题", systemImage: "arrow.uturn.backward")
                .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.bordered)
        .disabled(themes.activeThemeID == BuiltInThemes.defaultID)
    }

    // MARK: 辅助

    private var appearanceBinding: Binding<AppearanceMode> {
        Binding(
            get: { themes.appearanceMode },
            set: { themes.setAppearanceMode($0) }
        )
    }
}

// MARK: - 提示

/// 主题与 App 图标的提示横幅，可关闭；没有提示时不占位置。
private struct ThemeCenterNotices: View {
    @Environment(ThemeStore.self) private var themes
    @Environment(AppIconManager.self) private var icons

    var body: some View {
        if let notice = themes.notice {
            ThemeNoticeBanner(message: notice.message, systemImage: "exclamationmark.triangle.fill") {
                themes.dismissNotice()
            }
        }
        if let followNotice = icons.followNotice {
            ThemeNoticeBanner(message: followNotice.message, systemImage: "app.badge") {
                icons.dismissFollowNotice()
            }
        }
    }
}

// MARK: - 当前主题

private struct ThemeCenterCurrentThemeSection: View {
    @Binding var previewTarget: ThemePreviewTarget?
    @Environment(ThemeStore.self) private var themes
    @Environment(EntitlementStore.self) private var entitlements
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let definition = themes.activeTheme
        let state = cardState(definition)
        return VStack(alignment: .leading, spacing: 12) {
            ThemeSectionHeader(title: "当前主题")
            Button {
                previewTarget = ThemePreviewTarget(id: definition.id)
            } label: {
                HStack(spacing: 16) {
                    ThemeThumbnailView(definition: definition, tokens: tokens(for: definition))
                        .frame(width: 104, height: 78)
                        .clipShape(RoundedRectangle(cornerRadius: theme.shape.artworkRadius, style: .continuous))
                    VStack(alignment: .leading, spacing: 6) {
                        Text(state.name)
                            .themedFont(.title3, weight: .semibold)
                            .foregroundStyle(theme.colors.textPrimary)
                        if let author = state.author {
                            Text(author)
                                .themedFont(.subheadline)
                                .foregroundStyle(theme.colors.textSecondary)
                        }
                        HStack(spacing: 6) {
                            ThemeTag(text: state.layoutName)
                            Text(verbatim: "v\(state.version)")
                                .themedFont(.caption)
                                .foregroundStyle(theme.colors.textSecondary)
                        }
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .themedFont(.subheadline)
                        .foregroundStyle(theme.colors.textSecondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .themedCard()
                .contentShape(Rectangle())
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(String(localized: "当前主题：\(state.accessibilityLabel)")))
            }
            .buttonStyle(.plain)
            .accessibilityHint(Text("打开预览"))
        }
    }

    private func cardState(_ definition: ThemeDefinition) -> ThemeCardState {
        ThemeCardState(theme: definition, activeThemeID: themes.activeThemeID, isPro: entitlements.isPro)
    }

    /// 按当前外观策略解析该主题（不改全局主题）。
    private func tokens(for definition: ThemeDefinition) -> ResolvedThemeTokens {
        themes.resolvedTokens(for: definition, systemIsDark: colorScheme == .dark)
    }
}

// MARK: - 主题网格与已导入主题

/// 主题卡片网格（内置主题、已导入主题），点卡片打开预览。
private struct ThemeCenterGrid: View {
    private let definitions: [ThemeDefinition]
    @Binding private var previewTarget: ThemePreviewTarget?
    @Environment(ThemeStore.self) private var themes
    @Environment(EntitlementStore.self) private var entitlements
    @Environment(\.colorScheme) private var colorScheme
    @ScaledMetric(relativeTo: .body) private var cardMinWidth: CGFloat = 150

    init(_ definitions: [ThemeDefinition], previewTarget: Binding<ThemePreviewTarget?>) {
        self.definitions = definitions
        _previewTarget = previewTarget
    }

    var body: some View {
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: cardMinWidth), spacing: 12, alignment: .top)],
            alignment: .leading,
            spacing: 12
        ) {
            ForEach(definitions) { definition in
                Button {
                    previewTarget = ThemePreviewTarget(id: definition.id)
                } label: {
                    ThemeCardView(definition: definition, state: cardState(definition), tokens: tokens(for: definition))
                }
                .buttonStyle(.plain)
                .accessibilityHint(Text("打开预览"))
            }
        }
    }

    private func cardState(_ definition: ThemeDefinition) -> ThemeCardState {
        ThemeCardState(theme: definition, activeThemeID: themes.activeThemeID, isPro: entitlements.isPro)
    }

    /// 按当前外观策略解析该主题（不改全局主题）。
    private func tokens(for definition: ThemeDefinition) -> ResolvedThemeTokens {
        themes.resolvedTokens(for: definition, systemIsDark: colorScheme == .dark)
    }
}

private struct ThemeCenterImportedSection: View {
    @Binding var previewTarget: ThemePreviewTarget?
    @Binding var isPickingFile: Bool
    @Environment(ThemeStore.self) private var themes
    @Environment(ThemeImportCoordinator.self) private var themeImport
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ThemeSectionHeader(title: "已导入主题")
            if themes.installedThemes.isEmpty {
                Text("还没有导入的主题。主题包是 .mtheme 文件，可以在这里导入，也可以在“文件”App 里点按主题包打开。")
                    .themedFont(.subheadline)
                    .foregroundStyle(theme.colors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ThemeCenterGrid(themes.installedThemes, previewTarget: $previewTarget)
            }
            ProLockedButton(.importThemes) {
                isPickingFile = true
            } label: {
                Label("导入主题包", systemImage: "square.and.arrow.down")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.themedPrimary)
            .disabled(!themeImport.isAvailable || themeImport.phase.isBusy)
            if !themeImport.isAvailable {
                Text("主题库暂时不可用，无法导入主题包；内置主题不受影响。")
                    .themedFont(.footnote)
                    .foregroundStyle(theme.colors.textSecondary)
            }
        }
    }
}

// MARK: - App 图标

private struct ThemeCenterIconSection: View {
    @Environment(AppIconManager.self) private var icons
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ThemeSectionHeader(title: "App 图标")
            NavigationLink(value: ThemeCenterRoute.appIcon) {
                HStack(spacing: 12) {
                    Label("选择 App 图标", systemImage: "app.badge")
                        .themedFont(.body)
                        .foregroundStyle(theme.colors.textPrimary)
                    Spacer(minLength: 8)
                    Text(icons.option(withID: icons.currentIconID)?.title ?? "")
                        .themedFont(.subheadline)
                        .foregroundStyle(theme.colors.textSecondary)
                    Image(systemName: "chevron.right")
                        .themedFont(.subheadline)
                        .foregroundStyle(theme.colors.textSecondary)
                        .accessibilityHidden(true)
                }
                .frame(minHeight: 44)
                .themedCard()
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }
}

#if DEBUG_PANEL
#Preview {
    let environment = AppEnvironment.preview()
    NavigationStack {
        ThemeCenterView()
    }
    .themeImportPresenter()
    .themeRoot(environment.themes)
    .environment(environment)
    .environment(environment.themes)
    .environment(environment.entitlements)
    .environment(environment.icons)
    .environment(environment.themeImport)
}
#endif
