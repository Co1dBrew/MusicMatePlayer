import Foundation
import Testing
@testable import MusicMateCore

/// Rules 测试共用的夹具。
enum RulesFixture {
    /// 2027-01-15T08:00:00Z。存储只到秒，测试一律用整秒时间。
    static let now = Date(timeIntervalSince1970: 1_800_000_000)

    static func daysAgo(_ days: Double) -> Date {
        now.addingTimeInterval(-days * 86_400)
    }

    /// 资料库曲目引用 `i.<n>`，可附带 catalogId / ISRC。
    static func ref(_ n: Int, catalog: String? = nil, isrc: String? = nil) -> TrackRef {
        TrackRef(libraryId: "i.\(n)", catalogId: catalog, isrc: isrc)!
    }

    static func track(
        _ n: Int,
        artist: String = "Artist",
        genres: [String] = ["Pop"],
        added: Date? = nil,
        lastPlayed: Date? = nil,
        playCount: Int? = nil
    ) -> RuleTrack {
        RuleTrack(
            ref: ref(n), title: "Song \(n)", artistName: artist, albumTitle: nil, genreNames: genres,
            libraryAddedDate: added, lastPlayedDate: lastPlayed, playCount: playCount, duration: 200
        )
    }

    /// 每个用例独立的临时目录，不预先创建；调用方用 `defer` 删除。
    static func makeTemporaryDirectory() -> URL {
        URL.temporaryDirectory
            .appending(path: "MusicMateRulesTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    }
}

struct RulePredicateTests {
    private typealias F = RulesFixture
    private let now = RulesFixture.now

    // MARK: - 流派

    @Test func genreEqualsNotEqualsContains() {
        let pop = RulePredicate.genre(.equals, "Pop")
        #expect(pop.evaluate(F.track(1, genres: ["Rock", "pop"]), now: now) == .match)
        #expect(pop.evaluate(F.track(1, genres: ["Rock"]), now: now) == .noMatch)
        #expect(pop.evaluate(F.track(1, genres: []), now: now) == .unknown)

        let notPop = RulePredicate.genre(.notEquals, "Pop")
        #expect(notPop.evaluate(F.track(1, genres: ["Rock"]), now: now) == .match)
        #expect(notPop.evaluate(F.track(1, genres: ["Rock", "ＰＯＰ"]), now: now) == .noMatch)
        #expect(notPop.evaluate(F.track(1, genres: []), now: now) == .unknown)

        let rock = RulePredicate.genre(.contains, "rock")
        #expect(rock.evaluate(F.track(1, genres: ["Hard Rock"]), now: now) == .match)
        #expect(rock.evaluate(F.track(1, genres: ["Jazz"]), now: now) == .noMatch)
        #expect(rock.evaluate(F.track(1, genres: ["  ", ""]), now: now) == .unknown)
    }

    // MARK: - 艺人

    @Test func artistIsCaseAndWidthInsensitive() {
        let swift = RulePredicate.artist(.equals, "taylor swift")
        #expect(swift.evaluate(F.track(1, artist: "Ｔａｙｌｏｒ\u{3000}Ｓｗｉｆｔ"), now: now) == .match)
        #expect(swift.evaluate(F.track(1, artist: " TAYLOR   SWIFT "), now: now) == .match)
        #expect(swift.evaluate(F.track(1, artist: "Taylor Swift & Friends"), now: now) == .noMatch)
        #expect(swift.evaluate(F.track(1, artist: "  "), now: now) == .unknown)

        // 半角片假名与全角等价；浊音保留（ガ ≠ カ）。
        let gaga = RulePredicate.artist(.equals, "レディー・ガガ")
        #expect(gaga.evaluate(F.track(1, artist: "ﾚﾃﾞｨｰ･ｶﾞｶﾞ"), now: now) == .match)
        #expect(RulePredicate.artist(.equals, "カカ").evaluate(F.track(1, artist: "ガガ"), now: now) == .noMatch)

        let notSwift = RulePredicate.artist(.notEquals, "Taylor Swift")
        #expect(notSwift.evaluate(F.track(1, artist: "Adele"), now: now) == .match)
        #expect(notSwift.evaluate(F.track(1, artist: "taylor swift"), now: now) == .noMatch)
        #expect(notSwift.evaluate(F.track(1, artist: ""), now: now) == .unknown)

        let containsSwift = RulePredicate.artist(.contains, "ＳＷＩＦＴ")
        #expect(containsSwift.evaluate(F.track(1, artist: "Taylor Swift & Friends"), now: now) == .match)
        #expect(containsSwift.evaluate(F.track(1, artist: "Adele"), now: now) == .noMatch)
        #expect(containsSwift.evaluate(F.track(1, artist: ""), now: now) == .unknown)
    }

    // MARK: - 加入时间

    @Test func addedDateConditions() {
        let tracks = [
            F.track(1, added: F.daysAgo(10)),
            F.track(2, added: F.daysAgo(100)),
            F.track(3, added: nil),
        ]
        let cases: [(RulePredicate, [RuleOutcome])] = [
            (.addedWithinLastDays(30), [.match, .noMatch, .unknown]),
            (.addedNotWithinLastDays(30), [.noMatch, .match, .unknown]),
            (.addedBefore(F.daysAgo(50)), [.noMatch, .match, .unknown]),
            (.addedAfter(F.daysAgo(50)), [.match, .noMatch, .unknown]),
            // 边界：恰在分界时刻算"N 天内"/"晚于"，before 与 after 互补。
            (.addedWithinLastDays(10), [.match, .noMatch, .unknown]),
            (.addedNotWithinLastDays(10), [.noMatch, .match, .unknown]),
            (.addedAfter(F.daysAgo(10)), [.match, .noMatch, .unknown]),
            (.addedBefore(F.daysAgo(10)), [.noMatch, .match, .unknown]),
        ]
        for (predicate, expected) in cases {
            #expect(tracks.map { predicate.evaluate($0, now: now) } == expected, "\(predicate)")
        }
    }

    // MARK: - 最近播放

    @Test func lastPlayedNilIsUnknownNotNeverPlayed() {
        let tracks = [
            F.track(1, lastPlayed: F.daysAgo(5)),
            F.track(2, lastPlayed: F.daysAgo(91)),
            F.track(3, lastPlayed: F.daysAgo(90)),
            // 播放次数为 0 也不推断"从未播放"：上次播放时间缺失就是未知。
            F.track(4, lastPlayed: nil, playCount: 0),
        ]
        let cases: [(RulePredicate, [RuleOutcome])] = [
            (.playedWithinLastDays(90), [.match, .noMatch, .match, .unknown]),
            (.notPlayedWithinLastDays(90), [.noMatch, .match, .noMatch, .unknown]),
        ]
        for (predicate, expected) in cases {
            #expect(tracks.map { predicate.evaluate($0, now: now) } == expected, "\(predicate)")
        }
    }

    // MARK: - 播放次数

    @Test func playCountComparisons() {
        let tracks = [4, 5, 6].map { F.track($0, playCount: $0) }
        let table: [(RuleComparison, [RuleOutcome])] = [
            (.greaterThanOrEqual, [.noMatch, .match, .match]),
            (.lessThanOrEqual, [.match, .match, .noMatch]),
            (.greaterThan, [.noMatch, .noMatch, .match]),
            (.lessThan, [.match, .noMatch, .noMatch]),
            (.equal, [.noMatch, .match, .noMatch]),
        ]
        for (comparison, expected) in table {
            let predicate = RulePredicate.playCount(comparison, 5)
            #expect(tracks.map { predicate.evaluate($0, now: now) } == expected, "\(comparison)")
            #expect(predicate.evaluate(F.track(9, playCount: nil), now: now) == .unknown)
        }
        #expect(RuleComparison.allCases.map(\.symbol) == ["≥", "≤", ">", "<", "="])
    }

    @Test func nilPlayCountIsNeverTreatedAsZero() {
        let predicates: [RulePredicate] = [.playCount(.equal, 0), .playCount(.lessThan, 1), .playCount(.lessThanOrEqual, 0)]
        for predicate in predicates {
            #expect(predicate.evaluate(F.track(1, playCount: nil), now: now) == .unknown)
            #expect(predicate.evaluate(F.track(1, playCount: 0), now: now) == .match)
        }
    }

    // MARK: - 无效条件

    @Test func invalidPredicatesAreUnknownForEveryTrack() {
        let invalid: [RulePredicate] = [
            .artist(.contains, " \u{3000} "), .genre(.equals, ""), .addedWithinLastDays(0),
            .notPlayedWithinLastDays(-3), .playCount(.greaterThan, -1),
        ]
        let track = F.track(1, artist: "A", genres: ["Pop"], added: F.daysAgo(1), lastPlayed: F.daysAgo(1), playCount: 3)
        for predicate in invalid {
            #expect(!predicate.isValid, "\(predicate)")
            #expect(predicate.evaluate(track, now: now) == .unknown, "\(predicate)")
        }
        #expect(RulePredicate.addedBefore(F.now).isValid)
        #expect(RulePredicate.playCount(.equal, 0).isValid)
    }

    // MARK: - 三值 AND

    @Test func andTruthTable() {
        let table: [(RuleOutcome, RuleOutcome, RuleOutcome)] = [
            (.match, .match, .match), (.match, .noMatch, .noMatch), (.match, .unknown, .unknown),
            (.noMatch, .match, .noMatch), (.noMatch, .noMatch, .noMatch), (.noMatch, .unknown, .noMatch),
            (.unknown, .match, .unknown), (.unknown, .noMatch, .noMatch), (.unknown, .unknown, .unknown),
        ]
        for (lhs, rhs, expected) in table {
            #expect(lhs.and(rhs) == expected, "\(lhs) AND \(rhs)")
            #expect(RuleOutcome.all([lhs, rhs]) == expected)
        }
        #expect(RuleOutcome.all([RuleOutcome]()) == .match)
    }

    // MARK: - 编解码

    @Test func codableRoundTripOfEveryKind() throws {
        let predicates: [RulePredicate] = [
            .genre(.equals, "Pop"), .genre(.notEquals, "Jazz"), .genre(.contains, "Rock"),
            .artist(.equals, "A"), .artist(.notEquals, "B"), .artist(.contains, "Ｃ"),
            .addedWithinLastDays(30), .addedNotWithinLastDays(60), .addedBefore(F.now), .addedAfter(F.daysAgo(3)),
            .playedWithinLastDays(7), .notPlayedWithinLastDays(90),
            .playCount(.greaterThanOrEqual, 1), .playCount(.lessThanOrEqual, 2), .playCount(.greaterThan, 3),
            .playCount(.lessThan, 4), .playCount(.equal, 5),
        ]
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = .sortedKeys
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let data = try encoder.encode(predicates)
        #expect(try decoder.decode([RulePredicate].self, from: data) == predicates)
        let text = String(decoding: data, as: UTF8.self)
        #expect(text.contains(#"{"kind":"playCount","op":"greaterThan","value":3}"#))
        #expect(text.contains(#"{"days":90,"kind":"lastPlayed","op":"notWithinLastDays"}"#))
    }

    @Test func unknownPredicatesDecodeAsUnsupportedAndRoundTripVerbatim() throws {
        let json = #"""
        [{"kind":"bpm","op":"between","range":[100,120],"extra":{"flag":true,"note":null}},
         {"kind":"playCount","op":"between","value":3},
         {"kind":"addedDate","op":"withinLastDays"},
         "oops",
         {"kind":"genre","op":"equals","text":"Pop"}]
        """#
        let decoded = try JSONDecoder().decode([RulePredicate].self, from: Data(json.utf8))
        try #require(decoded.count == 5)
        let kinds = decoded.map { predicate -> String? in
            if case .unsupported(let unsupported) = predicate { return unsupported.kind }
            return "known"
        }
        #expect(kinds == ["bpm", "playCount", "addedDate", nil, "known"])
        #expect(decoded[0..<4].allSatisfy { $0.field == .unsupported && !$0.isValid })
        #expect(decoded[4] == .genre(.equals, "Pop"))
        #expect(decoded[0].evaluate(F.track(1), now: now) == .unknown)

        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let reencoded = try encoder.encode(decoded)
        #expect(try JSONDecoder().decode([RulePredicate].self, from: reencoded) == decoded)
        let text = String(decoding: reencoded, as: UTF8.self)
        #expect(text.contains(#""extra":{"flag":true,"note":null}"#))
        #expect(text.contains(#""oops""#))
    }
}
