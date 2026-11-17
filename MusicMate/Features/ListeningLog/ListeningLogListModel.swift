import Foundation
import MusicMateCore
import Observation

/// 收听记录列表的状态（`ListeningLogListView`，可单测）：读最近 365 天的事件，新的在前、最多显示最近 500 条，
/// 按本地日历日分组；歌名与艺人经数据仓库 `resolveTracks` 批量尽力解析，解析不到或失败显示“无法识别的歌曲”，不影响列表显示。
///
/// 两步显示：读到事件即显示列表（未解析的行先显示“正在识别…”），解析完成后补上歌名与艺人。
/// 解析结果在本页内缓存，下拉刷新时已识别的行不再闪回“正在识别…”。只读：Core 没有单条删除接口。
@MainActor
@Observable
final class ListeningLogListModel {
    enum Phase: Equatable {
        /// 正在读取记录（还没有内容）。
        case loading
        /// 365 天内没有记录。
        case empty
        /// 有记录（`content`）。
        case loaded
    }

    private(set) var phase: Phase = .loading
    private(set) var content = ListeningLogListContent()

    @ObservationIgnored private let loadEvents: @MainActor (Date) async -> [ListeningEvent]
    @ObservationIgnored private let resolveTracks: @MainActor ([TrackRef]) async throws -> [TrackItem?]
    @ObservationIgnored private let calendar: Calendar
    @ObservationIgnored private let now: @MainActor () -> Date
    /// 已解析到的曲目（本页内缓存）。
    @ObservationIgnored private var knownTracks: [TrackRef: TrackItem] = [:]

    init(
        loadEvents: @escaping @MainActor (Date) async -> [ListeningEvent],
        resolveTracks: @escaping @MainActor ([TrackRef]) async throws -> [TrackItem?],
        calendar: Calendar = .autoupdatingCurrent,
        now: @escaping @MainActor () -> Date = { Date() }
    ) {
        self.loadEvents = loadEvents
        self.resolveTracks = resolveTracks
        self.calendar = calendar
        self.now = now
    }

    /// 记录经 `ListeningRecorder`（`env.listening`），歌名经当前数据仓库解析。
    convenience init(recorder: ListeningRecorder, repository: any MusicRepository, calendar: Calendar = .autoupdatingCurrent) {
        self.init(
            loadEvents: { await recorder.events(since: $0) },
            resolveTracks: { try await repository.resolveTracks($0) },
            calendar: calendar
        )
    }

    /// 读取（进入页面、下拉刷新）：先显示列表，再解析还不认识的曲目。取消时保持已显示的内容。
    func load() async {
        let now = self.now()
        let all = await loadEvents(ListeningLogListBuilder.lookbackStart(now: now))
        guard !Task.isCancelled else { return }
        let displayed = ListeningLogListBuilder.newestFirst(all)
        guard !displayed.isEmpty else {
            content = ListeningLogListContent()
            phase = .empty
            return
        }
        let missing = ListeningLogListBuilder.distinctRefs(displayed).filter { knownTracks[$0] == nil }
        show(displayed, totalCount: all.count, now: now, namesComplete: missing.isEmpty)
        guard !missing.isEmpty else { return }

        do {
            let resolved = try await resolveTracks(missing)
            for (ref, item) in zip(missing, resolved) {
                if let item { knownTracks[ref] = item }
            }
        } catch {
            // 取消：保留“正在识别…”，下次进入再解析；其他失败一律按解析不到处理，列表照常显示。
            if Task.isCancelled { return }
        }
        show(displayed, totalCount: all.count, now: now, namesComplete: true)
    }

    private func show(_ displayed: [ListeningEvent], totalCount: Int, now: Date, namesComplete: Bool) {
        content = ListeningLogListBuilder.build(
            displayed: displayed, totalCount: totalCount, tracks: knownTracks, namesComplete: namesComplete,
            now: now, calendar: calendar
        )
        phase = .loaded
    }
}

// MARK: - 列表内容（纯数据）

/// 列表内容：按天分组的行与截断说明。
nonisolated struct ListeningLogListContent: Equatable, Sendable {
    /// 按天分组，新的一天在前。
    var sections: [ListeningLogDaySection] = []
    /// 365 天内的记录总数（含没有显示的）。
    var totalCount = 0

    /// 显示的条数（最多 `ListeningLogListBuilder.displayLimit`）。
    var displayedCount: Int { sections.reduce(0) { $0 + $1.rows.count } }
    /// 记录多于显示上限，只显示了最近的一部分。
    var isTruncated: Bool { totalCount > displayedCount }
    /// 截断时的页脚说明。
    var truncationNote: String? {
        isTruncated ? ListeningLogText.truncationNote(limit: displayedCount, total: totalCount) : nil
    }
}

/// 一个本地日历日的记录。
nonisolated struct ListeningLogDaySection: Identifiable, Equatable, Sendable {
    /// 当天 0 点（本地日历）。
    var id: Date
    /// “今天” / “昨天” / 系统格式的日期与星期（如“11月10日 周二”；不是今年时带年份）。
    var title: String
    /// 当天的记录，新的在前。
    var rows: [ListeningLogRow]
    /// 当天的主要天气情境（PRD FR-WX-10，`ListeningWeatherSummary.primaryScene(of:)`）：标题旁显示它的图标。
    /// 当天没有带天气的记录（关着天气、旧记录）时为 nil，不显示图标。
    var weatherScene: WeatherScene? = nil

    /// 标题的无障碍朗读：“11月10日 周二，主要天气：雨天”；没有天气时只读标题。
    var headerAccessibilityLabel: String {
        guard let weatherScene else { return title }
        return String(localized: "\(title)，主要天气：\(weatherScene.displayName)")
    }
}

/// 行的歌名状态。
nonisolated enum ListeningLogRecognition: Equatable, Sendable {
    /// 已解析出歌名与艺人。
    case recognized
    /// 解析不到（或解析失败）：显示“无法识别的歌曲”，不显示 ID。
    case unrecognized
    /// 还在解析。
    case pending
}

/// 一条收听记录的显示内容。
nonisolated struct ListeningLogRow: Identifiable, Equatable, Sendable {
    /// 在显示列表里的序号（新的在前，从 0 开始）。
    var id: Int
    var startAt: Date
    var title: String
    var artistName: String?
    var recognition: ListeningLogRecognition
    /// 开始时刻 HH:mm（24 小时制）。
    var timeText: String
    /// “听了 3 分 12 秒”。
    var durationText: String
    var endReason: ListeningEndReason
    /// 播完 / 跳过 / 切歌 / 中断。
    var endReasonText: String

    /// 第二行：“艺人 · 听了 X”（没有艺人时只有时长）。
    var detailText: String {
        [artistName, durationText].compactMap { $0 }.joined(separator: " · ")
    }

    var accessibilityLabel: String {
        [title, artistName, timeText, durationText, endReasonText].compactMap { $0 }.joined(separator: "，")
    }
}

/// 由事件生成列表内容的纯函数（注入 calendar / now，便于测试跨午夜与时区）。
nonisolated enum ListeningLogListBuilder {
    /// 最多显示的条数。
    static let displayLimit = 500
    /// 读取最近多少天的记录（与 `ListeningLogStore` 的保留期限一致）。
    static let lookbackDays = 365

    static func lookbackStart(now: Date) -> Date {
        now.addingTimeInterval(-Double(lookbackDays) * 86_400)
    }

    /// 按开始时间新的在前（时间相同时后写入的在前），最多 `limit` 条。
    static func newestFirst(_ events: [ListeningEvent], limit: Int = displayLimit) -> [ListeningEvent] {
        events.enumerated()
            .sorted { ($0.element.startAt, $0.offset) > ($1.element.startAt, $1.offset) }
            .prefix(max(0, limit))
            .map(\.element)
    }

    /// 要解析的引用：去重，按首次出现的顺序。
    static func distinctRefs(_ events: [ListeningEvent]) -> [TrackRef] {
        var seen = Set<TrackRef>()
        return events.compactMap { seen.insert($0.track).inserted ? $0.track : nil }
    }

    /// `displayed` 须已按 `newestFirst` 排好。`tracks` 里没有的引用：`namesComplete` 时为“无法识别的歌曲”，否则“正在识别…”。
    static func build(
        displayed: [ListeningEvent],
        totalCount: Int,
        tracks: [TrackRef: TrackItem],
        namesComplete: Bool,
        now: Date,
        calendar: Calendar
    ) -> ListeningLogListContent {
        var sections: [ListeningLogDaySection] = []
        /// 与 `sections` 一一对应：每天显示的事件（算当天的主要天气用）。
        var dayEvents: [[ListeningEvent]] = []
        for (index, event) in displayed.enumerated() {
            let row = row(index: index, event: event, track: tracks[event.track], namesComplete: namesComplete, calendar: calendar)
            let day = calendar.startOfDay(for: event.startAt)
            if sections.last?.id == day {
                sections[sections.count - 1].rows.append(row)
                dayEvents[dayEvents.count - 1].append(event)
            } else {
                sections.append(ListeningLogDaySection(
                    id: day, title: ListeningLogText.dayTitle(event.startAt, now: now, calendar: calendar), rows: [row]
                ))
                dayEvents.append([event])
            }
        }
        for index in sections.indices {
            sections[index].weatherScene = ListeningWeatherSummary.primaryScene(of: dayEvents[index])
        }
        return ListeningLogListContent(sections: sections, totalCount: max(totalCount, displayed.count))
    }

    private static func row(
        index: Int, event: ListeningEvent, track: TrackItem?, namesComplete: Bool, calendar: Calendar
    ) -> ListeningLogRow {
        let title: String
        let artist: String?
        let recognition: ListeningLogRecognition
        if let track {
            let name = track.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let artistName = track.artistName.trimmingCharacters(in: .whitespacesAndNewlines)
            title = name.isEmpty ? ListeningLogText.unrecognizedTitle : name
            artist = artistName.isEmpty ? nil : artistName
            recognition = .recognized
        } else {
            title = namesComplete ? ListeningLogText.unrecognizedTitle : ListeningLogText.recognizingTitle
            artist = nil
            recognition = namesComplete ? .unrecognized : .pending
        }
        return ListeningLogRow(
            id: index,
            startAt: event.startAt,
            title: title,
            artistName: artist,
            recognition: recognition,
            timeText: ListeningLogText.time(event.startAt, calendar: calendar),
            durationText: ListeningLogText.listened(seconds: event.observedSeconds),
            endReason: event.endReason,
            endReasonText: ListeningLogText.endReason(event.endReason)
        )
    }
}

// MARK: - 文案

nonisolated extension ListeningLogText {
    static var unrecognizedTitle: String { String(localized: "无法识别的歌曲") }
    static var recognizingTitle: String { String(localized: "正在识别…") }
    static var emptyListTitle: String { String(localized: "还没有记录") }
    static var emptyListDetail: String {
        String(localized: "开启“记录收听日志”后，在本 App 内播放的歌曲会显示在这里。")
    }

    /// 结束方式标签。
    static func endReason(_ reason: ListeningEndReason) -> String {
        switch reason {
        case .completed: String(localized: "播完")
        case .skipped: String(localized: "跳过")
        case .switched: String(localized: "切歌")
        case .interrupted: String(localized: "中断")
        }
    }

    /// “听了 3 分 12 秒”。
    static func listened(seconds: TimeInterval) -> String {
        String(localized: "听了 \(duration(seconds: seconds))")
    }

    /// 时长：“45 秒”“3 分 12 秒”“3 分”“1 小时 2 分”“1 小时”（四舍五入到秒；满 1 小时不再显示秒）。
    static func duration(seconds: TimeInterval) -> String {
        let total = seconds.isFinite ? max(0, Int(seconds.rounded())) : 0
        let hours = total / 3_600, minutes = total % 3_600 / 60, secs = total % 60
        if hours > 0 {
            return minutes > 0 ? String(localized: "\(hours) 小时 \(minutes) 分") : String(localized: "\(hours) 小时")
        }
        if minutes > 0 {
            return secs > 0 ? String(localized: "\(minutes) 分 \(secs) 秒") : String(localized: "\(minutes) 分")
        }
        return String(localized: "\(secs) 秒")
    }

    /// 分组标题：“今天”“昨天”，其余用系统格式的月、日与星期（不是今年时带年份）。
    static func dayTitle(_ date: Date, now: Date, calendar: Calendar) -> String {
        let day = calendar.startOfDay(for: date)
        switch calendar.dateComponents([.day], from: day, to: calendar.startOfDay(for: now)).day {
        case 0?: return String(localized: "今天")
        case 1?: return String(localized: "昨天")
        default: break
        }
        var style = Date.FormatStyle(
            locale: calendar.locale ?? .autoupdatingCurrent, calendar: calendar, timeZone: calendar.timeZone
        )
        .month(.abbreviated).day().weekday(.abbreviated)
        if calendar.component(.year, from: date) != calendar.component(.year, from: now) {
            style = style.year()
        }
        return date.formatted(style)
    }

    /// 开始时刻 HH:mm（24 小时制，按 `calendar` 的时区）。
    static func time(_ date: Date, calendar: Calendar) -> String {
        let format: Date.FormatString = "\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)"
        return date.formatted(Date.VerbatimFormatStyle(format: format, timeZone: calendar.timeZone, calendar: calendar))
    }

    /// 截断时的页脚说明。
    static func truncationNote(limit: Int, total: Int) -> String {
        String(localized: "共 \(total) 条记录，只显示最近 \(limit) 条。")
    }
}
