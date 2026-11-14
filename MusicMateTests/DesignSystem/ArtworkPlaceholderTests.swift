import Testing
@testable import MusicMate

/// 占位封面渐变：同一 seed 稳定，不同 seed 不同。
struct ArtworkPlaceholderTests {
    @Test func sameSeedGivesSamePalette() {
        #expect(ArtworkPlaceholderPalette(seed: "album-42") == ArtworkPlaceholderPalette(seed: "album-42"))
        #expect(ArtworkPlaceholderPalette(seed: "") == ArtworkPlaceholderPalette(seed: ""))
    }

    @Test func differentSeedsGiveDifferentPalettes() {
        let seeds = ["album-1", "album-2", "album-10", "track-1", "playlist-1", "a", "b", "", "夜色", "夜色 "]
        let palettes = Set(seeds.map(ArtworkPlaceholderPalette.init(seed:)))
        #expect(palettes.count == seeds.count)
        // 相邻 seed 的色相也要拉开，不只是数值上的微小差别。
        let first = ArtworkPlaceholderPalette(seed: "album-1").start.hue
        let second = ArtworkPlaceholderPalette(seed: "album-2").start.hue
        #expect(abs(first - second) > 0.001)
    }

    @Test func hashIsStableAcrossLaunches() {
        // FNV-1a 64 位标准测试向量：不依赖每次启动随机化的 hashValue。
        #expect(ArtworkPlaceholderPalette.stableHash("") == 0xcbf2_9ce4_8422_2325)
        #expect(ArtworkPlaceholderPalette.stableHash("a") == 0xaf63_dc4c_8601_ec8c)
        #expect(ArtworkPlaceholderPalette.stableHash("foobar") == 0x8594_4171_f739_67e8)
    }

    @Test func colorsStayInDesignedRange() {
        for index in 0..<200 {
            let palette = ArtworkPlaceholderPalette(seed: "seed-\(index)")
            for color in [palette.start, palette.end] {
                #expect((0..<1).contains(color.hue))
                #expect((0.45...1).contains(color.saturation))
                #expect((0.5...0.92).contains(color.brightness))
            }
            #expect(palette.end.brightness < palette.start.brightness)
            #expect((0...3).contains(palette.direction))
            #expect(palette.colors.count == 2)
        }
    }
}
