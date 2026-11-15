import Foundation
import MusicMateCore
import Testing
@testable import MusicMate

/// 一套临时目录里的 ThemeStore；`relaunch()` 模拟重启（同一目录，新的实例）。
@MainActor
private final class ThemeHarness {
    let directory: URL
    let store: JSONFileStore
    let log = AppLog()
    private(set) var themes: ThemeStore

    init() {
        directory = URL.temporaryDirectory.appending(path: "ThemeStoreTests/\(UUID().uuidString)", directoryHint: .isDirectory)
        store = JSONFileStore(directory: directory)
        themes = ThemeStore(store: store, log: log)
    }

    /// 先写好设置文件再启动。
    convenience init(saved: ActiveAppearance) throws {
        self.init()
        try store.save(saved, forKey: .activeAppearance)
        relaunch()
    }

    /// 先写好原始文件内容再启动。
    convenience init(rawFile: String) throws {
        self.init()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(rawFile.utf8).write(to: directory.appending(path: "activeAppearance.json"))
        relaunch()
    }

    func relaunch() {
        themes = ThemeStore(store: store, log: log)
    }

    var saved: ActiveAppearance? {
        store.load(ActiveAppearance.self, forKey: .activeAppearance)
    }

    var errorCount: Int {
        log.entries().filter { $0.level == .error && $0.category == .theme }.count
    }
}

/// 导入主题（只用颜色）。
private func importedTheme(
    id: String = "com.example.theme.sunset",
    appearance: ThemeAppearance = .dark,
    darkColors: PartialThemeColors? = PartialThemeColors(DefaultTheme.darkColors),
    lightColors: PartialThemeColors? = nil,
    name: String = "Sunset"
) -> ThemeDefinition {
    ThemeDefinition(
        manifest: ThemeManifest(
            id: id, name: name, appearance: appearance, lightColors: lightColors, darkColors: darkColors
        ),
        origin: .imported(directory: URL.temporaryDirectory.appending(path: id, directoryHint: .isDirectory))
    )
}

@MainActor
struct ThemeStoreTests {
    // MARK: 启动与持久化

    @Test func freshInstallUsesDefaultsWithoutWriting() {
        let harness = ThemeHarness()
        let themes = harness.themes
        #expect(themes.activeThemeID == DefaultTheme.id)
        #expect(themes.activeTheme == BuiltInThemes.defaultTheme)
        #expect(themes.appearanceMode == .system)
        #expect(themes.iconMode == .manual)
        #expect(themes.selectedIconId == ActiveAppearance.defaultIconId)
        #expect(themes.themes == BuiltInThemes.all)
        #expect(themes.installedThemes.isEmpty)
        #expect(themes.notice == nil)
        #expect(!harness.store.exists(forKey: .activeAppearance))
        #expect(harness.errorCount == 0)
    }

    @Test func applyAndSettingsRoundTripThroughRelaunch() {
        let harness = ThemeHarness()
        #expect(harness.themes.apply(themeID: BuiltInThemes.noirID))
        harness.themes.setAppearanceMode(.dark)
        harness.themes.iconMode = .followTheme
        harness.themes.selectedIconId = "neon"
        #expect(harness.themes.activeThemeID == BuiltInThemes.noirID)
        #expect(harness.saved == ActiveAppearance(
            themeId: BuiltInThemes.noirID, appearanceMode: .dark, iconMode: .followTheme, selectedIconId: "neon"
        ))

        harness.relaunch()
        let restored = harness.themes
        #expect(restored.activeTheme == BuiltInThemes.noir)
        #expect(restored.appearanceMode == .dark)
        #expect(restored.iconMode == .followTheme)
        #expect(restored.selectedIconId == "neon")
    }

    @Test func applyingUnknownIDFallsBackToDefaultAndLogs() {
        let harness = ThemeHarness()
        harness.themes.apply(themeID: BuiltInThemes.vinylID)
        #expect(!harness.themes.apply(themeID: "com.example.theme.missing"))
        #expect(harness.themes.activeThemeID == DefaultTheme.id)
        #expect(harness.saved?.themeId == DefaultTheme.id)
        #expect(harness.errorCount == 1)
    }

    @Test func corruptFileFallsBackToDefaults() throws {
        let harness = try ThemeHarness(rawFile: "{ not json")
        #expect(harness.themes.activeThemeID == DefaultTheme.id)
        #expect(harness.themes.appearanceMode == .system)
        // JSONFileStore 已把损坏文件隔离
        #expect(!harness.store.exists(forKey: .activeAppearance))
        #expect(harness.errorCount == 1)
    }

    @Test func unknownStoredValuesFallBackToDefaults() throws {
        let harness = try ThemeHarness(rawFile: """
        {"themeId": "app.musicmate.retired", "appearanceMode": "sepia", "iconMode": "spin", "selectedIconId": "rainbow"}
        """)
        let themes = harness.themes
        #expect(themes.activeThemeID == DefaultTheme.id)
        #expect(themes.appearanceMode == .system)
        #expect(themes.iconMode == .manual)
        #expect(themes.selectedIconId == ActiveAppearance.defaultIconId)

        // 下一次保存写入的是规范化后的值
        themes.setAppearanceMode(.light)
        #expect(harness.saved == ActiveAppearance(themeId: DefaultTheme.id, appearanceMode: .light))
    }

    @Test func unknownIconIDIsIgnored() {
        let harness = ThemeHarness()
        harness.themes.selectedIconId = "rainbow"
        #expect(harness.themes.selectedIconId == ActiveAppearance.defaultIconId)
        #expect(!harness.store.exists(forKey: .activeAppearance))
        // 倒序：最后才回到当前值 "default"，每次都是真正的修改
        for icon in ThemeManifest.presetAppIconIDs.reversed() {
            harness.themes.selectedIconId = icon
            #expect(harness.saved?.selectedIconId == icon)
        }
    }

    @Test func forceDefaultThemeKeepsOtherSettings() {
        let harness = ThemeHarness()
        harness.themes.apply(themeID: BuiltInThemes.neonID)
        harness.themes.setAppearanceMode(.light)
        harness.themes.selectedIconId = "neon"
        harness.themes.forceDefaultTheme()
        #expect(harness.themes.activeThemeID == DefaultTheme.id)
        #expect(harness.saved == ActiveAppearance(themeId: DefaultTheme.id, appearanceMode: .light, selectedIconId: "neon"))
    }

    // MARK: 外观策略 × 主题声明模式

    @Test(arguments: [AppearanceMode.system, .light, .dark])
    func effectiveModeFollowsPolicyThenThemeThenSystem(policy: AppearanceMode) throws {
        let harness = ThemeHarness()
        harness.themes.setAppearanceMode(policy)
        // paper = light、noir = dark、vinyl = auto
        for themeID in [BuiltInThemes.paperID, BuiltInThemes.noirID, BuiltInThemes.vinylID] {
            harness.themes.apply(themeID: themeID)
            let appearance = harness.themes.activeTheme.manifest.appearance
            for systemIsDark in [false, true] {
                let expected: ThemeColorMode = switch (policy, appearance) {
                case (.light, _): .light
                case (.dark, _): .dark
                case (.system, .light): .light
                case (.system, .dark): .dark
                case (.system, .auto): systemIsDark ? .dark : .light
                }
                let tokens = harness.themes.resolvedTokens(systemIsDark: systemIsDark)
                let context = "\(policy) \(themeID) systemIsDark=\(systemIsDark)"
                #expect(tokens.mode == expected, "\(context)")
                #expect(tokens.themeId == themeID)
                let declared = appearance.declaredModes.contains(expected)
                #expect(tokens.usedModeFallback == !declared, "\(context)")
                if declared {
                    let manifestColors = try #require(harness.themes.activeTheme.manifest.declaredColors(for: expected))
                    #expect(PartialThemeColors(tokens.colors) == manifestColors, "\(context)")
                    #expect(tokens.assets == harness.themes.activeTheme.manifest.assets)
                } else {
                    // 主题没声明这个模式：整套用默认主题颜色，不显示背景图与纹理
                    #expect(tokens.colors == DefaultTheme.colors(for: expected), "\(context)")
                    #expect(tokens.assets.background == nil && tokens.assets.texture == nil)
                }
            }
        }
    }

    @Test func previewResolvesWithoutChangingActiveTheme() {
        let harness = ThemeHarness()
        harness.themes.setAppearanceMode(.dark)
        let preview = harness.themes.resolvedTokens(for: BuiltInThemes.vinyl, systemIsDark: false)
        #expect(preview.themeId == BuiltInThemes.vinylID)
        #expect(preview.mode == .dark)
        #expect(preview.layoutId == .vinyl)
        #expect(harness.themes.activeThemeID == DefaultTheme.id)
        #expect(harness.saved?.themeId == DefaultTheme.id)
    }

    // MARK: 已导入主题

    @Test func importedThemeResolvesWithReadabilityFallback() throws {
        // 深色主题的正文颜色几乎和背景一样黑：必须回退
        var colors = PartialThemeColors(DefaultTheme.darkColors)
        colors.textPrimary = RGBAColor(red: 0.1, green: 0.1, blue: 0.1)
        let theme = importedTheme(darkColors: colors)
        let harness = ThemeHarness()
        harness.themes.register(installed: [theme])
        #expect(harness.themes.apply(themeID: theme.id))

        let report = ThemeValidator.checkReadability(theme.manifest)
        let fixed = try #require(report.manifest.darkColors?.textPrimary)
        let tokens = harness.themes.resolvedTokens(systemIsDark: true)
        #expect(tokens.colors.textPrimary == fixed)
        #expect(RGBAColor.contrastRatio(tokens.colors.textPrimary, tokens.colors.background) >= 4.5)
        #expect(tokens.contrastFallbacks.map(\.role) == [.textPrimary])
        #expect(tokens == ThemeResolver.resolve(theme.manifest, policy: .system, systemIsDark: true))
    }

    @Test func registerIgnoresBuiltInsAndDuplicates() {
        let harness = ThemeHarness()
        let sunset = importedTheme()
        let impostor = importedTheme(id: BuiltInThemes.noirID)
        harness.themes.register(installed: [sunset, importedTheme(name: "Copy"), BuiltInThemes.paper, impostor])
        #expect(harness.themes.installedThemes == [sunset])
        #expect(harness.themes.themes == BuiltInThemes.all + [sunset])
        #expect(harness.themes.theme(withID: BuiltInThemes.noirID) == BuiltInThemes.noir)
        #expect(harness.errorCount == 1)
    }

    @Test func storedImportedThemeIsRestoredOnceRegistered() throws {
        let sunset = importedTheme()
        let harness = try ThemeHarness(saved: ActiveAppearance(themeId: sunset.id, appearanceMode: .dark))
        // ThemeLibrary 还没加载：先按默认主题渲染，但保留用户的选择
        #expect(harness.themes.activeThemeID == DefaultTheme.id)
        harness.themes.setAppearanceMode(.light)
        #expect(harness.saved?.themeId == sunset.id)

        harness.themes.register(installed: [sunset])
        #expect(harness.themes.activeTheme == sunset)

        // 重命名后换成新的定义
        var renamed = sunset
        renamed.localizedName = "Dusk"
        harness.themes.register(installed: [renamed])
        #expect(harness.themes.activeTheme.displayName == "Dusk")

        // 被删除：切回默认主题并保存
        harness.themes.register(installed: [])
        #expect(harness.themes.activeThemeID == DefaultTheme.id)
        #expect(harness.saved?.themeId == DefaultTheme.id)
    }

    @Test func storedImportedThemeMissingFromLibraryFallsBack() throws {
        let harness = try ThemeHarness(saved: ActiveAppearance(themeId: "com.example.theme.gone"))
        harness.themes.register(installed: [importedTheme()])
        #expect(harness.themes.activeThemeID == DefaultTheme.id)
        #expect(harness.saved?.themeId == DefaultTheme.id)
    }

    // MARK: Pro 门控

    @Test func lockMatrix() {
        let themes = ThemeHarness().themes
        let imported = importedTheme()
        for theme in BuiltInThemes.all {
            #expect(!themes.isLocked(theme, isPro: true))
            #expect(themes.isLocked(theme, isPro: false) == theme.isPremium)
        }
        #expect(themes.isLocked(imported, isPro: false))
        #expect(!themes.isLocked(imported, isPro: true))
    }

    @Test func enforceEntitlementRevertsLockedThemeWithNotice() {
        let harness = ThemeHarness()
        harness.themes.apply(themeID: BuiltInThemes.vinylID)
        harness.themes.setAppearanceMode(.dark)

        harness.themes.enforceEntitlement(isPro: true)
        #expect(harness.themes.activeThemeID == BuiltInThemes.vinylID)
        #expect(harness.themes.notice == nil)

        harness.themes.enforceEntitlement(isPro: false)
        #expect(harness.themes.activeThemeID == DefaultTheme.id)
        #expect(harness.themes.notice == .proThemeRevoked(themeName: BuiltInThemes.vinyl.displayName))
        #expect(harness.themes.notice?.message.contains(BuiltInThemes.vinyl.displayName) == true)
        #expect(harness.saved == ActiveAppearance(themeId: DefaultTheme.id, appearanceMode: .dark, revertedThemeId: BuiltInThemes.vinylID))

        harness.themes.dismissNotice()
        #expect(harness.themes.notice == nil)
    }

    @Test func regainingEntitlementRestoresTheRevertedTheme() throws {
        let harness = ThemeHarness()
        var applied: [String] = []
        harness.themes.onThemeApplied = { applied.append($0.id) }
        harness.themes.apply(themeID: BuiltInThemes.vinylID)
        applied.removeAll()

        // StoreKit 一时没返回交易：切回默认；之后权益恢复：换回原主题，提示撤掉，图标跟随照常触发。
        harness.themes.enforceEntitlement(isPro: false)
        #expect(harness.themes.activeThemeID == DefaultTheme.id)
        harness.themes.enforceEntitlement(isPro: true)
        #expect(harness.themes.activeThemeID == BuiltInThemes.vinylID)
        #expect(harness.themes.notice == nil)
        #expect(applied == [BuiltInThemes.vinylID])
        #expect(harness.saved == ActiveAppearance(themeId: BuiltInThemes.vinylID))

        // 记录跨启动保留：上次启动被切走，这次启动核对到 Pro 时还原。
        harness.themes.enforceEntitlement(isPro: false)
        let relaunched = try ThemeHarness(saved: try #require(harness.saved))
        #expect(relaunched.themes.activeThemeID == DefaultTheme.id)
        relaunched.themes.enforceEntitlement(isPro: true)
        #expect(relaunched.themes.activeThemeID == BuiltInThemes.vinylID)
    }

    @Test func regainingEntitlementDoesNotOverrideTheUsersOwnChoice() {
        let harness = ThemeHarness()
        harness.themes.apply(themeID: BuiltInThemes.vinylID)
        harness.themes.enforceEntitlement(isPro: false)
        // 被切走之后用户自己选了别的主题：权益恢复时不再换回去。
        harness.themes.apply(themeID: BuiltInThemes.noirID)
        harness.themes.enforceEntitlement(isPro: true)
        #expect(harness.themes.activeThemeID == BuiltInThemes.noirID)
        #expect(harness.saved?.revertedThemeId == nil)
    }

    @Test func enforceEntitlementKeepsFreeTheme() {
        let harness = ThemeHarness()
        harness.themes.apply(themeID: BuiltInThemes.noirID)
        harness.themes.enforceEntitlement(isPro: false)
        #expect(harness.themes.activeThemeID == BuiltInThemes.noirID)
        #expect(harness.themes.notice == nil)
    }

    @Test func enforceEntitlementRevertsImportedThemeAndDropsPendingSelection() throws {
        let sunset = importedTheme()
        let active = ThemeHarness()
        active.themes.register(installed: [sunset])
        active.themes.apply(themeID: sunset.id)
        active.themes.enforceEntitlement(isPro: false)
        #expect(active.themes.activeThemeID == DefaultTheme.id)
        #expect(active.themes.notice == .proThemeRevoked(themeName: "Sunset"))

        // 启动时选中的导入主题还没注册就失去了 Pro：注册后也不再恢复
        let pending = try ThemeHarness(saved: ActiveAppearance(themeId: sunset.id))
        pending.themes.enforceEntitlement(isPro: false)
        #expect(pending.saved?.themeId == DefaultTheme.id)
        pending.themes.register(installed: [sunset])
        #expect(pending.themes.activeThemeID == DefaultTheme.id)
    }
}
