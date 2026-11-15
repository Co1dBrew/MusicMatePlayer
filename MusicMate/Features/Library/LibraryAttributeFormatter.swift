import Foundation

/// 资料库歌曲属性（流派、播放次数、上次播放、加入时间）的显示文字（纯函数，可单测）。
///
/// 可空字段为 nil 时显示“未知 / 暂无记录”，**不显示 0**（CONVENTIONS：可空字段不得当 0）。
/// 流派例外：没有时整段不显示（行尾与 VoiceOver 都不提流派；真机反馈 UI5：真机资料库常拿不到流派，满屏“流派未知”没有信息量）。
/// 播放次数确实为 0 时显示“未播放过”。日期：今天 / 昨天 / N 天前（一周内），更早显示日期。
nonisolated struct LibraryAttributeFormatter {
    var now: Date
    var calendar: Calendar
    var locale: Locale

    init(now: Date = .now, calendar: Calendar = .current, locale: Locale = .current) {
        self.now = now
        self.calendar = calendar
        self.locale = locale
    }

    /// 第一个流派；没有时为 nil（不显示流派）。
    func genre(_ genreNames: [String]) -> String? {
        Self.firstGenre(genreNames)
    }

    /// “播放 12 次”；0 次“未播放过”；nil“播放次数未知”。
    func playCount(_ count: Int?) -> String {
        guard let count else { return String(localized: "播放次数未知") }
        guard count > 0 else { return String(localized: "未播放过") }
        return String(localized: "播放 \(count) 次")
    }

    /// “3 天前播放”“2025/3/1 播放”；nil“暂无播放记录”。
    func lastPlayed(_ date: Date?) -> String {
        guard let date else { return String(localized: "暂无播放记录") }
        let day = day(date)
        return day.isRelative ? String(localized: "\(day.text)播放") : String(localized: "\(day.text) 播放")
    }

    /// “今天加入”“2025/3/1 加入”；nil“加入时间未知”。
    func dateAdded(_ date: Date?) -> String {
        guard let date else { return String(localized: "加入时间未知") }
        let day = day(date)
        return day.isRelative ? String(localized: "\(day.text)加入") : String(localized: "\(day.text) 加入")
    }

    /// 行尾三行：流派 · 播放次数（流派未知时只有播放次数）；上次播放；加入时间（分行，窄屏也不截掉“播放 / 加入”字样）。
    func summaryLines(for track: TrackItem) -> [String] {
        [
            [genre(track.genreNames), playCount(track.playCount)].compactMap { $0 }.joined(separator: " · "),
            lastPlayed(track.lastPlayedDate),
            dateAdded(track.libraryAddedDate),
        ]
    }

    /// VoiceOver 读的补充说明（加在 TrackRow 的 accessibilityValue 上）；流派未知时不读流派。
    func accessibilityDescription(for track: TrackItem) -> String {
        let genreText = genre(track.genreNames).map { String(localized: "流派 \($0)") }
        return [genreText, playCount(track.playCount), lastPlayed(track.lastPlayedDate), dateAdded(track.libraryAddedDate)]
            .compactMap { $0 }
            .joined(separator: String(localized: "，"))
    }

    /// 相对日期：今天 / 昨天 / N 天前（7 天内，未来的时间算今天）；更早为数字日期（按 `locale`，今年的省略年份）。
    func day(_ date: Date) -> (text: String, isRelative: Bool) {
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        switch days {
        case ..<1: return (String(localized: "今天"), true)
        case 1: return (String(localized: "昨天"), true)
        case 2 ..< 7: return (String(localized: "\(days) 天前"), true)
        default:
            let base = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
            let style = calendar.isDate(date, equalTo: now, toGranularity: .year)
                ? base.month(.defaultDigits).day()
                : base.year().month(.defaultDigits).day()
            return (date.formatted(style), false)
        }
    }

    private static func firstGenre(_ genreNames: [String]) -> String? {
        genreNames.lazy
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
    }
}
