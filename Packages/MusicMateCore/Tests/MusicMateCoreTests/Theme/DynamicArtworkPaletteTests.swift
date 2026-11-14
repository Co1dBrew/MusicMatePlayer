import Foundation
import Testing
@testable import MusicMateCore

@Suite("动态封面配色")
struct DynamicArtworkPaletteTests {
    /// 明黄（浅色背景上对比度不足）、深蓝紫（深色背景上不足）、红、绿。
    private static let seeds: [RGBAColor] = [
        RGBAColor(red: 1, green: 0.88, blue: 0.29),
        RGBAColor(red: 0.12, green: 0.05, blue: 0.45),
        RGBAColor(red: 0.85, green: 0.2, blue: 0.25),
        RGBAColor(red: 0.1, green: 0.6, blue: 0.4),
    ]

    private static func ratio(_ foreground: RGBAColor, _ backdrop: RGBAColor) -> Double {
        RGBAColor.contrastRatio(foreground: foreground, over: backdrop)
    }

    @Test("派生结果满足 v1 对比度要求", arguments: ThemeColorMode.allCases)
    func derivedColorsAreReadable(mode: ThemeColorMode) {
        let base = DefaultTheme.colors(for: mode)
        #expect(DynamicArtworkPalette.meetsRequirements(base))
        for seed in Self.seeds {
            let derived = DynamicArtworkPalette.colors(base: base, artworkColor: seed)
            #expect(DynamicArtworkPalette.meetsRequirements(derived))
            #expect(Self.ratio(derived.accent, derived.background) >= 3)
            #expect(Self.ratio(derived.progress, derived.background) >= 3)
            #expect(Self.ratio(derived.onAccent, derived.accent) >= 4.5)
            #expect(derived.accent != base.accent, "彩色封面应当改变 accent（\(seed)，\(mode)）")
        }
    }

    @Test("语义色与表面色不变，背景只有轻微色调", arguments: ThemeColorMode.allCases)
    func semanticColorsUnchanged(mode: ThemeColorMode) {
        let base = DefaultTheme.colors(for: mode)
        for seed in Self.seeds {
            let derived = DynamicArtworkPalette.colors(base: base, artworkColor: seed)
            #expect(derived.textPrimary == base.textPrimary)
            #expect(derived.textSecondary == base.textSecondary)
            #expect(derived.danger == base.danger)
            #expect(derived.onAccent == base.onAccent)
            #expect(derived.surface == base.surface)
            #expect(derived.surfaceSecondary == base.surfaceSecondary)
            #expect(derived.separator == base.separator)
            let tint = DynamicArtworkPalette.backgroundTintAmount + 1e-9
            #expect(abs(derived.background.red - base.background.red) <= tint)
            #expect(abs(derived.background.green - base.background.green) <= tint)
            #expect(abs(derived.background.blue - base.background.blue) <= tint)
        }
    }

    @Test("达标的封面色直接使用；不达标时只调明度")
    func adjustsLightnessOnlyWhenNeeded() throws {
        let base = DefaultTheme.colors(for: .light)
        let deepRed = RGBAColor(red: 0.6, green: 0.05, blue: 0.1)
        #expect(DynamicArtworkPalette.colors(base: base, artworkColor: deepRed).accent == deepRed)

        let yellow = Self.seeds[0]
        #expect(Self.ratio(yellow, base.background) < 3)
        let accent = DynamicArtworkPalette.colors(base: base, artworkColor: yellow).accent
        #expect(accent != yellow)
        #expect(abs(accent.hsl.hue - yellow.hsl.hue) < 0.001)
        #expect(abs(accent.hsl.saturation - yellow.hsl.saturation) < 0.001)
        #expect(accent.hsl.lightness < yellow.hsl.lightness)
        #expect(DynamicArtworkPalette.lightnessRange.contains(accent.hsl.lightness))
    }

    @Test("调整明度仍不达标时保持主题原值")
    func fallsBackWhenNoLightnessWorks() {
        // 中灰背景 + 中灰 onAccent：accent 要同时对背景 ≥ 3、被 onAccent ≥ 4.5，只有近乎纯白 / 纯黑才行。
        let gray = RGBAColor(hex: "#767676")!
        let base = ThemeColors(
            background: gray, surface: gray, surfaceSecondary: gray,
            textPrimary: .white, textSecondary: .white, accent: .white, progress: .white,
            separator: .white, danger: .white, onAccent: gray
        )
        #expect(DynamicArtworkPalette.meetsRequirements(base))
        let derived = DynamicArtworkPalette.colors(base: base, artworkColor: RGBAColor(red: 0.85, green: 0.2, blue: 0.25))
        #expect(derived.accent == base.accent)
        #expect(derived.progress != base.progress, "progress 只要求对背景 ≥ 3，可以派生")
        #expect(Self.ratio(derived.progress, derived.background) >= 3)
        #expect(DynamicArtworkPalette.meetsRequirements(derived))
    }

    @Test("灰阶封面不派生")
    func grayscaleArtworkKeepsTheme() {
        for mode in ThemeColorMode.allCases {
            let base = DefaultTheme.colors(for: mode)
            #expect(DynamicArtworkPalette.colors(base: base, artworkColor: RGBAColor(red: 0.5, green: 0.5, blue: 0.5)) == base)
            #expect(DynamicArtworkPalette.colors(base: base, artworkColor: RGBAColor(red: 0.2, green: 0.2, blue: 0.22)) == base)
        }
    }

    @Test("HSL 往返")
    func hslRoundTrip() {
        for color in Self.seeds + [.white, .black, RGBAColor(red: 0.3, green: 0.3, blue: 0.3)] {
            let hsl = color.hsl
            let back = RGBAColor(hue: hsl.hue, saturation: hsl.saturation, lightness: hsl.lightness)
            #expect(abs(back.red - color.red) < 1e-9)
            #expect(abs(back.green - color.green) < 1e-9)
            #expect(abs(back.blue - color.blue) < 1e-9)
        }
    }
}
