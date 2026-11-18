import MusicMateCore
import SwiftUI
import WidgetKit

/// 天气与音乐小组件（PRD FR-WX-13）：主屏幕小 / 中、锁屏圆形 / 矩形。
///
/// 时间线读 App 写进 App Group 的天气（`WeatherWidgetSnapshot`：App 拿到新天气时写文件、内容变了刷新小组件），按逐小时预报排，
/// 最后一条过期后换成“暂时取不到天气”（`WeatherWidgetContent.timeline(for:now:)`）。界面在 `MusicMateShared/WeatherWidgetViews.swift`
/// （与 App 内的调试预览共用），显示什么与点按去哪见 Core 的 `WeatherWidgetContent`。
struct WeatherMusicWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: MusicMateWidgetKind.weatherMusic, provider: WeatherMusicTimelineProvider()) { entry in
            WeatherMusicWidgetEntryView(entry: entry)
        }
        .configurationDisplayName("天气与音乐")
        .description("按当前天气播放适合的歌。")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryCircular, .accessoryRectangular])
        // 插图铺满整个小组件；文字的边距由界面自己留。
        .contentMarginsDisabled()
    }
}

/// 时间线条目：从 `date` 起显示 `display`。
struct WeatherMusicEntry: TimelineEntry {
    let date: Date
    let display: WeatherWidgetDisplay
}

/// WidgetKit 在后台线程调用（本 target 默认 nonisolated），回调是 `@Sendable`。只读 App Group 里的文件，自己不取天气、不联网。
struct WeatherMusicTimelineProvider: TimelineProvider {
    /// 占位（系统先画出轮廓）：示例天气（白天小雨），系统会画成占位样式。
    func placeholder(in context: Context) -> WeatherMusicEntry {
        Self.sampleEntry(now: .now)
    }

    /// 小组件库里的预览用示例（白天小雨）；已添加的小组件要快照时用当前天气（时间线的第一条）。
    func getSnapshot(in context: Context, completion: @escaping @Sendable (WeatherMusicEntry) -> Void) {
        let now = Date.now
        if context.isPreview {
            completion(Self.sampleEntry(now: now))
        } else {
            completion(Self.timeline(now: now).entries.first ?? Self.sampleEntry(now: now))
        }
    }

    func getTimeline(in context: Context, completion: @escaping @Sendable (Timeline<WeatherMusicEntry>) -> Void) {
        completion(Self.timeline(now: .now))
    }

    /// 读文件排时间线；下次重载在最后一条过期时（没有天气时一小时后），App 写入新天气时会主动刷新。
    private static func timeline(now: Date) -> Timeline<WeatherMusicEntry> {
        let containerURL = AppGroup.current?.containerURL()
        let snapshot = containerURL.flatMap(readSnapshot(in:))
        let items = WeatherWidgetContent.timeline(for: snapshot, now: now)
        let displays = WeatherWidgetDisplay.load(items.map(\.state), containerURL: containerURL)
        let entries = zip(items, displays).map { item, display in WeatherMusicEntry(date: item.date, display: display) }
        return Timeline(entries: entries, policy: .after(WeatherWidgetContent.nextRefreshDate(for: snapshot, now: now)))
    }

    /// App 写的天气；文件不在或解不开为 nil（小组件显示“暂时取不到天气”）。
    private static func readSnapshot(in containerURL: URL) -> WeatherWidgetSnapshot? {
        guard let data = try? Data(contentsOf: WeatherWidgetSnapshot.fileURL(in: containerURL)) else { return nil }
        return try? WeatherWidgetSnapshot(jsonData: data)
    }

    /// 示例条目；插图在 App Group 里有就用，没有时界面用渐变底色。
    private static func sampleEntry(now: Date) -> WeatherMusicEntry {
        let state = WeatherWidgetContent.sampleState(now: now)
        let display = WeatherWidgetDisplay.load([state], containerURL: AppGroup.current?.containerURL())
        return WeatherMusicEntry(date: now, display: display.first ?? WeatherWidgetDisplay(state: state))
    }
}

/// 入口视图：读出尺寸交给共用界面（共用界面不读 `widgetFamily`，App 里设不了它）。
struct WeatherMusicWidgetEntryView: View {
    @Environment(\.widgetFamily) private var widgetFamily
    let entry: WeatherMusicEntry

    var body: some View {
        WeatherWidgetView(display: entry.display, family: WeatherWidgetContent.Family(widgetFamily))
    }
}

extension WeatherWidgetContent.Family {
    /// WidgetKit 的尺寸。只支持这四种（`supportedFamilies`），其余按小尺寸画。
    init(_ family: WidgetFamily) {
        switch family {
        case .systemMedium: self = .medium
        case .accessoryCircular: self = .circular
        case .accessoryRectangular: self = .rectangular
        default: self = .small
        }
    }
}
