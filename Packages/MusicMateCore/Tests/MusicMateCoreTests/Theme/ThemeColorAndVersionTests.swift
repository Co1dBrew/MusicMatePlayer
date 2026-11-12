import Foundation
import Testing
@testable import MusicMateCore

struct RGBAColorTests {
    @Test func parsesSixAndEightDigitHex() throws {
        let orange = try #require(RGBAColor(hex: "#ff8800"))
        #expect(orange.red == 1)
        #expect(orange.green == Double(0x88) / 255)
        #expect(orange.blue == 0)
        #expect(orange.alpha == 1)
        #expect(orange.isOpaque)
        #expect(orange.hexString == "#FF8800")

        let translucent = try #require(RGBAColor(hex: "#11223344"))
        #expect(translucent.alpha == Double(0x44) / 255)
        #expect(!translucent.isOpaque)
        #expect(translucent.hexString == "#11223344")

        // 显式写 FF 的 alpha 与省略相同
        #expect(RGBAColor(hex: "#112233FF") == RGBAColor(hex: "#112233"))
        #expect(RGBAColor(hex: "#112233FF")?.hexString == "#112233")
    }

    @Test(arguments: [
        "FF8800", "#FFF", "#FF880", "#FF88001", "#GG8800", " #FF8800", "#FF8800 ", "＃FF8800", "#ＦＦ8800", "", "#",
    ])
    func rejectsMalformedHex(_ text: String) {
        #expect(RGBAColor(hex: text) == nil)
    }

    @Test func blackAndWhiteContrastIs21() {
        #expect(abs(RGBAColor.contrastRatio(.black, .white) - 21) < 1e-9)
        #expect(RGBAColor.contrastRatio(.white, .black) == RGBAColor.contrastRatio(.black, .white))
        #expect(RGBAColor.contrastRatio(.white, .white) == 1)
        #expect(RGBAColor.black.relativeLuminance == 0)
        #expect(abs(RGBAColor.white.relativeLuminance - 1) < 1e-12)
    }

    @Test func knownContrastValues() throws {
        // WCAG 常用例子：#777777 对白 ≈ 4.48:1（不到 4.5），#767676 是白底上刚好达标的最浅灰
        let gray77 = try #require(RGBAColor(hex: "#777777"))
        let gray76 = try #require(RGBAColor(hex: "#767676"))
        #expect(abs(RGBAColor.contrastRatio(gray77, .white) - 4.478) < 0.001)
        #expect(RGBAColor.contrastRatio(gray77, .white) < 4.5)
        #expect(RGBAColor.contrastRatio(gray76, .white) >= 4.5)
        // 默认主题浅色 accent 与白、黑
        let accent = try #require(RGBAColor(hex: "#5856D6"))
        #expect(String(format: "%.2f", RGBAColor.contrastRatio(.white, accent)) == "5.65")
        #expect(String(format: "%.2f", RGBAColor.contrastRatio(.black, accent)) == "3.72")
    }

    @Test func alphaCompositing() throws {
        let halfBlack = try #require(RGBAColor(hex: "#00000080"))
        let alpha = 128.0 / 255
        let composited = halfBlack.composited(over: .white)
        #expect(composited.alpha == 1)
        #expect(composited.red == 0 * alpha + 1 * (1 - alpha))
        #expect(composited.hexString == "#7F7F7F")

        let red = try #require(RGBAColor(hex: "#FF0000"))
        #expect(red.composited(over: .white) == red)
        let clear = try #require(RGBAColor(hex: "#FF000000"))
        #expect(clear.composited(over: .white) == .white)
        // 背景自身的 alpha 不参与合成
        let translucentWhite = try #require(RGBAColor(hex: "#FFFFFF10"))
        #expect(clear.composited(over: translucentWhite) == .white)

        // 带 alpha 的前景：先合成到背景上再算对比度
        #expect(RGBAColor.contrastRatio(foreground: halfBlack, over: .white) == RGBAColor.contrastRatio(composited, .white))
        #expect(RGBAColor.contrastRatio(foreground: clear, over: .white) == 1)
    }
}

struct SemanticVersionTests {
    @Test func parsesTriples() throws {
        let version = try #require(SemanticVersion("1.2.3"))
        #expect(version == SemanticVersion(major: 1, minor: 2, patch: 3))
        #expect(version.description == "1.2.3")
        // 与 themekit 一致：允许前导 0
        #expect(SemanticVersion("01.002.3") == SemanticVersion(major: 1, minor: 2, patch: 3))
        // 超大段按 Int.max
        #expect(SemanticVersion("99999999999999999999999.0.0")?.major == Int.max)
    }

    @Test(arguments: [
        "1.0", "1.0.0.0", "v1.0.0", "1.0.0-beta", " 1.0.0", "1.0.0 ", "1..0", "", "１.0.0", "1.0.a", ".1.0", "1.0.",
    ])
    func rejectsMalformed(_ text: String) {
        #expect(SemanticVersion(text) == nil)
    }

    @Test func comparesNumerically() {
        let texts = ["0.9.9", "1.0.0", "1.0.1", "1.1.0", "1.9.0", "1.10.0", "2.0.0"]
        let versions = texts.compactMap { SemanticVersion($0) }
        #expect(versions.count == texts.count)
        #expect(versions == versions.sorted())
        #expect(SemanticVersion(major: 1, minor: 10, patch: 0) > SemanticVersion(major: 1, minor: 9, patch: 9))
        #expect(!(SemanticVersion(major: 1, minor: 0, patch: 0) < SemanticVersion(major: 1, minor: 0, patch: 0)))
    }
}
