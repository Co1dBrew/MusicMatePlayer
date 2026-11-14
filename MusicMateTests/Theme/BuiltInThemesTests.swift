import MusicMateCore
import Testing
import UIKit
@testable import MusicMate

/// 参数化测试的名字只显示主题 ID。
extension ThemeDefinition: @retroactive CustomTestStringConvertible {
    public var testDescription: String { id }
}

@MainActor
struct BuiltInThemesTests {
    @Test func fiveThemesWithUniqueReservedIDsInFixedOrder() {
        let ids = BuiltInThemes.all.map(\.id)
        #expect(ids == [
            DefaultTheme.id, BuiltInThemes.noirID, BuiltInThemes.vinylID, BuiltInThemes.paperID, BuiltInThemes.neonID,
        ])
        #expect(Set(ids).count == ids.count)
        for theme in BuiltInThemes.all {
            #expect(theme.isBuiltIn)
            #expect(theme.id.hasPrefix(ThemeManifest.reservedIDPrefix))
            #expect(!theme.displayName.isEmpty)
            #expect(BuiltInThemes.definition(id: theme.id) == theme)
        }
    }

    @Test func defaultThemeIsCoreDefault() {
        #expect(BuiltInThemes.defaultTheme.manifest == DefaultTheme.manifest)
        #expect(!BuiltInThemes.defaultTheme.isPremium)
    }

    @Test func freeAndProFlags() {
        let premium = Dictionary(uniqueKeysWithValues: BuiltInThemes.all.map { ($0.id, $0.isPremium) })
        #expect(premium == [
            BuiltInThemes.defaultID: false,
            BuiltInThemes.noirID: false,
            BuiltInThemes.vinylID: true,
            BuiltInThemes.paperID: true,
            BuiltInThemes.neonID: true,
        ])
    }

    @Test(arguments: BuiltInThemes.all)
    func readabilityHasZeroFallbacks(_ theme: ThemeDefinition) throws {
        let report = ThemeValidator.checkReadability(theme.manifest)
        #expect(report.fallbacks.isEmpty, "\(theme.id) 回退了 \(report.fallbacks.map { "\($0.mode)/\($0.role)" })")
        #expect(report.warnings.isEmpty)
        #expect(report.manifest == theme.manifest)
        // 每个声明的模式都写全 10 个角色，不靠默认主题补齐
        for mode in theme.manifest.appearance.declaredModes {
            let declared = try #require(theme.manifest.declaredColors(for: mode))
            #expect(declared.declaredRoles == ThemeColorRole.allCases, "\(theme.id) \(mode)")
            let resolved = ThemeResolver.resolve(theme.manifest, mode: mode)
            #expect(resolved.contrastFallbacks.isEmpty)
            #expect(!resolved.usedModeFallback)
        }
    }

    @Test func layoutsAppearancesTypographyAndIcons() throws {
        let byID = Dictionary(uniqueKeysWithValues: BuiltInThemes.all.map { ($0.id, $0.manifest) })
        let layouts = byID.mapValues(\.layoutId)
        #expect(layouts[BuiltInThemes.vinylID] == .vinyl)
        #expect(layouts.filter { $0.value == .vinyl }.count == 1)
        #expect(byID.mapValues(\.appearance) == [
            BuiltInThemes.defaultID: .auto,
            BuiltInThemes.noirID: .dark,
            BuiltInThemes.vinylID: .auto,
            BuiltInThemes.paperID: .light,
            BuiltInThemes.neonID: .dark,
        ])
        #expect(byID.compactMapValues(\.suggestedAppIconId) == [
            DefaultTheme.id: "default", BuiltInThemes.noirID: "noir", BuiltInThemes.vinylID: "vinyl",
            BuiltInThemes.paperID: "default", BuiltInThemes.neonID: "neon",
        ])
        for manifest in byID.values where manifest.suggestedAppIconId != nil {
            #expect(manifest.presetAppIconId == manifest.suggestedAppIconId)
        }
        let paper = try #require(byID[BuiltInThemes.paperID])
        let neon = try #require(byID[BuiltInThemes.neonID])
        let noir = try #require(byID[BuiltInThemes.noirID])
        let vinyl = try #require(byID[BuiltInThemes.vinylID])
        #expect(paper.typography.fontDesign == .serif)
        #expect(paper.assets.texture != nil)
        #expect(neon.typography.fontDesign == .rounded)
        #expect(neon.motion.preset == .lively)
        #expect(noir.assets.background != nil && noir.assets.texture != nil)
        #expect(vinyl.assets.vinylDisc != nil && vinyl.assets.background != nil)
        #expect(vinyl.lightColors != nil && vinyl.darkColors != nil)
    }

    @Test(arguments: BuiltInThemes.all)
    func tokensWithinSpecRanges(_ theme: ThemeDefinition) {
        let m = theme.manifest
        #expect(TypographyTokens.fontScaleRange.contains(m.typography.fontScale))
        #expect(TypographyTokens.letterSpacingRange.contains(m.typography.letterSpacing))
        #expect(ShapeTokens.cornerRadiusRange.contains(m.shape.cornerRadius))
        #expect(ShapeTokens.artworkRadiusRange.contains(m.shape.artworkRadius))
        #expect(ShapeTokens.borderWidthRange.contains(m.shape.borderWidth))
        #expect(ShapeTokens.shadowRadiusRange.contains(m.shape.shadowRadius))
        #expect(ShapeTokens.shadowOpacityRange.contains(m.shape.shadowOpacity))
        #expect(ShapeTokens.spacingRange.contains(m.shape.spacing))
        #expect(ShapeTokens.artworkScaleRange.contains(m.shape.artworkScale))
        #expect(MotionTokens.intensityRange.contains(m.motion.intensity))
        #expect(MotionTokens.durationRange.contains(m.motion.duration))
        for image in [m.assets.background, m.assets.texture, m.assets.decoration, m.assets.vinylDisc].compactMap({ $0 }) {
            #expect(ThemeImageRef.opacityRange.contains(image.opacity))
            #expect(ThemeFocusPoint.range.contains(image.focus.x) && ThemeFocusPoint.range.contains(image.focus.y))
        }
    }

    /// 引用的图片都是 asset catalog 里真实存在的 `theme-` 图片（顺带验证 asset catalog 编进了 App）。
    @Test(arguments: BuiltInThemes.all)
    func bundleAssetsExistInAssetCatalog(_ theme: ThemeDefinition) {
        for slot in ThemeAssetSlot.allCases {
            switch theme.manifest.assets.source(for: slot) {
            case .bundleAsset(let name):
                #expect(name.hasPrefix("theme-"))
                #expect(UIImage(named: name) != nil, "缺少图片 \(name)")
            case .packageFile(let path):
                Issue.record("内置主题不应引用包内文件：\(path)")
            case nil:
                break
            }
        }
    }

    @Test func vinylDiscIsSquare() throws {
        let image = try #require(UIImage(named: BuiltInThemes.assetName("vinyl", "disc")))
        #expect(image.size.width == image.size.height)
    }
}
