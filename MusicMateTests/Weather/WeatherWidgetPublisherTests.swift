import Foundation
import MusicMateCore
import Testing
import UIKit
@testable import MusicMate

/// 把天气发布给小组件（FR-WX-13）：App Group 里的 JSON、插图与 Apple 天气标识，以及什么时候刷新小组件。容器用临时目录。
@MainActor
struct WeatherWidgetPublisherTests {
    private let container: URL
    private let fetchedAt = WeatherTestDates.date(2026, 11, 16, 17, 20)
    private let legalURL = URL(string: "https://weatherkit.apple.com/legal-attribution.html")!

    init() throws {
        container = FileManager.default.temporaryDirectory
            .appending(path: "widget-publisher-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: container, withIntermediateDirectories: true)
    }

    // MARK: 写出的文件

    @Test func writesReadableSnapshotWithArtworkAndMarks() async throws {
        let reloader = FakeWidgetReloader()
        let publisher = makePublisher(reloader: reloader)
        publisher.publish(available())
        await publisher.waitUntilIdle()

        let data = try Data(contentsOf: WeatherWidgetSnapshot.fileURL(in: container))
        let widget = try WeatherWidgetSnapshot(jsonData: data)
        #expect(widget.status == .available)
        #expect(widget.entries.map(\.date) == [fetchedAt] + (18...20).map { WeatherTestDates.date(2026, 11, 16, $0) })
        #expect(widget.legalPageURL == legalURL)
        let used = Set(widget.entries.map(\.artworkName))
        #expect(used == ["weather-clear-day", "weather-clear-night", "weather-light-rain-day"])
        for name in used.union([WeatherArtwork.unavailableImageName]) {
            #expect(try Data(contentsOf: artworkURL(name)) == FakeWidgetArtwork.data(for: name))
        }
        #expect(!fileExists(artworkURL("weather-snow-day")))
        #expect(fileExists(markURL(dark: false)))
        #expect(fileExists(markURL(dark: true)))
        // 不含坐标、城市、位置键。
        let json = String(decoding: data, as: UTF8.self)
        for forbidden in ["31.23", "121.47", "locationKey", "latitude", "longitude", "上海"] {
            #expect(!json.contains(forbidden))
        }
        #expect(reloader.count == 1)
        #expect(publisher.lastOutcome?.entryCount == 4)
    }

    @Test func unchangedContentDoesNotReloadAgain() async throws {
        let clock = WeatherTestClock(fetchedAt)
        let reloader = FakeWidgetReloader()
        let publisher = makePublisher(reloader: reloader, clock: clock)
        publisher.publish(available())
        await publisher.waitUntilIdle()
        clock.now = fetchedAt.addingTimeInterval(600)
        publisher.publish(available())
        await publisher.waitUntilIdle()
        #expect(reloader.count == 1)
        #expect(publisher.lastOutcome?.contentChanged == false)

        // 重启后（新的发布器）读到同样的文件，也不刷新。
        let relaunched = makePublisher(reloader: reloader, clock: clock)
        relaunched.publish(available())
        await relaunched.waitUntilIdle()
        #expect(reloader.count == 1)

        // 内容变了各刷新一次：新天气、没有法律链接、变成不可用；之后同样的不可用不再刷新（生成时间不算）。
        relaunched.publish(available(temperature: 3))
        await relaunched.waitUntilIdle()
        #expect(reloader.count == 2)
        relaunched.publish(available(temperature: 3, withAttribution: false))
        await relaunched.waitUntilIdle()
        #expect(reloader.count == 3)
        relaunched.publish(WeatherWidgetInput(weather: .unavailable, attribution: nil))
        await relaunched.waitUntilIdle()
        #expect(reloader.count == 4)
        clock.now = fetchedAt.addingTimeInterval(3600)
        relaunched.publish(WeatherWidgetInput(weather: .unavailable, attribution: nil))
        await relaunched.waitUntilIdle()
        #expect(reloader.count == 4)
        let widget = try WeatherWidgetSnapshot(jsonData: Data(contentsOf: WeatherWidgetSnapshot.fileURL(in: container)))
        #expect(widget.status == .unavailable)
    }

    @Test func withoutContainerDoesNothing() async {
        let reloader = FakeWidgetReloader()
        let publisher = WeatherWidgetPublisher(
            containerURL: AppGroup.from(infoDictionary: nil)?.containerURL(), buildNumber: "1",
            artwork: FakeWidgetArtwork(), downloader: FakeMarkDownloader(payload: nil), reloader: reloader, log: AppLog()
        )
        publisher.publish(available())
        await publisher.waitUntilIdle()
        #expect(reloader.count == 0)
        #expect(publisher.lastOutcome == nil)
    }

    @Test func rewritesArtworkOnlyWhenMissingOrBuildChanged() async throws {
        let input = WeatherWidgetInput(weather: .noLocation, attribution: nil)
        let unavailable = artworkURL(WeatherArtwork.unavailableImageName)
        let expected = FakeWidgetArtwork.data(for: WeatherArtwork.unavailableImageName)
        let original = makePublisher(build: "100")
        original.publish(input)
        await original.waitUntilIdle()
        #expect(original.lastOutcome?.status == .noLocation)
        #expect(try Data(contentsOf: unavailable) == expected)

        // 同一构建：已有的不重写，缺的补上。
        try Data("stale".utf8).write(to: unavailable)
        original.publish(input)
        await original.waitUntilIdle()
        #expect(try Data(contentsOf: unavailable) == Data("stale".utf8))
        #expect(original.lastOutcome?.artworkWritten == 0)
        try FileManager.default.removeItem(at: unavailable)
        original.publish(input)
        await original.waitUntilIdle()
        #expect(try Data(contentsOf: unavailable) == expected)
        try Data("stale".utf8).write(to: unavailable)

        // 构建号变了：插图目录清掉重写。
        let updated = makePublisher(build: "101")
        updated.publish(input)
        await updated.waitUntilIdle()
        #expect(try Data(contentsOf: unavailable) == expected)
        #expect(updated.lastOutcome?.artworkWritten == 1)
    }

    @Test func markDownloadFailureDoesNotBlockTheRest() async throws {
        let failing = makePublisher(downloader: FakeMarkDownloader(payload: nil))
        failing.publish(available())
        await failing.waitUntilIdle()
        let widget = try WeatherWidgetSnapshot(jsonData: Data(contentsOf: WeatherWidgetSnapshot.fileURL(in: container)))
        #expect(widget.status == .available)
        #expect(fileExists(artworkURL(WeatherArtwork.unavailableImageName)))
        #expect(!fileExists(markURL(dark: false)))
        #expect(failing.lastOutcome?.marksFailed == 2)

        // 下次发布再下载缺的标识图；内容没变，不刷新。
        let reloader = FakeWidgetReloader()
        let retry = makePublisher(reloader: reloader)
        retry.publish(available())
        await retry.waitUntilIdle()
        #expect(fileExists(markURL(dark: false)))
        #expect(fileExists(markURL(dark: true)))
        #expect(retry.lastOutcome?.marksDownloaded == 2)
        #expect(reloader.count == 0)
    }

    @Test func inputFollowsWeatherState() {
        let snapshot = snapshot()
        #expect(WeatherWidgetInput(state: .idle, attribution: nil) == nil)
        #expect(WeatherWidgetInput(state: .loading, attribution: nil) == nil)
        #expect(WeatherWidgetInput(state: .unavailable(.noLocation), attribution: nil)?.weather == .noLocation)
        #expect(WeatherWidgetInput(state: .available(snapshot), attribution: nil)?.weather == .available(snapshot))
    }

    /// 真的资源：插图在资源里，缩小成不超过 1000×500 的 PNG（原图 2400×1200）。
    @Test func bundleArtworkIsScaledDownPNG() throws {
        let source = BundleWidgetArtworkSource()
        let names = source.availableArtworkNames()
        #expect(names.contains(WeatherArtwork.unavailableImageName))
        #expect(names.contains("weather-clear-day"))
        let maxSize = WeatherWidgetFileWriter.artworkMaxPixelSize
        let data = try #require(source.pngData(named: "weather-clear-day", maxPixelSize: maxSize))
        #expect(Array(data.prefix(4)) == [0x89, 0x50, 0x4E, 0x47])
        let image = try #require(UIImage(data: data))
        #expect(image.size.width * image.scale == 1000)
        #expect(image.size.height * image.scale == 500)
        #expect(source.pngData(named: "weather-no-such-image", maxPixelSize: maxSize) == nil)
    }

    // MARK: 工具

    private static var markPNG: Data {
        UIGraphicsImageRenderer(size: CGSize(width: 8, height: 4)).pngData { context in
            UIColor.black.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 8, height: 4))
        }
    }

    private func makePublisher(
        build: String = "1",
        downloader: FakeMarkDownloader = FakeMarkDownloader(payload: WeatherWidgetPublisherTests.markPNG),
        reloader: FakeWidgetReloader = FakeWidgetReloader(),
        clock: WeatherTestClock? = nil
    ) -> WeatherWidgetPublisher {
        let clock = clock ?? WeatherTestClock(fetchedAt)
        return WeatherWidgetPublisher(
            containerURL: container, buildNumber: build, artwork: FakeWidgetArtwork(), downloader: downloader,
            reloader: reloader, log: AppLog(), now: { clock.now }
        )
    }

    private func snapshot(temperature: Double = 14.2) -> WeatherSnapshot {
        WeatherSnapshot(
            locationKey: "31.23,121.47",
            fetchedAt: fetchedAt,
            current: WeatherCurrent(
                date: fetchedAt, condition: .clear, category: .clear, isDaylight: true,
                temperature: temperature, apparentTemperature: temperature - 1
            ),
            hourly: (18...20).map { hour in
                WeatherHourlyForecast(
                    date: WeatherTestDates.date(2026, 11, 16, hour), condition: hour == 18 ? .clear : .drizzle,
                    isDaylight: false, temperature: 12, apparentTemperature: 11, precipitationChance: 0.4,
                    precipitationAmount: nil
                )
            },
            daily: []
        )
    }

    private func available(temperature: Double = 14.2, withAttribution: Bool = true) -> WeatherWidgetInput {
        let attribution = WeatherAttributionInfo(
            serviceName: "Weather", legalPageURL: legalURL,
            combinedMarkLightURL: URL(string: "https://example.com/mark-light.png"),
            combinedMarkDarkURL: URL(string: "https://example.com/mark-dark.png")
        )
        return WeatherWidgetInput(
            weather: .available(snapshot(temperature: temperature)), attribution: withAttribution ? attribution : nil
        )
    }

    private func artworkURL(_ name: String) -> URL {
        WeatherWidgetSnapshot.artworkFileURL(named: name, in: container)
    }

    private func markURL(dark: Bool) -> URL {
        WeatherWidgetSnapshot.attributionMarkFileURL(darkAppearance: dark, in: container)
    }

    private func fileExists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path(percentEncoded: false))
    }
}

@MainActor
final class FakeWidgetReloader: WidgetTimelineReloading {
    private(set) var count = 0

    func reloadAllTimelines() {
        count += 1
    }
}

/// 假插图：名字集合里的图都“有”，PNG 内容是认得出的字节。
struct FakeWidgetArtwork: WidgetArtworkSource {
    var names: Set<String> = [
        "weather-clear-day", "weather-clear-night", "weather-light-rain-day", "weather-snow-day",
        WeatherArtwork.unavailableImageName,
    ]

    static func data(for name: String) -> Data {
        Data("png:\(name)".utf8)
    }

    func availableArtworkNames() -> Set<String> {
        names
    }

    func pngData(named name: String, maxPixelSize: CGSize) -> Data? {
        names.contains(name) ? Self.data(for: name) : nil
    }
}

/// 假下载：`payload` 为 nil 时当没有网络。
struct FakeMarkDownloader: WeatherMarkDownloading {
    var payload: Data?

    func data(from url: URL) async throws -> Data {
        guard let payload else { throw URLError(.notConnectedToInternet) }
        return payload
    }
}
