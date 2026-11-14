import Foundation
import Testing
@testable import MusicMateCore

private typealias S = ThemeTestSupport

struct DefaultThemeTests {
    @Test func identity() {
        #expect(DefaultTheme.id == "app.musicmate.default")
        #expect(DefaultTheme.manifest.id == ActiveAppearance.defaultThemeId)
        #expect(DefaultTheme.manifest.appearance == .auto)
        #expect(DefaultTheme.manifest.lightColors == PartialThemeColors(DefaultTheme.lightColors))
        #expect(DefaultTheme.manifest.darkColors == PartialThemeColors(DefaultTheme.darkColors))
        #expect(DefaultTheme.colors(for: .light) == DefaultTheme.lightColors)
        #expect(DefaultTheme.colors(for: .dark) == DefaultTheme.darkColors)
        #expect(ThemeManifestParser.hasReservedPrefix(DefaultTheme.id))
        #expect(ThemeManifestParser.isValidIDFormat(DefaultTheme.id))
        #expect(DefaultTheme.definition.origin == .builtIn)
        #expect(DefaultTheme.definition.isBuiltIn)
        #expect(!DefaultTheme.definition.isPremium)
        #expect(DefaultTheme.definition.id == DefaultTheme.id)
    }

    @Test func passesEveryReadabilityCheck() {
        let report = ThemeValidator.checkReadability(DefaultTheme.manifest)
        #expect(report.isFullyReadable)
        #expect(report.warnings.isEmpty)
        #expect(report.manifest == DefaultTheme.manifest)
        for mode in ThemeColorMode.allCases {
            // 全部用默认值、onAccent 自动计算时，也和附录 A 完全一样且无回退
            let evaluation = ThemeValidator.evaluate(mode: mode, declared: PartialThemeColors())
            #expect(evaluation.fallbacks.isEmpty)
            #expect(evaluation.colors == DefaultTheme.colors(for: mode))
            #expect(evaluation.sources[.onAccent] == .computed)
            #expect(evaluation.sources[.background] == .defaultTheme)
        }
    }

    @Test func definitionDisplayName() {
        var definition = ThemeDefinition(
            manifest: DefaultTheme.manifest,
            origin: .imported(directory: URL(filePath: "/tmp/themes/x")),
            isPremium: true
        )
        #expect(definition.displayName == DefaultTheme.name)
        #expect(!definition.isBuiltIn)
        definition.localizedName = ""
        #expect(definition.displayName == DefaultTheme.name)
        definition.localizedName = "我的主题"
        #expect(definition.displayName == "我的主题")
    }
}

struct ThemeValidatorTests {
    private func manifest(
        appearance: ThemeAppearance = .light,
        light: PartialThemeColors? = nil,
        dark: PartialThemeColors? = nil
    ) -> ThemeManifest {
        ThemeManifest(id: "com.example.theme.test", name: "Test", appearance: appearance, lightColors: light, darkColors: dark)
    }

    @Test func requirementsAndOrder() {
        #expect(ThemeValidator.fallbackOrder == [.textPrimary, .textSecondary, .accent, .progress, .danger, .onAccent])
        #expect(ThemeValidator.requirements(for: .textPrimary) == [
            ContrastRequirement(backdrop: .background, minimum: 4.5),
            ContrastRequirement(backdrop: .surface, minimum: 4.5),
        ])
        #expect(ThemeValidator.requirements(for: .onAccent) == [ContrastRequirement(backdrop: .accent, minimum: 4.5)])
        #expect(ThemeValidator.requirements(for: .separator).isEmpty)
    }

    /// 默认主题的值也不达标时取黑/白中更好者；没声明的颜色（默认值）同样要检查。
    @Test func fallsBackToBlackOrWhite() throws {
        let report = ThemeValidator.checkReadability(manifest(light: S.colors([
            .background: "#595959",
            .surface: "#595959",
            .textPrimary: "#808080",
            .textSecondary: "#FFFFFF",
            .accent: "#FFFFFF",
        ])))
        #expect(report.fallbacks.map(\.role) == [.textPrimary, .progress, .danger])
        let textPrimary = try #require(report.fallbacks.first)
        #expect(textPrimary.method == .blackOrWhite)
        #expect(textPrimary.newColor == .white)
        #expect(textPrimary.originalSource == .declared)
        #expect(textPrimary.resolved)
        #expect(String(format: "%.2f", textPrimary.minRatioAfter) == "7.00")
        for fallback in report.fallbacks.dropFirst() {
            #expect(fallback.originalSource == .defaultTheme)
            #expect(fallback.originalColor == DefaultTheme.lightColors[fallback.role])
            #expect(fallback.method == .blackOrWhite)
            #expect(fallback.newColor == .white)
        }
        #expect(report.warnings.map(\.code) == [.contrastFallback, .contrastFallback, .contrastFallback])
        #expect(report.warnings[1] == ThemeWarning(
            code: .contrastFallback,
            path: "tokens.progress",
            detail: "浅色模式 progress #5856D6（未声明，默认主题值） 与 background 1.24:1（要求 ≥ 3.0），App 会回退为 #FFFFFF（黑/白中对比度更高者），回退后最低对比度 7.00:1。"
        ))
        // 只改写发生回退的角色；没声明的 separator 等保持 nil
        let adjusted = try #require(report.manifest.lightColors)
        #expect(adjusted.textPrimary == .white)
        #expect(adjusted.progress == .white)
        #expect(adjusted.danger == .white)
        #expect(adjusted.separator == nil)
        #expect(adjusted.onAccent == nil)
        // 对回退后的 manifest 再查一次：不再回退
        #expect(ThemeValidator.checkReadability(report.manifest).isFullyReadable)
    }

    /// background 与 surface 一亮一暗：黑白都不达标，取白（相等时取白）并报 contrastUnresolved。
    @Test func unresolvedContrast() throws {
        let report = ThemeValidator.checkReadability(manifest(light: S.colors([
            .background: "#FFFFFF",
            .surface: "#000000",
            .textPrimary: "#808080",
            .textSecondary: "#808080",
            .accent: "#5856D6",
        ])))
        #expect(report.hasUnresolvedContrast)
        let textPrimary = try #require(report.fallbacks.first)
        #expect(textPrimary.role == .textPrimary)
        #expect(textPrimary.method == .blackOrWhite)
        #expect(textPrimary.newColor == .white)
        #expect(!textPrimary.resolved)
        #expect(textPrimary.minRatioAfter == 1)
        #expect(report.warnings.prefix(2).map(\.code) == [.contrastFallback, .contrastUnresolved])
        #expect(report.warnings[1] == ThemeWarning(
            code: .contrastUnresolved,
            path: "tokens.textPrimary",
            detail: "浅色模式 textPrimary 回退为 #FFFFFF 后仍不达标（最低 1.00:1）：background 与 surface 明暗差太大，请调整这两个背景色。"
        ))
    }

    /// 回退按顺序进行，后面的检查使用前面回退后的值：onAccent 对照的是回退后的 accent。
    @Test func laterChecksUseEarlierFallbacks() throws {
        let base: KeyValuePairs<ThemeColorRole, String> = [
            .background: "#FFFFFF",
            .surface: "#F2F2F7",
            .textPrimary: "#000000",
            .textSecondary: "#6C6C70",
            .accent: "#FFFF00",
        ]
        var declared = S.colors(base)
        declared.onAccent = .black  // 黑字在黄色上没问题，但在回退后的 #5856D6 上不够
        let report = ThemeValidator.checkReadability(manifest(light: declared))
        #expect(report.fallbacks.map(\.role) == [.accent, .onAccent])
        let accent = try #require(report.fallbacks.first)
        #expect(accent.newColor == S.color("#5856D6"))
        #expect(accent.method == .defaultTheme)
        let onAccent = try #require(report.fallbacks.last)
        #expect(onAccent.failedPairs.map(\.backdrop) == [.accent])
        #expect(onAccent.failedPairs.first?.backdropColor == S.color("#5856D6"))
        #expect(onAccent.newColor == .white)
        #expect(onAccent.method == .defaultTheme)

        // 没声明 onAccent：按回退后的 accent 计算（对黄色会选黑，对 #5856D6 选白），不产生回退
        let computed = ThemeResolver.resolve(manifest(light: S.colors(base)), mode: .light)
        #expect(computed.colors.accent == S.color("#5856D6"))
        #expect(computed.colors.onAccent == .white)
        #expect(computed.contrastFallbacks.map(\.role) == [.accent])
    }

    /// 带 alpha 的 background 先合成到模式底色（浅色白、深色黑），surface 再合成到 background 上。
    @Test func translucentBackgroundsUseTheModeBase() throws {
        let colors = S.colors([
            .background: "#00000080",
            .surface: "#FFFFFF00",
            .textPrimary: "#000000",
            .textSecondary: "#000000",
            .accent: "#000000",
        ])
        let light = ThemeValidator.evaluate(mode: .light, declared: colors)
        #expect(!light.fallbacks.contains { $0.role == .textPrimary })
        let dark = ThemeValidator.evaluate(mode: .dark, declared: colors)
        let textPrimary = try #require(dark.fallbacks.first)
        #expect(textPrimary.role == .textPrimary)
        #expect(textPrimary.failedPairs.map(\.backdropColor) == [.black, .black])
        #expect(textPrimary.newColor == .white)

        // 浅色：半透明黑叠白 = #7F7F7F，透明 surface 等于 background
        let lightAccent = ThemeValidator.evaluate(mode: .light, declared: {
            var c = colors
            c.accent = S.color("#808080")
            return c
        }())
        let accent = try #require(lightAccent.fallbacks.first { $0.role == .accent })
        #expect(accent.failedPairs.first?.backdropColor.hexString == "#7F7F7F")
    }

    /// checkReadability 的警告路径：auto 主题深色模式里与浅色不同的值视为来自 darkTokens。
    @Test func darkTokenPaths() throws {
        let light = S.colors([
            .background: "#FFFFFF", .surface: "#F2F2F7", .textPrimary: "#000000", .textSecondary: "#6C6C70", .accent: "#5856D6",
        ])
        var dark = DefaultTheme.manifest.darkColors ?? PartialThemeColors()
        dark.textPrimary = S.color("#222222")
        let report = ThemeValidator.checkReadability(manifest(appearance: .auto, light: light, dark: dark))
        #expect(report.fallbacks.map(\.role) == [.textPrimary])
        #expect(report.warnings.map(\.path) == ["darkTokens.textPrimary"])
        #expect(report.warnings.first?.detail.hasPrefix("深色模式 textPrimary #222222（darkTokens） 与 background") == true)
        #expect(report.manifest.darkColors?.textPrimary == .white)
        #expect(report.manifest.lightColors == light)

        // 导入流程（diagnose）知道确切来源
        let json = S.manifest(["darkTokens": "{\"textPrimary\": \"#222222\", \"background\": \"#000000\"}"])
        let diagnosis = S.diagnose(json)
        #expect(diagnosis.warnings.map(\.code) == [.contrastFallback])
        #expect(diagnosis.warnings.first?.path == "darkTokens.textPrimary")
    }

    /// 必填颜色有错时不做可读性检查（与 themekit 一致）；其他错误不影响可读性检查。
    @Test func readabilityRunsOnlyWithValidRequiredColors() {
        let lowContrast = S.tokens(["textPrimary": S.quoted("#111111")])
        let otherError = S.diagnose(S.manifest(["tokens": lowContrast, "version": S.quoted("1")]))
        #expect(otherError.errors.map(\.code) == [.manifestInvalid])
        #expect(otherError.warnings.map(\.code) == [.contrastFallback, .contrastFallback])

        let tokenError = S.diagnose(S.manifest(["tokens": S.tokens(["textPrimary": S.quoted("#111111"), "accent": nil])]))
        #expect(tokenError.errors.map(\.code) == [.missingRequiredToken])
        #expect(tokenError.fallbacks.isEmpty)
        #expect(tokenError.warnings.isEmpty)
    }
}
