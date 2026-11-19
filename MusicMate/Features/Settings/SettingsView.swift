import MusicMateCore
import SwiftUI

/// “设置”标签的根视图（外层 NavigationStack 由 `MainTabView` 提供）。不需要音乐权限，未授权也能用。
/// 分组：Apple Music（授权与订阅）、外观（主题、App 图标、外观模式、天气背景效果）、Pro（状态、购买、恢复购买）、
/// iCloud（iCloud 同步，行尾显示关闭 / 已开启 / 同步中 / 不可用）、收听日志与隐私（收听日志，行尾显示已开启 / 已关闭）、存储与缓存、帮助（使用帮助、诊断信息）、关于（版本、隐私说明）。
/// Pro 状态只影响 Pro 分组自身的显示，播放相关功能不受影响。
/// DEBUG_PANEL 构建里版本号行 3 秒内连点 7 次进入调试面板；Release 构建里没有任何点按处理（编译期排除）。
///
/// 每个分组是独立的 View 结构体（`MusicSettingsSection` 等），各自从 Environment 取用到的服务，本视图的状态经
/// Binding / 回调传入。不要把分组改回计算属性：那样所有分组都内联进 `body` 的类型，body 值曾大到 56 KB，
/// 真机主线程栈在 `___chkstk_darwin` 溢出（F1d，上限见 `ViewBodySizeTests`）。
struct SettingsView: View {
    /// 可清理缓存的字节数；nil = 还没算。
    @State private var cacheBytes: Int64?
    #if DEBUG_PANEL
    @State private var hiddenTaps = HiddenTapCounter()
    @State private var isShowingDebugPanel = false
    @State private var isShowingDemoDiagnostics = false
    @State private var isShowingDemoListeningLog = false
    @State private var didApplyDemoScreen = false
    #endif

    private let cache = CacheMaintenance()

    var body: some View {
        List {
            MusicSettingsSection()
            AppearanceSettingsSection()
            ProSettingsSection()
            FavoritesSettingsSection()
            WeatherSettingsSection()
            ICloudSettingsSection()
            ListeningLogSettingsSection()
            StorageSettingsSection(cacheBytes: $cacheBytes, cache: cache)
            HelpSettingsSection()
            #if DEBUG_PANEL
            AboutSettingsSection(onVersionTap: { registerVersionTap() })
            #else
            AboutSettingsSection()
            #endif
        }
        .scrollContentBackground(.hidden)
        .themedBackground()
        .navigationTitle(Text("设置"))
        .onAppear { cacheBytes = cache.usage() }
        #if DEBUG_PANEL
        .navigationDestination(isPresented: $isShowingDebugPanel) {
            DebugPanelView()
                .extendsToDockedPlayer()
        }
        .navigationDestination(isPresented: $isShowingDemoDiagnostics) {
            DiagnosticsView()
                .extendsToDockedPlayer()
        }
        .navigationDestination(isPresented: $isShowingDemoListeningLog) {
            ListeningLogSettingsView()
                .extendsToDockedPlayer()
        }
        .onAppear(perform: applyDemoScreen)
        #endif
    }

    // MARK: 调试（只在 DEBUG_PANEL 构建里编译）

    #if DEBUG_PANEL
    /// 版本号行的隐藏入口：3 秒内连点 7 次进入调试面板。
    private func registerVersionTap() {
        if hiddenTaps.registerTap(at: ProcessInfo.processInfo.systemUptime) {
            isShowingDebugPanel = true
        }
    }

    /// `-MMDemoScreen diagnostics | debugPanel | listeningLog`：设置页第一次出现时推入诊断信息 / 调试面板 / 收听日志页。
    private func applyDemoScreen() {
        guard !didApplyDemoScreen else { return }
        didApplyDemoScreen = true
        switch AppDemoScreen.fromLaunchArguments() {
        case .diagnostics?: isShowingDemoDiagnostics = true
        case .debugPanel?: isShowingDebugPanel = true
        case .listeningLog?, .listeningLogList?, .listeningLogListWeather?: isShowingDemoListeningLog = true
        default: break
        }
    }
    #endif
}

// MARK: - Apple Music

private struct MusicSettingsSection: View {
    @Environment(MusicAuthService.self) private var auth
    @Environment(AppRouter.self) private var router
    @Environment(\.openURL) private var openURL

    var body: some View {
        Section {
            SettingsValueRow(
                "授权状态",
                value: MusicAccessText.authorization(auth.authorization),
                systemImage: "person.badge.key"
            )
            SettingsValueRow(
                "订阅状态",
                value: MusicAccessText.subscription(auth.subscription, authorization: auth.authorization),
                systemImage: "music.note"
            )
            if let action = SettingsMusicAction.resolve(authorization: auth.authorization, subscription: auth.subscription) {
                Button {
                    perform(action)
                } label: {
                    Label(action.title, systemImage: action.systemImage)
                        .themedFont(.body)
                }
                .themedListRowBackground()
            }
        } header: {
            Text("Apple Music")
        } footer: {
            SettingsSectionFooter("搜索、播放与浏览资料库需要访问 Apple Music；资料库只在本机处理。")
        }
    }

    private func perform(_ action: SettingsMusicAction) {
        switch action {
        case .requestAuthorization:
            Task { _ = await auth.request() }
        case .openSystemSettings:
            openURL.openAppSettings()
        case .learnAboutAppleMusic:
            router.presentSubscriptionOffer(itemID: nil, message: .join)
        }
    }
}

// MARK: - 外观

private struct AppearanceSettingsSection: View {
    @Environment(ThemeStore.self) private var themes
    @Environment(AppRouter.self) private var router

    var body: some View {
        Section {
            // 主题中心只从这里进（主题不是单独的标签）。经路由推入（`.pendingSettingsRoute()`），与别处打开主题中心共用一个目的地。
            Button {
                router.openSettings(.themeCenter)
            } label: {
                SettingsNavigationLabel(
                    "主题", systemImage: "paintpalette", detail: themes.activeTheme.manifest.name, showsChevron: true
                )
            }
            .accessibilityHint(Text("打开主题中心"))
            .themedListRowBackground()
            NavigationLink {
                AppIconPickerView()
                    .extendsToDockedPlayer()
            } label: {
                SettingsNavigationLabel("App 图标", systemImage: "app.badge")
            }
            .themedListRowBackground()
            Picker(selection: themes.appearanceModeBinding) {
                ForEach(AppearanceMode.allCases, id: \.self) { mode in
                    Text(mode.settingsTitle).tag(mode)
                }
            } label: {
                SettingsNavigationLabel("外观模式", systemImage: "circle.lefthalf.filled")
            }
            .themedListRowBackground()
            // FR-WX-09：默认关；只是渲染层，开关不碰播放。
            Toggle(isOn: Binding(
                get: { themes.weatherBackgroundEffectsEnabled },
                set: { themes.weatherBackgroundEffectsEnabled = $0 }
            )) {
                SettingsNavigationLabel("天气背景效果", systemImage: "cloud.sun.rain")
            }
            .themedListRowBackground()
        } header: {
            Text("外观")
        } footer: {
            SettingsSectionFooter("天气背景效果：在背景上叠一层随天气变化的轻量效果，不影响封面与文字。")
        }
    }
}

// MARK: - Pro

private struct ProSettingsSection: View {
    @Environment(EntitlementStore.self) private var entitlements
    @Environment(AppRouter.self) private var router

    var body: some View {
        Section {
            SettingsValueRow(
                "状态",
                value: entitlements.isPro ? String(localized: "已解锁") : String(localized: "未解锁"),
                systemImage: "sparkles"
            )
            NavigationLink {
                ProView()
                    .extendsToDockedPlayer()
            } label: {
                SettingsNavigationLabel(entitlements.isPro ? "查看 Pro" : "购买 Pro", systemImage: "cart")
            }
            .themedListRowBackground()
            Button {
                Task { await restorePurchases() }
            } label: {
                HStack {
                    Label("恢复购买", systemImage: "arrow.clockwise")
                    Spacer(minLength: 8)
                    if entitlements.isRestoring {
                        ProgressView()
                    }
                }
                .themedFont(.body)
            }
            .disabled(entitlements.isRestoring)
            .themedListRowBackground()
            if let message = entitlements.restoreMessage {
                RestoreMessageRow(message: message)
            }
        } header: {
            Text("Pro")
        } footer: {
            SettingsSectionFooter("Pro 一次购买、永久解锁：导入主题、Pro 主题与备用图标。播放、搜索与资料库浏览永久免费，不受 Pro 影响。")
        }
    }

    private func restorePurchases() async {
        await entitlements.restore()
        // 没找到购买或失败时 `restoreMessage` 有说明（显示在按钮下方）；成功时给一条提示。
        if entitlements.isPro, entitlements.restoreMessage == nil {
            router.showNotice(String(localized: "已恢复 Pro"), systemImage: "checkmark.seal")
        }
    }
}

/// 恢复购买按钮下方的说明（没找到购买或失败时）。
private struct RestoreMessageRow: View {
    let message: String
    @Environment(\.theme) private var theme

    var body: some View {
        Text(message)
            .themedFont(.footnote)
            .foregroundStyle(theme.colors.textSecondary)
            .themedListRowBackground()
    }
}

// MARK: - 快速收藏

private struct FavoritesSettingsSection: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(AppRouter.self) private var router

    var body: some View {
        let store = environment.localPlaylists
        return Section {
            Picker(selection: favoritesBinding) {
                Text("自动新建“\(LocalPlaylistStore.defaultFavoritesName)”").tag(UUID?.none)
                ForEach(store.playlists) { playlist in
                    Text(playlist.name).tag(UUID?.some(playlist.id))
                }
            } label: {
                Label("收藏到", systemImage: "star")
                    .themedFont(.body)
            }
            .themedListRowBackground()
        } header: {
            Text("快速收藏")
        } footer: {
            SettingsSectionFooter("正在播放页的星标按钮会把当前歌曲加入这个歌单，再点一下移出。歌单只保存在 MusicMate 里，不会出现在“音乐”App；可在 资料库 > 歌单 > MusicMate 歌单 里新建和管理。")
        }
    }

    private var favoritesBinding: Binding<UUID?> {
        Binding(
            get: { environment.localPlaylists.favoritesPlaylistID },
            set: { id in
                do {
                    try environment.localPlaylists.setFavoritesPlaylist(id: id)
                } catch {
                    router.showNotice(error.localizedDescription, systemImage: "exclamationmark.triangle")
                }
            }
        )
    }
}

// MARK: - 天气

/// 天气（1.4）：“天气与通知”经路由推入（`.pendingSettingsRoute()`），与“天气与音乐”页的“天气设置”共用一个目的地，栈里只有一份。
private struct WeatherSettingsSection: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(AppRouter.self) private var router

    var body: some View {
        Section {
            Button {
                router.openSettings(.weather)
            } label: {
                SettingsNavigationLabel(
                    "天气与通知",
                    systemImage: "cloud.sun",
                    detail: WeatherSettingsView.locationDetail(for: environment.weather.settings.location),
                    showsChevron: true
                )
            }
            .accessibilityHint(Text("打开天气与通知设置"))
            .themedListRowBackground()
        } header: {
            Text("天气")
        } footer: {
            SettingsSectionFooter("位置只用来取当地天气；手选城市不需要定位权限。")
        }
    }
}

// MARK: - iCloud

/// iCloud（FR-SYNC-01）：“iCloud 同步”经路由推入（`.pendingSettingsRoute()`，截图钩子 `icloudSync` 也经这里），
/// 行尾显示关闭 / 已开启 / 同步中 / 不可用（`ICloudSyncText.summary`）。
private struct ICloudSettingsSection: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(AppRouter.self) private var router

    var body: some View {
        Section {
            Button {
                router.openSettings(.iCloudSync)
            } label: {
                SettingsNavigationLabel(
                    "iCloud 同步",
                    systemImage: "icloud",
                    detail: ICloudSyncText.summary(environment.sync.status),
                    showsChevron: true
                )
            }
            .accessibilityHint(Text("打开 iCloud 同步设置"))
            .themedListRowBackground()
        } header: {
            Text("iCloud")
        }
    }
}

// MARK: - 收听日志与隐私

private struct ListeningLogSettingsSection: View {
    @Environment(AppEnvironment.self) private var environment

    var body: some View {
        Section {
            NavigationLink {
                ListeningLogSettingsView()
                    .extendsToDockedPlayer()
            } label: {
                SettingsNavigationLabel(
                    "收听日志",
                    systemImage: "clock.arrow.circlepath",
                    detail: ListeningLogText.status(isEnabled: environment.listening.isEnabled)
                )
            }
            .themedListRowBackground()
        } header: {
            Text("收听日志与隐私")
        } footer: {
            SettingsSectionFooter("收听日志默认关闭；开启后保存在本机（开启 iCloud 同步时存到你自己的 iCloud），不会上传给开发者，可随时关闭或清除。")
        }
    }
}

// MARK: - 存储与缓存

/// 缓存大小由 `SettingsView` 在出现时计算（`cacheBytes`），清除后在这里重算。
private struct StorageSettingsSection: View {
    @Binding var cacheBytes: Int64?
    let cache: CacheMaintenance
    @Environment(AppRouter.self) private var router

    var body: some View {
        Section {
            SettingsValueRow(
                "可清理的缓存",
                value: cacheBytes.map { $0.formatted(.byteCount(style: .file)) } ?? String(localized: "正在计算…"),
                systemImage: "internaldrive"
            )
            Button(action: clearCache) {
                Label("清除缓存", systemImage: "trash")
                    .themedFont(.body)
            }
            .themedListRowBackground()
        } header: {
            Text("存储与缓存")
        } footer: {
            SettingsSectionFooter("只清除图片缓存，需要时会重新加载；已导入的主题和设置不受影响。")
        }
    }

    private func clearCache() {
        cache.clear()
        cacheBytes = cache.usage()
        router.showNotice(String(localized: "缓存已清除"), systemImage: "checkmark.circle")
    }
}

// MARK: - 帮助

private struct HelpSettingsSection: View {
    var body: some View {
        Section {
            NavigationLink {
                HelpView()
                    .extendsToDockedPlayer()
            } label: {
                SettingsNavigationLabel("使用帮助", systemImage: "questionmark.circle")
            }
            .themedListRowBackground()
            NavigationLink {
                DiagnosticsView()
                    .extendsToDockedPlayer()
            } label: {
                SettingsNavigationLabel("诊断信息", systemImage: "stethoscope")
            }
            .themedListRowBackground()
            // 支持网址（Shared.xcconfig 的 SUPPORT_URL）为空时不显示。
            if let url = AppLinks.current.support {
                Link(destination: url) {
                    SettingsNavigationLabel("支持网站", systemImage: "safari")
                }
                .accessibilityHint(Text("在浏览器中打开"))
                .themedListRowBackground()
            }
        } header: {
            Text("帮助")
        }
    }
}

// MARK: - 关于

private struct AboutSettingsSection: View {
    #if DEBUG_PANEL
    /// 版本号行的点按：隐藏的调试面板入口（计数与导航状态在 `SettingsView`）。
    let onVersionTap: () -> Void
    #endif

    private var version: AppVersionInfo { .current }

    var body: some View {
        Section {
            versionRow
            PrivacySummaryRow()
            NavigationLink {
                PrivacyStatementView()
                    .extendsToDockedPlayer()
            } label: {
                SettingsNavigationLabel("隐私说明", systemImage: "hand.raised")
            }
            .themedListRowBackground()
        } header: {
            Text("关于")
        }
    }

    /// 版本号行。只有 DEBUG_PANEL 构建才挂隐藏的点按计数；Release 构建里是普通的只读行。
    @ViewBuilder
    private var versionRow: some View {
        #if DEBUG_PANEL
        SettingsValueRow("版本", value: version.displayText, systemImage: "info.circle")
            .contentShape(Rectangle())
            .onTapGesture(perform: onVersionTap)
        #else
        SettingsValueRow("版本", value: version.displayText, systemImage: "info.circle")
        #endif
    }
}

/// 关于分组里的隐私摘要（只读）。
private struct PrivacySummaryRow: View {
    @Environment(\.theme) private var theme

    var body: some View {
        Label {
            Text("资料库与听歌数据在本机处理（开启 iCloud 同步时存到你自己的 iCloud），不会上传给开发者或出售。")
        } icon: {
            Image(systemName: "lock.shield")
        }
        .themedFont(.subheadline)
        .foregroundStyle(theme.colors.textSecondary)
        .themedListRowBackground()
    }
}

/// 设置页分组的说明文字（Section 的 footer）。
private struct SettingsSectionFooter: View {
    private let text: LocalizedStringKey
    @Environment(\.theme) private var theme

    init(_ text: LocalizedStringKey) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .themedFont(.footnote)
            .foregroundStyle(theme.colors.textSecondary)
    }
}

/// 设置页的只读“名称 — 值”行。
struct SettingsValueRow: View {
    private let title: Text
    private let value: String
    private let systemImage: String?
    @Environment(\.theme) private var theme

    init(_ titleKey: LocalizedStringKey, value: String, systemImage: String? = nil) {
        self.init(title: Text(titleKey), value: value, systemImage: systemImage)
    }

    init(verbatim title: String, value: String, systemImage: String? = nil) {
        self.init(title: Text(verbatim: title), value: value, systemImage: systemImage)
    }

    private init(title: Text, value: String, systemImage: String?) {
        self.title = title
        self.value = value
        self.systemImage = systemImage
    }

    var body: some View {
        LabeledContent {
            Text(value)
                .foregroundStyle(theme.colors.textSecondary)
                .multilineTextAlignment(.trailing)
        } label: {
            if let systemImage {
                Label {
                    title
                } icon: {
                    Image(systemName: systemImage)
                }
            } else {
                title
            }
        }
        .foregroundStyle(theme.colors.textPrimary)
        .themedFont(.body)
        .themedListRowBackground()
    }
}

/// 设置页可点的行标签：图标 + 名称，可带右侧说明与箭头（切换标签等非推入的行用箭头提示可点）。
struct SettingsNavigationLabel: View {
    private let title: LocalizedStringKey
    private let systemImage: String
    private let detail: String?
    private let showsChevron: Bool
    @Environment(\.theme) private var theme

    init(_ title: LocalizedStringKey, systemImage: String, detail: String? = nil, showsChevron: Bool = false) {
        self.title = title
        self.systemImage = systemImage
        self.detail = detail
        self.showsChevron = showsChevron
    }

    var body: some View {
        if detail == nil, !showsChevron {
            label
        } else {
            HStack(spacing: 8) {
                label
                Spacer(minLength: 8)
                if let detail {
                    Text(detail)
                        .themedFont(.body)
                        .foregroundStyle(theme.colors.textSecondary)
                        .lineLimit(1)
                }
                if showsChevron {
                    Image(systemName: "chevron.forward")
                        .themedFont(.footnote, weight: .semibold)
                        .foregroundStyle(theme.colors.textSecondary)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
        }
    }

    private var label: some View {
        Label(title, systemImage: systemImage)
            .themedFont(.body)
            .foregroundStyle(theme.colors.textPrimary)
    }
}
