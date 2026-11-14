import Foundation
import MusicMateCore
import Testing
@testable import MusicMate

@MainActor
struct ThemeCardStateTests {
    /// 导入来源的主题（借用内置 Noir 的 manifest，换 ID 与作者）。
    private func importedTheme(author: String? = "  某作者 ") -> ThemeDefinition {
        var manifest = BuiltInThemes.noir.manifest
        manifest.id = "com.example.theme.cardstate"
        manifest.author = author
        return ThemeDefinition(manifest: manifest, origin: .imported(directory: URL.temporaryDirectory))
    }

    @Test func freeBuiltInThemeIsNeverLocked() {
        let state = ThemeCardState(theme: BuiltInThemes.defaultTheme, activeThemeID: BuiltInThemes.defaultID, isPro: false)
        #expect(!state.requiresPro)
        #expect(!state.isLocked)
        #expect(state.isActive)
        #expect(state.accessibilityLabel.contains("使用中"))
        #expect(!state.accessibilityLabel.contains("需要 Pro"))
    }

    @Test func premiumBuiltInThemeIsLockedOnlyWithoutPro() {
        let locked = ThemeCardState(theme: BuiltInThemes.vinyl, activeThemeID: BuiltInThemes.defaultID, isPro: false)
        #expect(locked.requiresPro)
        #expect(locked.isLocked)
        #expect(!locked.isActive)
        #expect(locked.proFeature == .premiumThemes)
        #expect(locked.layout == .vinyl)
        #expect(locked.accessibilityLabel.hasPrefix(locked.name))
        #expect(locked.accessibilityLabel.contains("黑胶布局"))
        #expect(locked.accessibilityLabel.contains("需要 Pro"))
        #expect(!locked.accessibilityLabel.contains("使用中"))

        let unlocked = ThemeCardState(theme: BuiltInThemes.vinyl, activeThemeID: BuiltInThemes.vinylID, isPro: true)
        #expect(!unlocked.isLocked)
        #expect(unlocked.isActive)
        #expect(!unlocked.accessibilityLabel.contains("需要 Pro"))
    }

    @Test func importedThemeAlwaysRequiresPro() {
        let theme = importedTheme()
        let locked = ThemeCardState(theme: theme, activeThemeID: BuiltInThemes.defaultID, isPro: false)
        #expect(locked.requiresPro)
        #expect(locked.isLocked)
        #expect(!locked.isBuiltIn)
        #expect(locked.proFeature == .importThemes)
        #expect(locked.author == "某作者")
        #expect(locked.accessibilityLabel.contains("作者 某作者"))
        #expect(locked.accessibilityLabel.contains("版本 \(theme.manifest.version.description)"))
        #expect(locked.accessibilityLabel.contains("经典布局"))

        let active = ThemeCardState(theme: theme, activeThemeID: theme.id, isPro: true)
        #expect(!active.isLocked)
        #expect(active.isActive)
    }

    @Test func blankAuthorIsOmitted() {
        let state = ThemeCardState(theme: importedTheme(author: "   "), activeThemeID: BuiltInThemes.defaultID, isPro: true)
        #expect(state.author == nil)
        #expect(!state.accessibilityLabel.contains("作者"))
    }

    @Test(arguments: [
        ("", false),
        ("   ", false),
        ("新名字", true),
        (String(repeating: "名", count: 40), true),
        (String(repeating: "名", count: 41), false),
    ])
    func displayNameValidation(name: String, isValid: Bool) {
        #expect(ThemeText.isValidDisplayName(name) == isValid)
    }

    #if DEBUG_PANEL
    @Test func demoScreenLaunchArguments() {
        #expect(ThemeDemoScreen.fromLaunchArguments(["app", "-MMDemoScreen", "themeCenter"]) == .themeCenter)
        #expect(ThemeDemoScreen.fromLaunchArguments(["app"]) == nil)
        #expect(ThemeDemoScreen.fromLaunchArguments(["app", "-MMDemoScreen"]) == nil)
        #expect(ThemeDemoScreen.parse("iconPicker") == .iconPicker)
        #expect(ThemeDemoScreen.parse("themePreview:app.musicmate.noir") == .themePreview(themeID: "app.musicmate.noir"))
        #expect(ThemeDemoScreen.parse("themePreview:") == nil)
        #expect(ThemeDemoScreen.parse("importReview:/tmp/Noir.mtheme") == .importReview(path: "/tmp/Noir.mtheme"))
        #expect(ThemeDemoScreen.parse("importReview:Noir.mtheme") == nil)
        #expect(ThemeDemoScreen.parse("settings") == nil)
    }
    #endif
}
