import Foundation
import Testing
@testable import MusicMateCore

struct WeatherMappingTests {
    private func expectClose(
        _ actual: Double, _ expected: Double, sourceLocation: SourceLocation = #_sourceLocation
    ) {
        #expect(abs(actual - expected) < 1e-9, "\(actual) ≠ \(expected)", sourceLocation: sourceLocation)
    }

    // MARK: 对照表

    @Test func tableCoversEveryScene() {
        for scene in WeatherScene.allCases {
            let weights = WeatherMapping.genreWeights(for: scene)
            #expect(weights.contains { $0.weight > 0 } && weights.contains { $0.weight < 0 }, "\(scene)")
            #expect(weights.allSatisfy { (-1...1).contains($0.weight) && $0.weight != 0 }, "\(scene)")
            #expect(Set(weights.map(\.genre)).count == weights.count, "\(scene)")

            let terms = WeatherMapping.searchTerms(for: scene)
            #expect((3...5).contains(terms.count), "\(scene)")
            #expect(Set(terms.map(PreferenceProfile.nameKey)).count == terms.count, "\(scene)")
            #expect(terms.allSatisfy { !$0.isEmpty && $0.count <= 16 }, "\(scene)")
            // 中英都有。
            #expect(terms.contains { $0.unicodeScalars.contains { $0.value >= 0x4E00 } }, "\(scene)")
            #expect(terms.contains { $0.unicodeScalars.allSatisfy(\.isASCII) }, "\(scene)")
        }
        #expect(WeatherMapping.searchTerms(for: .rainy).starts(with: ["雨天"]))
        #expect(WeatherMapping.searchTerms(for: .rainy).contains("rainy day"))
    }

    @Test func genreNamesAreUniqueAndMatchedLikeNameKey() {
        let keys = WeatherGenre.allCases.flatMap(\.names).map(PreferenceProfile.nameKey)
        #expect(Set(keys).count == keys.count)

        let common: [(String, WeatherGenre)] = [
            ("Jazz", .jazz), ("爵士乐", .jazz), ("R&B/Soul", .rnbSoul), ("R&B/灵魂乐", .rnbSoul),
            ("Electronic", .electronic), ("电子音乐", .electronic), ("Dance", .dance), ("舞曲", .dance),
            ("Rock", .rock), ("摇滚", .rock), ("Pop", .pop), ("流行", .pop), ("Classical", .classical),
            ("古典", .classical), ("Singer/Songwriter", .singerSongwriter), ("创作歌手", .singerSongwriter),
            ("Soundtrack", .soundtrack), ("原声带", .soundtrack), ("Hip-Hop/Rap", .hipHop), ("嘻哈/说唱", .hipHop),
            ("Alternative", .alternative), ("另类音乐", .alternative), ("Folk", .folk), ("民谣", .folk),
            ("Ambient", .ambient), ("氛围", .ambient), ("Indie", .indie), ("独立", .indie),
        ]
        for (name, genre) in common {
            #expect(WeatherGenre(genreName: name) == genre, "\(name)")
        }
        // 不区分大小写与全半角，忽略首尾空白；笼统流派不在任何组里。
        #expect(WeatherGenre(genreName: "ＪＡＺＺ") == .jazz)
        #expect(WeatherGenre(genreName: "  hip-hop/rap ") == .hipHop)
        #expect(WeatherGenre(genreName: "Music") == nil)
        #expect(WeatherGenre(genreName: "音乐") == nil)
    }

    @Test func tableAffinityAveragesMatchedGroups() {
        #expect(WeatherMapping.tableAffinity(scene: .rainy, genreNames: ["Jazz", "Music"]) == 1)
        #expect(WeatherMapping.tableAffinity(scene: .rainy, genreNames: ["爵士乐", "音乐"]) == 1)
        #expect(WeatherMapping.tableAffinity(scene: .rainy, genreNames: ["Dance"]) == -1)
        #expect(WeatherMapping.tableAffinity(scene: .rainy, genreNames: ["Jazz", "Dance"]) == 0)
        #expect(WeatherMapping.tableAffinity(scene: .rainy, genreNames: ["Jazz", "R&B/Soul"]) == 0.75)
        // 同组只算一次。
        #expect(WeatherMapping.tableAffinity(scene: .rainy, genreNames: ["Jazz", "Vocal Jazz", "Dance"]) == 0)
        // 表里没有的流派、没有流派：0。
        #expect(WeatherMapping.tableAffinity(scene: .rainy, genreNames: ["Pop", "Music"]) == 0)
        #expect(WeatherMapping.tableAffinity(scene: .rainy, genreNames: []) == 0)
        #expect(WeatherMapping.tableAffinity(scene: .sunny, genreNames: ["Pop"]) == 1)
    }

    // MARK: 分数上限

    @Test func adjustmentIsCappedForPositiveNegativeAndZeroScores() {
        let stream = WeatherMappingConfig.sceneStream
        #expect(WeatherMappingConfig.recommendation.maximumAdjustment == 0.2)
        #expect(stream.maximumAdjustment == 0.4)

        // 正分：±20% / ±40%
        expectClose(WeatherMapping.adjustedScore(10, scene: .rainy, genreNames: ["Jazz"]), 12)
        expectClose(WeatherMapping.adjustedScore(10, scene: .rainy, genreNames: ["Dance"]), 8)
        expectClose(WeatherMapping.adjustedScore(10, scene: .rainy, genreNames: ["Jazz"], config: stream), 14)
        expectClose(WeatherMapping.adjustedScore(10, scene: .rainy, genreNames: ["Dance"], config: stream), 6)
        // 负分：幅度按 |原分数|，适合的不那么负，不适合的更负。
        expectClose(WeatherMapping.adjustedScore(-10, scene: .rainy, genreNames: ["Jazz"]), -8)
        expectClose(WeatherMapping.adjustedScore(-10, scene: .rainy, genreNames: ["Dance"]), -12)
        expectClose(WeatherMapping.adjustedScore(-10, scene: .rainy, genreNames: ["Jazz"], config: stream), -6)
        expectClose(WeatherMapping.adjustedScore(-10, scene: .rainy, genreNames: ["Dance"], config: stream), -14)
        // 0 分不变；不在表里的流派不变。
        #expect(WeatherMapping.adjustedScore(0, scene: .rainy, genreNames: ["Jazz"]) == 0)
        #expect(WeatherMapping.adjustedScore(0, scene: .rainy, genreNames: ["Dance"], config: stream) == 0)
        #expect(WeatherMapping.adjustedScore(3, scene: .rainy, genreNames: ["Pop"]) == 3)
    }

    @Test func adjustmentNeverExceedsTheCap() {
        for cap in [0.2, 0.4] {
            for score in [-5.0, -0.3, 0, 0.15, 1, 42] {
                for affinity in stride(from: -2.0, through: 2.0, by: 0.25) {
                    let adjusted = WeatherMapping.adjustedScore(score, affinity: affinity, maximumAdjustment: cap)
                    #expect(abs(adjusted - score) <= abs(score) * cap + 1e-12, "\(score) \(affinity) \(cap)")
                }
            }
        }
        // 上限按 0...1 处理；NaN 亲和度当 0；非有限分数原样返回。
        #expect(WeatherMapping.adjustedScore(10, affinity: 1, maximumAdjustment: 3) == 20)
        #expect(WeatherMapping.adjustedScore(10, affinity: 1, maximumAdjustment: -1) == 10)
        #expect(WeatherMapping.adjustedScore(10, affinity: .nan, maximumAdjustment: 0.2) == 10)
        #expect(WeatherMapping.adjustedScore(-.infinity, affinity: 1, maximumAdjustment: 0.2) == -.infinity)
    }

    // MARK: 用户习惯

    @Test func habitLeadsOnceThereAreEnoughRecords() {
        let habit = WeatherHabit(
            scene: .rainy,
            genrePlayCounts: ["Rock": 20, "ROCK": 4, "Music": 40, "Jazz": 6, "": 9, "Pop": 0],
            artistPlayCounts: ["Mira Solano": 12, "Cora": 3],
            totalRecords: 30
        )
        // 同键合并，空名与非正次数丢掉。
        let key = PreferenceProfile.nameKey
        #expect(habit.genrePlayCounts == [key("Rock"): 24, key("Music"): 40, key("Jazz"): 6])
        #expect(habit.artistPlayCounts == [key("Mira Solano"): 12, key("Cora"): 3])

        // Rock 在雨天对照表里是 0，但用户雨天常听：0.7 × 1 + 0.3 × 0
        expectClose(WeatherMapping.affinity(scene: .rainy, genreNames: ["Rock", "Music"], habit: habit), 0.7)
        // Jazz：习惯 6/24，对照表 1 → 0.7 × 0.25 + 0.3 × 1
        expectClose(WeatherMapping.affinity(scene: .rainy, genreNames: ["Jazz"], habit: habit), 0.475)
        // 艺人：Mira Solano 12/12，流派 Dance 对照表 -1 → 0.7 × 1 + 0.3 × (-1)
        expectClose(
            WeatherMapping.affinity(scene: .rainy, genreNames: ["Dance"], artistName: "mira solano", habit: habit), 0.4
        )
        // 习惯里没有：只剩对照表的三成。
        expectClose(WeatherMapping.affinity(scene: .rainy, genreNames: ["Dance"], habit: habit), -0.3)
        // 笼统流派不参与：只带 "Music" 的歌不因为“雨天常听 Music”得高分。
        expectClose(WeatherMapping.affinity(scene: .rainy, genreNames: ["Music"], habit: habit), 0)
        // 调整分数也走习惯：10 × (1 + 0.2 × 0.7)
        expectClose(WeatherMapping.adjustedScore(10, scene: .rainy, genreNames: ["Rock"], habit: habit), 11.4)
    }

    @Test func habitIsIgnoredBelowThresholdOrForAnotherScene() {
        let few = WeatherHabit(scene: .rainy, genrePlayCounts: ["Rock": 20], artistPlayCounts: [:], totalRecords: 29)
        #expect(WeatherMapping.affinity(scene: .rainy, genreNames: ["Rock"], habit: few) == 0)
        #expect(WeatherMapping.affinity(scene: .rainy, genreNames: ["Jazz"], habit: few) == 1)

        let sunnyHabit = WeatherHabit(
            scene: .sunny, genrePlayCounts: ["Rock": 20], artistPlayCounts: [:], totalRecords: 100
        )
        #expect(WeatherMapping.affinity(scene: .rainy, genreNames: ["Rock"], habit: sunnyHabit) == 0)
        #expect(WeatherMapping.affinity(scene: .rainy, genreNames: ["Jazz"], habit: nil) == 1)

        // 门槛与比重都是参数。
        var config = WeatherMappingConfig()
        config.habitMinimumRecords = 10
        config.habitWeight = 0.5
        expectClose(WeatherMapping.affinity(scene: .rainy, genreNames: ["Rock"], habit: few, config: config), 0.5)
    }

    // MARK: 推荐理由

    @Test func reasonOnlyForStrongPositiveInfluence() {
        #expect(WeatherMapping.reasonText(for: .rainy) == "适合雨天")
        #expect(WeatherMapping.reasonText(for: .windy) == "适合大风天")
        #expect(WeatherScene.allCases.allSatisfy { WeatherMapping.reasonText(for: $0).hasPrefix("适合") })

        // 亲和度 0.5 即加分达到上限的一半：10 分在 ±20% 下加 1 分。
        expectClose(WeatherMapping.adjustedScore(10, affinity: 0.5, maximumAdjustment: 0.2), 11)
        #expect(WeatherMapping.isStronglyInfluenced(affinity: 0.5))
        #expect(!WeatherMapping.isStronglyInfluenced(affinity: 0.49))
        #expect(!WeatherMapping.isStronglyInfluenced(affinity: -1))
        #expect(WeatherMapping.reason(scene: .rainy, affinity: 1) == "适合雨天")
        #expect(WeatherMapping.reason(scene: .rainy, affinity: 0.3) == nil)

        // 门槛设成 0 也不给不受影响的歌写理由。
        var config = WeatherMappingConfig()
        config.reasonMinimumAffinity = 0
        #expect(!WeatherMapping.isStronglyInfluenced(affinity: 0, config: config))
        #expect(WeatherMapping.isStronglyInfluenced(affinity: 0.1, config: config))
    }
}
