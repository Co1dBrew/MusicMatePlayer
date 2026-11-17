import Foundation
import Testing
@testable import MusicMateCore

/// 从收听日志构建天气习惯（FR-WX-10 → FR-WX-02）。
struct WeatherHabitBuilderTests {
    private static let start = Date(timeIntervalSince1970: 1_800_000_000)
    private static func ref(_ n: Int) -> TrackRef { TrackRef(libraryId: "i.\(n)", catalogId: "c\(n)")! }
    private static let library = [
        // 同一首歌的 "Pop" / "pop" 归并后只计一次。
        RuleTrack(ref: ref(1), title: "One", artistName: "Artist A", genreNames: ["Pop", "Rock", "pop"]),
        RuleTrack(ref: ref(2), title: "Two", artistName: "Artist B", genreNames: ["Jazz"]),
        RuleTrack(ref: ref(3), title: "Three", artistName: "Polka Band", genreNames: ["Polka"]),
    ]

    private static func events(
        _ ref: TrackRef, _ count: Int, _ scene: WeatherScene?,
        _ reason: ListeningEndReason = .completed, at offset: TimeInterval = 0
    ) -> [ListeningEvent] {
        let weather = scene.map { ListeningWeather(scene: $0, isDaylight: true, temperatureBand: .comfortable) }
        return (0..<count).map {
            ListeningEvent(
                track: ref, startAt: start.addingTimeInterval(offset + Double($0)), observedSeconds: 200,
                endReason: reason, weather: weather
            )
        }
    }

    @Test func totalCountsEveryRecordButPlaysOnlyUnskippedMatchedOnes() throws {
        let all = Self.events(Self.ref(1), 2, .rainy, at: 0)
            + Self.events(Self.ref(1), 3, .rainy, .skipped, at: 10)          // 跳过：只计入总数
            + Self.events(Self.ref(2), 1, .rainy, .switched, at: 20)         // 切歌也算播放
            + Self.events(TrackRef(catalogId: "x.unknown")!, 4, .rainy, at: 30) // 对应不到资料库：只计入总数
            + Self.events(Self.ref(2), 2, .snowy, at: 40)
            + Self.events(Self.ref(1), 5, nil, at: 50)                       // 没有天气：不属于任何情境
        let habit = try #require(WeatherHabitBuilder.habit(for: .rainy, events: all, library: Self.library))
        let key = PreferenceProfile.nameKey
        #expect(habit.scene == .rainy)
        #expect(habit.totalRecords == 10)
        #expect(habit.genrePlayCounts == [key("Pop"): 2, key("Rock"): 2, key("Jazz"): 1])
        #expect(habit.artistPlayCounts == [key("Artist A"): 2, key("Artist B"): 1])

        let habits = WeatherHabitBuilder.habits(events: all, library: Self.library)
        #expect(Set(habits.keys) == [.rainy, .snowy])
        #expect(habits[.rainy] == habit)
        #expect(habits[.snowy]?.totalRecords == 2)
        #expect(habits[.snowy]?.artistPlayCounts == [key("Artist B"): 2])
        #expect(WeatherHabitBuilder.habit(for: .sunny, events: all, library: Self.library) == nil)
        #expect(WeatherHabitBuilder.habit(for: .rainy, events: [], library: Self.library) == nil)
    }

    @Test func timeWindowLimitsRecords() {
        let all = Self.events(Self.ref(1), 3, .rainy, at: 0) + Self.events(Self.ref(2), 2, .rainy, at: 100)
        // 含两端：100、101 两条在内。
        let window = DateInterval(start: Self.start.addingTimeInterval(100), duration: 1)
        let habit = WeatherHabitBuilder.habit(for: .rainy, events: all, library: Self.library, within: window)
        #expect(habit?.totalRecords == 2)
        #expect(habit?.artistPlayCounts == [PreferenceProfile.nameKey("Artist B"): 2])
        let empty = DateInterval(start: Self.start.addingTimeInterval(1_000), duration: 60)
        #expect(WeatherHabitBuilder.habit(for: .rainy, events: all, library: Self.library, within: empty) == nil)
    }

    @Test func thirtyRecordsSwitchAffinityToHabit() throws {
        // 29 条雨天记录（含 9 条跳过）只看对照表；第 30 条（跳过的也算记录）起以习惯为主。
        let base = Self.events(Self.ref(3), 20, .rainy) + Self.events(Self.ref(3), 9, .rainy, .skipped, at: 100)
        let below = try #require(WeatherHabitBuilder.habit(for: .rainy, events: base, library: Self.library))
        let extra = Self.events(Self.ref(3), 1, .rainy, .skipped, at: 200)
        let atBoundary = try #require(WeatherHabitBuilder.habit(for: .rainy, events: base + extra, library: Self.library))
        #expect(below.totalRecords == 29)
        #expect(atBoundary.totalRecords == 30)
        #expect(atBoundary.genrePlayCounts == below.genrePlayCounts)
        #expect(atBoundary.genrePlayCounts[PreferenceProfile.nameKey("Polka")] == 20)

        let table = WeatherMapping.affinity(scene: .rainy, genreNames: ["Polka"], artistName: "Polka Band")
        #expect(WeatherMapping.affinity(scene: .rainy, genreNames: ["Polka"], artistName: "Polka Band", habit: below) == table)
        #expect(WeatherMapping.affinity(scene: .rainy, genreNames: ["Polka"], artistName: "Polka Band", habit: atBoundary) > table)
    }
}
