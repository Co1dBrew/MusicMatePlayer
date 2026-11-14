import Foundation
import MusicMateCore
import Testing
import UIKit
@testable import MusicMate

/// 假的系统图标接口：记录每次请求；`failNext` 让下一次请求失败（系统保持原图标）。
@MainActor
private final class FakeIconSetter: IconSetter {
    var supportsAlternateIcons = true
    private(set) var alternateIconName: String?
    private(set) var requests: [String?] = []
    var failNext = false

    init(current: String?) {
        alternateIconName = current
    }

    func setAlternateIconName(_ name: String?) async throws {
        requests.append(name)
        if failNext {
            failNext = false
            throw NSError(domain: NSCocoaErrorDomain, code: 3072)
        }
        alternateIconName = name
    }
}

/// 可变的 Pro 状态（代替 EntitlementStore）。
@MainActor
private final class ProSwitch {
    var isOn: Bool

    init(_ isOn: Bool) {
        self.isOn = isOn
    }
}

/// 临时目录里的 ThemeStore + 假系统接口 + AppIconManager（与 AppEnvironment 一样经 `onThemeApplied` 联动）。
@MainActor
private struct IconHarness {
    let themes: ThemeStore
    let setter: FakeIconSetter
    let pro: ProSwitch
    let icons: AppIconManager

    init(isPro: Bool = true, systemIcon: String? = nil) {
        let directory = URL.temporaryDirectory.appending(path: "AppIconManagerTests/\(UUID().uuidString)", directoryHint: .isDirectory)
        let log = AppLog()
        let themes = ThemeStore(store: JSONFileStore(directory: directory), log: log)
        let setter = FakeIconSetter(current: systemIcon)
        let pro = ProSwitch(isPro)
        self.themes = themes
        self.setter = setter
        self.pro = pro
        icons = AppIconManager(themes: themes, setter: setter, log: log) { pro.isOn }
    }
}

@MainActor
struct AppIconManagerTests {
    // MARK: 预置与打包

    @Test func presetsMatchManifestAndBundle() throws {
        #expect(AppIconOption.presets.map(\.id) == ThemeManifest.presetAppIconIDs)
        let freeIDs = AppIconOption.presets.filter { !$0.isPro }.map(\.id)
        #expect(freeIDs == [ActiveAppearance.defaultIconId])
        // 备用图标已写进 Info.plist（ASSETCATALOG_COMPILER_ALTERNATE_APPICON_NAMES），缩略图已打包。
        let bundleIcons = try #require(Bundle.main.object(forInfoDictionaryKey: "CFBundleIcons") as? [String: Any])
        let alternates = try #require(bundleIcons["CFBundleAlternateIcons"] as? [String: Any])
        #expect(Set(alternates.keys) == Set(AppIconOption.presets.compactMap(\.alternateIconName)))
        for option in AppIconOption.presets {
            #expect(UIImage(named: option.previewImageName) != nil, "缺少缩略图 \(option.previewImageName)")
        }
    }

    // MARK: 手动选择（E2E-04）

    @Test func defaultToAlternateAndBack() async {
        let h = IconHarness()
        #expect(h.icons.currentIconID == "default")
        #expect(await h.icons.setIcon(id: "vinyl") == .changed)
        #expect(h.setter.alternateIconName == "AppIcon-Vinyl")
        #expect(h.icons.currentIconID == "vinyl")
        #expect(h.themes.selectedIconId == "vinyl")
        #expect(await h.icons.setIcon(id: "default") == .changed)
        #expect(h.setter.alternateIconName == nil)
        #expect(h.icons.currentIconID == "default")
        #expect(h.themes.selectedIconId == "default")
        #expect(h.setter.requests == ["AppIcon-Vinyl", nil])
        // 已是目标图标时不再调用系统。
        #expect(await h.icons.setIcon(id: "default") == .unchanged)
        #expect(h.setter.requests.count == 2)
        #expect(h.icons.lastError == nil)
    }

    @Test func failureKeepsCurrentIconAndCanRetry() async throws {
        let h = IconHarness()
        #expect(await h.icons.setIcon(id: "noir") == .changed)
        h.setter.failNext = true
        #expect(await h.icons.setIcon(id: "neon") == .failed)
        #expect(h.setter.alternateIconName == "AppIcon-Noir")
        #expect(h.icons.currentIconID == "noir")
        #expect(h.themes.selectedIconId == "noir")
        let failure = try #require(h.icons.lastError)
        #expect(failure.iconID == "neon")
        #expect(!failure.message.isEmpty)
        #expect(await h.icons.retry() == .changed)
        #expect(h.icons.currentIconID == "neon")
        #expect(h.themes.selectedIconId == "neon")
        #expect(h.icons.lastError == nil)
    }

    @Test func alternateIconsRequirePro() async throws {
        let h = IconHarness(isPro: false)
        let neon = try #require(h.icons.option(withID: "neon"))
        #expect(h.icons.isLocked(neon))
        #expect(await h.icons.setIcon(id: "neon") == .requiresPro)
        #expect(await h.icons.setIcon(id: "unknown") == .unavailable)
        #expect(h.setter.requests.isEmpty)
        #expect(h.icons.currentIconID == "default")
        #expect(h.icons.lastError == nil)
    }

    @Test func restoringDefaultIsAlwaysAllowed() async {
        let h = IconHarness(isPro: false, systemIcon: "AppIcon-Neon")
        // 以系统实际图标为准。
        #expect(h.icons.currentIconID == "neon")
        h.icons.syncWithSystem()
        #expect(h.themes.selectedIconId == "neon")
        #expect(await h.icons.setIcon(id: "default") == .changed)
        #expect(h.setter.alternateIconName == nil)
        #expect(h.themes.selectedIconId == "default")
    }

    // MARK: 图标跟随主题（PRD 6.2）

    @Test func followThemeSwitchesToSuggestedIcon() async {
        let h = IconHarness()
        h.icons.iconFollowsTheme = true
        await h.icons.waitUntilIdle()
        #expect(h.themes.iconMode == .followTheme)
        // 默认主题建议默认图标，当前已是默认：不切换、不提示。
        #expect(h.setter.requests.isEmpty)
        #expect(h.icons.followNotice == nil)
        #expect(h.themes.apply(themeID: BuiltInThemes.neonID))
        await h.icons.waitUntilIdle()
        #expect(h.setter.requests == ["AppIcon-Neon"])
        #expect(h.icons.currentIconID == "neon")
        #expect(h.themes.selectedIconId == "neon")
        #expect(h.icons.followNotice == nil)
        // 换回默认主题（Paper 同理）：图标一并换回默认。
        #expect(h.themes.apply(themeID: DefaultTheme.id))
        await h.icons.waitUntilIdle()
        #expect(h.setter.requests == ["AppIcon-Neon", nil])
        #expect(h.icons.currentIconID == "default")
        // 没有建议图标的主题：保持原图标并提示。
        let plain = ThemeDefinition(
            manifest: ThemeManifest(
                id: "com.example.theme.plain", name: "Plain", appearance: .dark,
                lightColors: nil, darkColors: PartialThemeColors(DefaultTheme.darkColors)
            ),
            origin: .imported(directory: URL.temporaryDirectory.appending(path: "plain", directoryHint: .isDirectory))
        )
        h.themes.register(installed: [plain])
        #expect(h.themes.apply(themeID: plain.id))
        await h.icons.waitUntilIdle()
        #expect(h.setter.requests == ["AppIcon-Neon", nil])
        #expect(h.icons.followNotice == .noSuggestion(themeName: "Plain"))
        #expect(h.icons.lastError == nil)
    }

    @Test func followThemeKeepsIconForUnknownSuggestion() async {
        let h = IconHarness()
        var manifest = ThemeManifest(
            id: "com.example.theme.mystery", name: "Mystery", appearance: .dark,
            lightColors: nil, darkColors: PartialThemeColors(DefaultTheme.darkColors)
        )
        manifest.suggestedAppIconId = "unknown"
        let theme = ThemeDefinition(
            manifest: manifest,
            origin: .imported(directory: URL.temporaryDirectory.appending(path: manifest.id, directoryHint: .isDirectory))
        )
        h.themes.register(installed: [theme])
        #expect(await h.icons.setIcon(id: "noir") == .changed)
        h.icons.iconFollowsTheme = true
        #expect(h.themes.apply(themeID: theme.id))
        await h.icons.waitUntilIdle()
        // 主题照常应用；图标保持原样、有提示、没有错误（E2E-05）。
        #expect(h.themes.activeThemeID == theme.id)
        #expect(h.icons.currentIconID == "noir")
        #expect(h.themes.selectedIconId == "noir")
        #expect(h.setter.requests == ["AppIcon-Noir"])
        #expect(h.icons.lastError == nil)
        #expect(h.icons.followNotice == .notPreset(themeName: theme.displayName))
    }

    @Test func followThemeNeedsProForAlternateIcon() async throws {
        let h = IconHarness(isPro: false)
        h.icons.iconFollowsTheme = true
        // Noir 主题免费，但它建议的 noir 图标需要 Pro。
        #expect(h.themes.apply(themeID: BuiltInThemes.noirID))
        await h.icons.waitUntilIdle()
        #expect(h.setter.requests.isEmpty)
        #expect(h.icons.currentIconID == "default")
        let noir = try #require(h.icons.option(withID: "noir"))
        #expect(h.icons.followNotice == .requiresPro(themeName: h.themes.activeTheme.displayName, iconTitle: noir.title))
        #expect(h.icons.lastError == nil)
    }

    @Test func followOffLeavesIconAlone() async {
        let h = IconHarness()
        #expect(!h.icons.iconFollowsTheme)
        #expect(h.themes.apply(themeID: BuiltInThemes.neonID))
        await h.icons.waitUntilIdle()
        #expect(h.setter.requests.isEmpty)
        #expect(h.icons.currentIconID == "default")
        #expect(h.icons.followNotice == nil)
    }

    @Test func themeApplySucceedsWhenIconChangeFails() async throws {
        let h = IconHarness()
        h.icons.iconFollowsTheme = true
        await h.icons.waitUntilIdle()
        h.setter.failNext = true
        #expect(h.themes.apply(themeID: BuiltInThemes.vinylID))
        await h.icons.waitUntilIdle()
        #expect(h.themes.activeThemeID == BuiltInThemes.vinylID)
        #expect(h.icons.currentIconID == "default")
        #expect(h.themes.selectedIconId == "default")
        #expect(try #require(h.icons.lastError).iconID == "vinyl")
    }

    // MARK: 权益

    @Test func losingProRevertsAlternateIcon() async {
        let h = IconHarness()
        #expect(await h.icons.setIcon(id: "neon") == .changed)
        h.icons.enforceEntitlement(isPro: true)
        await h.icons.waitUntilIdle()
        #expect(h.icons.currentIconID == "neon")
        h.pro.isOn = false
        h.icons.enforceEntitlement(isPro: false)
        await h.icons.waitUntilIdle()
        #expect(h.setter.requests == ["AppIcon-Neon", nil])
        #expect(h.icons.currentIconID == "default")
        #expect(h.themes.selectedIconId == "default")
        // 已是默认图标时不再调用系统。
        h.icons.enforceEntitlement(isPro: false)
        await h.icons.waitUntilIdle()
        #expect(h.setter.requests.count == 2)
    }
}
