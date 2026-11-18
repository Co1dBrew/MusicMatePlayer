import Foundation

/// 天气与音乐小组件（PRD FR-WX-13）每种状态、每种尺寸显示什么文字、点按去哪，以及时间线怎么排。
/// 界面（`MusicMateShared/WeatherWidgetViews.swift`，小组件扩展与 App 内的调试预览共用）只管排版与图片。
///
/// 按 PRD 风险 R14：Apple 天气标识与“法律说明”链接只放得下中尺寸，所以只有中尺寸显示温度、天气类别等数值（连同标识与链接）；
/// 小尺寸只显示插图、情境名与播放符号，锁屏（圆形、矩形）只显示情境图标与情境名，无障碍描述同样不读数值。
///
/// | 状态 | 小 | 中 | 圆形 | 矩形 |
/// | --- | --- | --- | --- | --- |
/// | 有天气 | 插图、情境名、播放符号 | 插图、温度、天气、“播放 · 情境”、标识与法律说明 | 情境图标、情境名 | 情境图标、情境名、“点按播放” |
/// | 没有位置 | 通用图、“天气与音乐”、“打开 App 设置天气位置” | 同小 | `location.slash`、“设置位置” | 图标、“天气与音乐”、说明 |
/// | 取不到 / 太旧 | 通用图、“天气与音乐”、“暂时取不到天气” | 同小 | `cloud`、“暂无天气” | 图标、“天气与音乐”、说明 |
///
/// 点按整个小组件：有天气时开播这一条的情境（``MusicMateDeepLink/playScene(_:)``），没有天气时打开天气页
/// （``MusicMateDeepLink/weatherHome``）；中尺寸的“法律说明”另有链接（``legalLinkURL``）。
public struct WeatherWidgetContent: Sendable, Equatable {
    /// 小组件尺寸：WidgetKit 的 `systemSmall`、`systemMedium`、`accessoryCircular`、`accessoryRectangular`。
    public enum Family: String, Sendable, CaseIterable {
        case small
        case medium
        case circular
        case rectangular

        /// 主屏幕尺寸（有插图）；锁屏的两种没有插图。
        public var isHomeScreen: Bool { self == .small || self == .medium }
    }

    /// 一个时刻显示什么。
    public enum State: Sendable, Equatable {
        /// 有天气：时间线上的这一条。
        case weather(WeatherWidgetSnapshot.Entry)
        /// 还没有位置（``WeatherWidgetSnapshot/Status/noLocation``）。
        case noLocation
        /// 取不到天气：文件不在、读不出、是更新版本的格式、状态为不可用，或数据太旧。
        case unavailable

        /// 这个状态的插图名（``WeatherWidgetSnapshot/artworkFileURL(named:in:)``）：有天气时是那一条的插图，否则是通用图。
        public var artworkName: String {
            if case let .weather(entry) = self { return entry.artworkName }
            return WeatherArtwork.unavailableImageName
        }
    }

    public let state: State
    public let family: Family
    /// 主文字。有天气：中尺寸是温度（如“18°”，按系统温度单位），其余尺寸是情境名（“雨天”）。
    /// 没有天气：圆形是短提示（“设置位置”“暂无天气”），其余是“天气与音乐”。
    public let headline: String
    /// 第二行。有天气：中尺寸是天气类别（“小雨”），矩形是“点按播放”，小尺寸、圆形没有。
    /// 没有天气：说明（“打开 App 设置天气位置”“暂时取不到天气”），圆形没有。
    public let detail: String?
    /// 播放胶囊上的字：只有中尺寸有天气时有（“播放 · 雨天”）。
    public let actionText: String?
    /// 情境名旁边的播放符号：只有小尺寸有天气时显示。
    public let showsPlaySymbol: Bool
    /// 图标（SF Symbol 名），锁屏两种显示：有天气时是情境图标（``WeatherScene/symbolName``），没有位置 `location.slash`，
    /// 取不到 `cloud`；主屏幕两种为 nil。
    public let symbolName: String?
    /// 插图名，主屏幕两种显示（``State/artworkName``）；锁屏两种为 nil。
    public let artworkName: String?
    /// 是否显示 Apple 天气标识与“法律说明”链接：只有中尺寸有天气时（R14）。
    public let showsAttribution: Bool
    /// 点按整个小组件打开的深链。
    public let tapURL: URL
    /// 整个小组件的无障碍描述（如“雨天，点按播放适合雨天的歌”）。不含法律链接，链接用 ``attributionAccessibilityLabel``。
    public let accessibilityLabel: String

    /// 小组件名，也是没有天气时的标题。
    public static let title = "天气与音乐"
    /// “法律说明”链接的文字。
    public static let legalLinkTitle = "法律说明"
    /// “法律说明”链接打开的深链：App 打开 Apple 天气的法律说明页（WeatherKit `legalPageURL`）。
    public static let legalLinkURL = MusicMateDeepLink.weatherLegal.url
    /// Apple 天气标识图读不到（App 还没下载到）时显示的文字：Apple 标志加 Weather。
    public static let attributionFallbackText = "\u{F8FF} Weather"
    /// 标识与“法律说明”链接合起来的无障碍描述。
    public static let attributionAccessibilityLabel = "天气数据来源：Apple 天气，法律说明"

    /// - Parameter locale: 温度单位与数字格式（``WeatherTemperatureText``）；单测传固定值。
    public init(state: State, family: Family, locale: Locale = .autoupdatingCurrent) {
        self.state = state
        self.family = family
        artworkName = family.isHomeScreen ? state.artworkName : nil
        switch state {
        case let .weather(entry):
            let scene = entry.scene.displayName
            let playHint = "点按播放适合\(entry.scene.phraseName)的歌"
            if family == .medium {
                let temperature = WeatherTemperatureText.string(celsius: entry.temperature, locale: locale)
                headline = temperature
                detail = entry.category.displayName
                actionText = "播放 · \(scene)"
                accessibilityLabel = "\(entry.category.displayName)，\(temperature)，\(scene)，\(playHint)"
            } else {
                headline = scene
                detail = family == .rectangular ? "点按播放" : nil
                actionText = nil
                accessibilityLabel = "\(scene)，\(playHint)"
            }
            showsPlaySymbol = family == .small
            symbolName = family.isHomeScreen ? nil : entry.scene.symbolName
            showsAttribution = family == .medium
            tapURL = MusicMateDeepLink.playScene(entry.scene).url
        case .noLocation, .unavailable:
            let noLocation = state == .noLocation
            let message = noLocation ? "打开 App 设置天气位置" : "暂时取不到天气"
            if family == .circular {
                headline = noLocation ? "设置位置" : "暂无天气"
                detail = nil
            } else {
                headline = Self.title
                detail = message
            }
            actionText = nil
            showsPlaySymbol = false
            symbolName = family.isHomeScreen ? nil : (noLocation ? "location.slash" : "cloud")
            showsAttribution = false
            tapURL = MusicMateDeepLink.weatherHome.url
            accessibilityLabel = "\(Self.title)，\(message)，点按打开 App"
        }
    }

    /// 有天气（``State/weather(_:)``）。
    public var hasWeather: Bool {
        if case .weather = state { return true }
        return false
    }
}

// MARK: - 时间线

extension WeatherWidgetContent {
    /// 时间线上的一项：从 ``date`` 起显示 ``state``，到下一项为止。
    public struct TimelineItem: Sendable, Equatable {
        public let date: Date
        public let state: State

        public init(date: Date, state: State) {
            self.date = date
            self.state = state
        }
    }

    /// 由 App Group 里的天气文件（读不到、解不开为 nil）排小组件的时间线，按时间先后，第一项不晚于 `now`：
    /// - 文件读不到、``WeatherWidgetSnapshot/Status/unavailable``：从 `now` 起“暂时取不到天气”；
    ///   ``WeatherWidgetSnapshot/Status/noLocation``：从 `now` 起“打开 App 设置天气位置”；
    /// - 有天气：``WeatherWidgetSnapshot/timelineEntries(now:)`` 的每一条（全部在 `now` 之后——时钟被调回——时第一条从 `now` 起），
    ///   最后一条开始满 ``WeatherWidgetSnapshot/entryValidity`` 时换成“暂时取不到天气”：系统不一定按时重载时间线，
    ///   免得一直显示过时的天气；数据已经太旧（`timelineEntries` 为空）时同“不可用”。
    public static func timeline(for snapshot: WeatherWidgetSnapshot?, now: Date) -> [TimelineItem] {
        guard let snapshot else { return [TimelineItem(date: now, state: .unavailable)] }
        switch snapshot.status {
        case .noLocation: return [TimelineItem(date: now, state: .noLocation)]
        case .unavailable: return [TimelineItem(date: now, state: .unavailable)]
        case .available: break
        }
        let entries = snapshot.timelineEntries(now: now)
        guard let first = entries.first, let last = entries.last else {
            return [TimelineItem(date: now, state: .unavailable)]
        }
        var items = [TimelineItem(date: min(first.date, now), state: .weather(first))]
        items += entries.dropFirst().map { TimelineItem(date: $0.date, state: .weather($0)) }
        items.append(TimelineItem(date: last.date.addingTimeInterval(WeatherWidgetSnapshot.entryValidity), state: .unavailable))
        return items
    }

    /// 下次重载时间线（WidgetKit `TimelineReloadPolicy.after(_:)`）：同 ``WeatherWidgetSnapshot/nextRefreshDate(now:)``；
    /// 文件读不到时为 `now` 之后 ``WeatherWidgetSnapshot/retryInterval``。App 写入新文件时会主动刷新小组件，这只是兜底。
    public static func nextRefreshDate(for snapshot: WeatherWidgetSnapshot?, now: Date) -> Date {
        snapshot?.nextRefreshDate(now: now) ?? now.addingTimeInterval(WeatherWidgetSnapshot.retryInterval)
    }

    /// 小组件库里的示例与占位（WidgetKit `placeholder`、预览快照）：白天小雨、18°、雨天。
    public static func sampleState(now: Date) -> State {
        let artwork = WeatherArtwork.candidateImageNames(category: .lightRain, isDaylight: true).first
            ?? WeatherArtwork.unavailableImageName
        return .weather(
            WeatherWidgetSnapshot.Entry(
                date: now, category: .lightRain, isDaylight: true, temperature: 18, scene: .rainy, artworkName: artwork
            )
        )
    }
}
