import Foundation
import MusicMateCore
import UIKit
import WidgetKit

// MARK: - 依赖（单测换成假的）

/// 刷新小组件的时间线。WidgetKit 的单例放在协议后面，单测换成记次数的假实现。
protocol WidgetTimelineReloading {
    func reloadAllTimelines()
}

/// 正式运行用：`WidgetCenter.shared.reloadAllTimelines()`。
struct LiveWidgetTimelineReloader: WidgetTimelineReloading {
    func reloadAllTimelines() {
        WidgetCenter.shared.reloadAllTimelines()
    }
}

/// 小组件插图的来源（`Assets.xcassets/Weather/`）。在后台线程调用。
nonisolated protocol WidgetArtworkSource: Sendable {
    /// 资源里实际有的插图名（不带扩展名）。
    func availableArtworkNames() -> Set<String>
    /// 插图缩小到不超过 `maxPixelSize`（保持比例、不放大）后的 PNG；没有这张图或编码失败时为 nil。
    func pngData(named name: String, maxPixelSize: CGSize) -> Data?
}

/// 正式运行用：App 包资源里的插图。`UIImage(named:)` 与 `UIGraphicsImageRenderer` 都可在后台线程用。
nonisolated struct BundleWidgetArtworkSource: WidgetArtworkSource {
    func availableArtworkNames() -> Set<String> {
        var names: Set<String> = [WeatherArtwork.unavailableImageName]
        for category in WeatherCategory.allCases {
            names.insert(WeatherArtwork.imageName(category: category, isDaylight: true))
            names.insert(WeatherArtwork.imageName(category: category, isDaylight: false))
        }
        return names.filter { UIImage(named: $0) != nil }
    }

    func pngData(named name: String, maxPixelSize: CGSize) -> Data? {
        guard let image = UIImage(named: name) else { return nil }
        let pixelWidth = image.size.width * image.scale
        let pixelHeight = image.size.height * image.scale
        guard pixelWidth > 0, pixelHeight > 0 else { return nil }
        let ratio = min(1, maxPixelSize.width / pixelWidth, maxPixelSize.height / pixelHeight)
        let size = CGSize(width: max(1, (pixelWidth * ratio).rounded()), height: max(1, (pixelHeight * ratio).rounded()))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.preferredRange = .standard
        return UIGraphicsImageRenderer(size: size, format: format).pngData { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
    }
}

/// 下载 Apple 天气标识图。在后台线程调用。
nonisolated protocol WeatherMarkDownloading: Sendable {
    func data(from url: URL) async throws -> Data
}

/// 正式运行用：`URLSession.shared`，非 2xx 当失败。
nonisolated struct URLSessionWeatherMarkDownloader: WeatherMarkDownloading {
    func data(from url: URL) async throws -> Data {
        let (data, response) = try await URLSession.shared.data(from: url)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw URLError(.badServerResponse)
        }
        return data
    }
}

// MARK: - 输入

/// 发布一次用的天气：`WeatherStore` 的状态与来源标识（`AppEnvironment.weatherDidChange()`）。
nonisolated struct WeatherWidgetInput: Sendable, Equatable {
    nonisolated enum Weather: Sendable, Equatable {
        case available(WeatherSnapshot)
        case noLocation
        case unavailable
    }

    var weather: Weather
    /// 法律链接与标识图地址；还没取到为 nil。
    var attribution: WeatherAttributionInfo?
}

extension WeatherWidgetInput {
    /// `idle`、`loading`（还没取过、换位置后正在取）时为 nil：小组件保持原样，等结果出来再发布。
    init?(state: WeatherState, attribution: WeatherAttributionInfo?) {
        switch state {
        case .idle, .loading: return nil
        case let .available(snapshot): weather = .available(snapshot)
        case .unavailable(.noLocation): weather = .noLocation
        case .unavailable: weather = .unavailable
        }
        self.attribution = attribution
    }
}

// MARK: - 写文件

/// 写 App Group 容器里的文件（布局见 `WeatherWidgetSnapshot` 的“文件”一节）。在后台线程跑；``WeatherWidgetPublisher`` 一次只调一个。
nonisolated struct WeatherWidgetFileWriter: Sendable {
    /// 一次写的结果（日志、单测用）：只有状态与条数，没有城市、坐标。
    nonisolated struct Outcome: Sendable, Equatable {
        var status: WeatherWidgetSnapshot.Status
        var entryCount: Int
        /// 状态、条目或法律链接与容器里原有的不同：写了新的 JSON，要刷新小组件。
        var contentChanged: Bool
        /// 本次写（或重写）的插图张数、写不出的张数。
        var artworkWritten: Int
        var artworkFailed: Int
        /// 本次下载存好的 Apple 天气标识图张数、下载或保存失败的张数。
        var marksDownloaded: Int
        var marksFailed: Int
    }

    /// 插图缩小到不超过这个像素尺寸（插图原图 2:1，2400×1200）。
    static let artworkMaxPixelSize = CGSize(width: 1000, height: 500)
    /// 插图目录里记“这些图是哪个构建写的”的小文件，内容是 App 构建号。
    static let buildMarkerFileName = ".artwork-build"
    /// 逐小时预报最多几条。
    static let hours = 12
    /// 原子写入；锁屏小组件在设备锁着时（首次解锁后）也要读得到。
    private static let writeOptions: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]

    var containerURL: URL
    var buildNumber: String
    var artwork: any WidgetArtworkSource
    var downloader: any WeatherMarkDownloading

    /// 写一份：插图目录（构建号）→ 生成内容并补齐插图 → 补下载标识图 → 内容变了才写 JSON。
    @concurrent
    func write(_ input: WeatherWidgetInput, now: Date) async throws -> Outcome {
        let fileManager = FileManager.default
        try prepareArtworkDirectory(fileManager: fileManager)

        // 插图：条目用到的与通用图缺了就写；有写不出的，从可用集合去掉再生成（改用别的候选图或通用图）。
        var available = artwork.availableArtworkNames()
        var widget = Self.makeSnapshot(input, availableArtwork: available, now: now)
        var written = 0
        var failed = Set<String>()
        for _ in 0..<3 {
            var failedNow = Set<String>()
            for name in Self.artworkNames(for: widget).sorted() {
                let url = WeatherWidgetSnapshot.artworkFileURL(named: name, in: containerURL)
                guard !fileManager.fileExists(atPath: url.path(percentEncoded: false)) else { continue }
                if let data = artwork.pngData(named: name, maxPixelSize: Self.artworkMaxPixelSize),
                   (try? data.write(to: url, options: Self.writeOptions)) != nil {
                    written += 1
                } else {
                    failedNow.insert(name)
                }
            }
            failed.formUnion(failedNow)
            let replaceable = failedNow.subtracting([WeatherArtwork.unavailableImageName])
            guard !replaceable.isEmpty else { break }
            available.subtract(replaceable)
            widget = Self.makeSnapshot(input, availableArtwork: available, now: now)
        }

        let marks = await downloadMissingMarks(input.attribution)

        // JSON：状态、条目、法律链接与容器里现有的一样时不写、不刷新。
        let fileURL = WeatherWidgetSnapshot.fileURL(in: containerURL)
        let existing = (try? Data(contentsOf: fileURL)).flatMap { try? WeatherWidgetSnapshot(jsonData: $0) }
        let changed = !(existing.map { Self.hasSameContent($0, widget) } ?? false)
        if changed {
            try widget.jsonData().write(to: fileURL, options: Self.writeOptions)
        }
        return Outcome(
            status: widget.status, entryCount: widget.entries.count, contentChanged: changed,
            artworkWritten: written, artworkFailed: failed.count,
            marksDownloaded: marks.downloaded, marksFailed: marks.failed
        )
    }

    /// 插图目录：标记里的构建号与当前不同（或没有标记）时整个清掉重建（插图、标识图都重写），再记上当前构建号。
    private func prepareArtworkDirectory(fileManager: FileManager) throws {
        let directory = WeatherWidgetSnapshot.artworkDirectoryURL(in: containerURL)
        let marker = directory.appending(path: Self.buildMarkerFileName, directoryHint: .notDirectory)
        if let data = try? Data(contentsOf: marker), String(decoding: data, as: UTF8.self) == buildNumber { return }
        try? fileManager.removeItem(at: directory)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(buildNumber.utf8).write(to: marker, options: Self.writeOptions)
    }

    /// Apple 天气标识浅 / 深色图缺了就下载；失败的跳过（不影响其他，下次发布再试）。
    private func downloadMissingMarks(_ attribution: WeatherAttributionInfo?) async -> (downloaded: Int, failed: Int) {
        guard let attribution else { return (0, 0) }
        var downloaded = 0
        var failed = 0
        for (dark, source) in [(false, attribution.combinedMarkLightURL), (true, attribution.combinedMarkDarkURL)] {
            guard let source else { continue }
            let destination = WeatherWidgetSnapshot.attributionMarkFileURL(darkAppearance: dark, in: containerURL)
            guard !FileManager.default.fileExists(atPath: destination.path(percentEncoded: false)) else { continue }
            do {
                let data = try await downloader.data(from: source)
                guard let png = UIImage(data: data)?.pngData() else { throw URLError(.cannotDecodeContentData) }
                try png.write(to: destination, options: Self.writeOptions)
                downloaded += 1
            } catch {
                failed += 1
            }
        }
        return (downloaded, failed)
    }

    /// 生成要写的内容。有天气时以取到天气的时间（`fetchedAt`）作第一条的时间：同一份天气生成的内容不变，重复发布
    /// （启动、回前台、后台刷新）不算变化；时间线从那时排起，小组件按 `timelineEntries(now:)` 取当前条目。
    static func makeSnapshot(_ input: WeatherWidgetInput, availableArtwork: Set<String>, now: Date) -> WeatherWidgetSnapshot {
        switch input.weather {
        case let .available(snapshot):
            WeatherWidgetSnapshot.make(
                from: snapshot, now: snapshot.fetchedAt, hours: hours, availableArtwork: availableArtwork,
                legalPageURL: input.attribution?.legalPageURL
            )
        case .noLocation:
            WeatherWidgetSnapshot.noLocation(generatedAt: now)
        case .unavailable:
            WeatherWidgetSnapshot.unavailable(generatedAt: now)
        }
    }

    /// 插图目录里要有的图：条目用到的，加上总要有的通用图。
    static func artworkNames(for widget: WeatherWidgetSnapshot) -> Set<String> {
        Set(widget.entries.map(\.artworkName)).union([WeatherArtwork.unavailableImageName])
    }

    /// 小组件看得到的内容是否相同：格式版本、状态、条目、法律链接；生成时间不算。
    static func hasSameContent(_ lhs: WeatherWidgetSnapshot, _ rhs: WeatherWidgetSnapshot) -> Bool {
        lhs.version == rhs.version && lhs.status == rhs.status && lhs.entries == rhs.entries
            && lhs.legalPageURL?.absoluteString == rhs.legalPageURL?.absoluteString
    }
}

// MARK: - 发布

/// 把天气发布给小组件（PRD FR-WX-13）：App Group 容器里的 `WeatherWidgetSnapshot` JSON、缩小好的插图与 Apple 天气标识，
/// 内容变了才刷新小组件时间线（``WidgetTimelineReloading``）。
///
/// - 天气变了就 ``publish(_:)``（`AppEnvironment.weatherDidChange()`）。同时只写一份：写的时候又来的只留最新的，写完接着写。
/// - 插图：条目用到的与 `weather-unavailable` 缺了就写（约 1000×500 的 PNG）；插图目录里记着写图的 App 构建号，
///   构建号变了整个目录清掉重写（标识图也重下）。Apple 天气标识浅 / 深色图缺了就下载一次，失败不影响其他、下次再试。
/// - 状态、条目、法律链接与容器里现有的一样时不写 JSON、不刷新（有天气时按取到天气的时间生成，见
///   ``WeatherWidgetFileWriter/makeSnapshot(_:availableArtwork:now:)``）。
/// - 拿不到 App Group 容器（签名没带、单测宿主）时什么都不做。日志只记状态与条数，不记城市、坐标。
final class WeatherWidgetPublisher {
    /// App 构建号（`CFBundleVersion`），记在插图目录里：App 更新后重写插图。
    static var currentBuildNumber: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
    }

    /// 最近一次写完的结果（单测看）；还没写过或写失败时为 nil。
    private(set) var lastOutcome: WeatherWidgetFileWriter.Outcome?

    private let writer: WeatherWidgetFileWriter?
    private let reloader: any WidgetTimelineReloading
    private let log: AppLog
    private let now: () -> Date
    private var latest: WeatherWidgetInput?
    private var worker: Task<Void, Never>?

    init(
        containerURL: URL?,
        buildNumber: String = WeatherWidgetPublisher.currentBuildNumber,
        artwork: any WidgetArtworkSource = BundleWidgetArtworkSource(),
        downloader: any WeatherMarkDownloading = URLSessionWeatherMarkDownloader(),
        reloader: any WidgetTimelineReloading = LiveWidgetTimelineReloader(),
        log: AppLog,
        now: @escaping () -> Date = { Date() }
    ) {
        writer = containerURL.map {
            WeatherWidgetFileWriter(containerURL: $0, buildNumber: buildNumber, artwork: artwork, downloader: downloader)
        }
        self.reloader = reloader
        self.log = log
        self.now = now
    }

    /// 发布一份天气（在后台写文件）。没有 App Group 容器时什么都不做。
    func publish(_ input: WeatherWidgetInput) {
        guard writer != nil else { return }
        latest = input
        guard worker == nil else { return }
        worker = Task { await drain() }
    }

    /// 等手上的发布写完（后台刷新任务结束前、单测用）。
    func waitUntilIdle() async {
        while let worker {
            await worker.value
        }
    }

    private func drain() async {
        while let input = latest, let writer {
            latest = nil
            do {
                let outcome = try await writer.write(input, now: now())
                lastOutcome = outcome
                if outcome.contentChanged { reloader.reloadAllTimelines() }
                log.info(
                    .weather,
                    "widget published: \(outcome.status.rawValue), entries \(outcome.entryCount), "
                        + "artwork +\(outcome.artworkWritten)/!\(outcome.artworkFailed), "
                        + "marks +\(outcome.marksDownloaded)/!\(outcome.marksFailed), reload \(outcome.contentChanged)"
                )
            } catch {
                log.error(.weather, "widget publish failed: \(AppLog.code(of: error))")
            }
        }
        worker = nil
    }
}

extension AppEnvironment {
    /// 天气变了（`WeatherStore.onWeatherChange`：取到新天气、变成不可用、位置清空、取到来源标识）、启动后、后台刷新后调用：
    /// 发布给小组件（`idle` / `loading` 时不发，等结果）；有天气还没有来源标识时去取（取到后会再发布一次，带上法律链接与标识图）。
    func weatherDidChange() {
        let weather = self.weather
        guard let input = WeatherWidgetInput(state: weather.state, attribution: weather.attribution) else { return }
        weatherWidgets.publish(input)
        if case .available = weather.state, weather.attribution == nil, !Self.isRunningUnitTests {
            Task { await weather.loadAttribution() }
        }
    }
}
