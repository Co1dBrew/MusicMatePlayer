import Foundation
import Testing
@testable import MusicMateCore

/// 收听记录里的天气（FR-WX-10）：编码兼容旧格式、解码容错、不含位置字段；当天的主要天气。
struct ListeningWeatherTests {
    private static let start = Date(timeIntervalSince1970: 1_800_000_000)
    private static let rainy = ListeningWeather(scene: .rainy, isDaylight: false, temperatureBand: .cold)
    private static let snowy = ListeningWeather(scene: .snowy, isDaylight: true, temperatureBand: .frigid)

    private func event(_ id: String = "i.1", at seconds: TimeInterval = 0, _ weather: ListeningWeather? = nil) -> ListeningEvent {
        ListeningEvent(
            track: TrackRef(libraryId: id)!, startAt: Self.start.addingTimeInterval(seconds),
            observedSeconds: 180.5, endReason: .completed, weather: weather
        )
    }

    /// 与 ``ListeningLogStore`` 相同的编码设置。
    private func json(_ event: ListeningEvent) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(event), as: UTF8.self)
    }

    private func decode(_ line: String) throws -> ListeningEvent {
        try JSONDecoder().decode(ListeningEvent.self, from: Data(line.utf8))
    }

    private func object(_ line: String) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
    }

    // MARK: 编码与解码

    @Test func legacyLineDecodesWithUnknownWeatherAndNilIsNotWritten() throws {
        // 加入天气之前写下的一行（曲目部分用 TrackRef 自己的编码，不依赖其键名）。
        let track = String(decoding: try JSONEncoder().encode(TrackRef(libraryId: "i.9")!), as: UTF8.self)
        let legacy = #"{"endReason":"skipped","observedSeconds":12,"startAt":820000000,"track":"# + track + "}"
        let decoded = try decode(legacy)
        #expect(decoded.weather == nil)
        #expect(decoded.track == TrackRef(libraryId: "i.9"))
        #expect(decoded.endReason == .skipped)
        #expect(decoded.observedSeconds == 12)

        // 没有天气的记录编码后与旧格式一样：不写 weather 键。
        let line = try json(event())
        #expect(Set(try object(line).keys) == ["endReason", "observedSeconds", "startAt", "track"])
        #expect(try decode(line) == event())
    }

    @Test func weatherRoundTripsWithoutLocationFields() throws {
        let original = event("i.3", at: 120, Self.snowy)
        let line = try json(original)
        #expect(try decode(line) == original)
        let top = try object(line)
        #expect(Set(top.keys) == ["endReason", "observedSeconds", "startAt", "track", "weather"])
        let weather = try #require(top["weather"] as? [String: Any])
        #expect(Set(weather.keys) == ["isDaylight", "scene", "temperatureBand"])
        let lowered = line.lowercased()
        for banned in ["latitude", "longitude", "location", "coordinate", "city", "placemark"] {
            #expect(!lowered.contains(banned))
        }
    }

    @Test func unreadableWeatherOnlyDropsWeather() throws {
        let original = event("i.2", at: 60, Self.rainy)
        let line = try json(original)
        var expected = original
        expected.weather = nil
        // 以后的版本写入、本版本不认识的情境 / 温度带，或类型不对：只丢天气，记录照常读出。
        let variants = [
            line.replacingOccurrences(of: #""scene":"rainy""#, with: #""scene":"sandstorm""#),
            line.replacingOccurrences(of: #""temperatureBand":"cold""#, with: #""temperatureBand":"glacial""#),
            line.replacingOccurrences(of: #""isDaylight":false"#, with: #""isDaylight":"no""#),
        ]
        for variant in variants {
            #expect(variant != line)
            #expect(try decode(variant) == expected)
        }
    }

    @Test func storeReadsLegacyNewAndUnreadableWeatherLines() async throws {
        let directory = URL.temporaryDirectory
            .appending(path: "MusicMateCoreTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let now = Self.start.addingTimeInterval(3_600)
        let legacy = event("i.old", at: 0)
        let rainy = event("i.rain", at: 60, Self.rainy)
        let snowy = event("i.snow", at: 120, Self.snowy)
        let store = ListeningLogStore(directory: directory, now: { now })
        for item in [legacy, rainy, snowy] { try await store.append(item) }

        // 模拟以后的版本写入、本版本不认识的情境。
        let files = try FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false))
            .filter { $0.hasSuffix(".jsonl") }
        #expect(!files.isEmpty)
        for name in files {
            let url = directory.appending(path: name)
            let text = try String(contentsOf: url, encoding: .utf8)
            try text.replacingOccurrences(of: #""scene":"snowy""#, with: #""scene":"sandstorm""#)
                .write(to: url, atomically: true, encoding: .utf8)
        }
        var unreadable = snowy
        unreadable.weather = nil
        let reopened = ListeningLogStore(directory: directory, now: { now })
        #expect(await reopened.events(since: .distantPast) == [legacy, rainy, unreadable])
    }

    // MARK: 主要天气

    @Test func primarySceneIsMostFrequentThenLatest() {
        typealias Summary = ListeningWeatherSummary
        let mostly = [event(at: 0, Self.rainy), event(at: 10, Self.snowy), event(at: 20, Self.rainy), event(at: 30)]
        #expect(Summary.primaryScene(of: mostly) == .rainy)

        // 并列各 2 条：最新一条带天气的记录是雪天 → 雪天；不带天气的记录不算，结果与记录先后无关。
        let tied = [
            event(at: 0, Self.snowy), event(at: 10, Self.rainy), event(at: 20, Self.rainy),
            event(at: 30, Self.snowy), event(at: 40),
        ]
        #expect(Summary.primaryScene(of: tied) == .snowy)
        #expect(Summary.primaryScene(of: tied.reversed()) == .snowy)

        // 没有带天气的记录 → 未知。
        #expect(Summary.primaryScene(of: [event(at: 0), event(at: 10)]) == nil)
        #expect(Summary.primaryScene(of: [ListeningEvent]()) == nil)
    }
}
