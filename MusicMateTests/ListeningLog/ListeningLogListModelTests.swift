import Foundation
import MusicMateCore
import Testing
@testable import MusicMate

@MainActor
struct ListeningLogListModelTests {
    /// 2026-11-01 00:00 UTC。
    private static let base = Date(timeIntervalSince1970: 1_793_491_200)

    private static func utc(day: Int, hour: Int, minute: Int) -> Date {
        base.addingTimeInterval(Double(day - 1) * 86_400 + Double(hour) * 3_600 + Double(minute) * 60)
    }

    private static func calendar(_ identifier: String) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: identifier)!
        calendar.locale = Locale(identifier: "zh_CN")
        return calendar
    }

    private static func ref(_ id: String) -> TrackRef {
        TrackRef(libraryId: id, isrc: nil)!
    }

    private static func event(
        _ id: String, at date: Date, seconds: TimeInterval = 200, reason: ListeningEndReason = .completed
    ) -> ListeningEvent {
        ListeningEvent(track: ref(id), startAt: date, observedSeconds: seconds, endReason: reason)
    }

    private nonisolated struct ResolveFailure: Error {}

    private final class Calls {
        var since: Date?
        var resolved: [[TrackRef]] = []
    }

    private static func makeModel(
        events: [ListeningEvent],
        tracks: [TrackRef: TrackItem] = [:],
        failsToResolve: Bool = false,
        calendar: Calendar,
        now: Date,
        calls: Calls = Calls()
    ) -> ListeningLogListModel {
        ListeningLogListModel(
            loadEvents: { since in
                calls.since = since
                return events
            },
            resolveTracks: { refs in
                calls.resolved.append(refs)
                if failsToResolve { throw ResolveFailure() }
                return refs.map { tracks[$0] }
            },
            calendar: calendar,
            now: { now }
        )
    }

    // MARK: 分组

    /// 东八区 2026-11-13（周五）00:30：00:10 是今天，前一天 23:50 与 08:00 是昨天，11-10 21:05 显示日期与星期。
    @Test func groupsByLocalDayAcrossMidnight() async {
        let now = Self.utc(day: 12, hour: 16, minute: 30)
        let events = [
            Self.event("i.3", at: Self.utc(day: 12, hour: 0, minute: 0)),
            Self.event("i.1", at: Self.utc(day: 12, hour: 16, minute: 10)),
            Self.event("i.4", at: Self.utc(day: 10, hour: 13, minute: 5)),
            Self.event("i.2", at: Self.utc(day: 12, hour: 15, minute: 50)),
        ]

        let shanghai = Self.makeModel(events: events, calendar: Self.calendar("Asia/Shanghai"), now: now)
        await shanghai.load()
        #expect(shanghai.phase == .loaded)
        let sections = shanghai.content.sections
        #expect(sections.count == 3)
        #expect(sections.prefix(2).map(\.title) == ["今天", "昨天"])
        #expect(sections.last?.title.contains("11月10日") == true)
        #expect(sections.last?.title.contains("周二") == true)
        #expect(sections.map { $0.rows.map(\.timeText) } == [["00:10"], ["23:50", "08:00"], ["21:05"]])

        // 同样的事件按 UTC：都落在同一天（今天），11-10 那条显示日期。
        let utc = Self.makeModel(events: events, calendar: Self.calendar("UTC"), now: now)
        await utc.load()
        #expect(utc.content.sections.map(\.title).first == "今天")
        #expect(utc.content.sections.map { $0.rows.map(\.timeText) } == [["16:10", "15:50", "00:00"], ["13:05"]])
    }

    @Test func otherYearTitleIncludesYear() {
        let calendar = Self.calendar("Asia/Shanghai")
        let now = Self.utc(day: 12, hour: 4, minute: 0)
        let lastYear = now.addingTimeInterval(-340 * 86_400)
        #expect(ListeningLogText.dayTitle(lastYear, now: now, calendar: calendar).contains("2025"))
        #expect(!ListeningLogText.dayTitle(now.addingTimeInterval(-3 * 86_400), now: now, calendar: calendar).contains("2026"))
    }

    // MARK: 倒序与截断

    @Test func newestFirstAndTruncatesTo500() async {
        let now = Self.utc(day: 12, hour: 16, minute: 30)
        // 与 ListeningLogStore 一样按时间升序给出：每小时一条，共 520 条。
        let events = (0 ..< 520).reversed().map { Self.event("i.\($0)", at: now.addingTimeInterval(-Double($0) * 3_600)) }
        let calls = Calls()
        let model = Self.makeModel(events: events, calendar: Self.calendar("Asia/Shanghai"), now: now, calls: calls)
        await model.load()

        #expect(calls.since == now.addingTimeInterval(-365 * 86_400))
        #expect(model.content.totalCount == 520)
        #expect(model.content.displayedCount == ListeningLogListBuilder.displayLimit)
        #expect(model.content.isTruncated)
        #expect(model.content.truncationNote?.contains("只显示最近 500 条") == true)
        let rows = model.content.sections.flatMap(\.rows)
        #expect(rows.first?.startAt == now)
        #expect(rows.last?.startAt == now.addingTimeInterval(-499 * 3_600))
        #expect(rows.map(\.startAt) == rows.map(\.startAt).sorted(by: >))
        // 只解析显示的 500 条，引用去重后一次批量解析。
        #expect(calls.resolved.map(\.count) == [500])

        let exact = Self.makeModel(events: Array(events.suffix(500)), calendar: Self.calendar("Asia/Shanghai"), now: now)
        await exact.load()
        #expect(!exact.content.isTruncated)
        #expect(exact.content.truncationNote == nil)
    }

    @Test func emptyLogShowsEmptyState() async {
        let model = Self.makeModel(events: [], calendar: Self.calendar("UTC"), now: Self.base)
        #expect(model.phase == .loading)
        await model.load()
        #expect(model.phase == .empty)
        #expect(model.content.sections.isEmpty)
        #expect(ListeningLogText.emptyListTitle == "还没有记录")
    }

    // MARK: 解析

    @Test func unresolvedTracksShowFallbackWithoutIDs() async {
        let now = Self.utc(day: 12, hour: 16, minute: 30)
        let known = Self.event("i.known", at: now.addingTimeInterval(-60), seconds: 200)
        let unknown = Self.event("i.secret-id", at: now.addingTimeInterval(-600), seconds: 45, reason: .skipped)
        let again = Self.event("i.known", at: now.addingTimeInterval(-900), seconds: 3_720, reason: .interrupted)
        let item = TrackItem(id: "i.known", ref: known.track, title: "晴天", artistName: "某乐队", source: .library)
        let calls = Calls()
        let model = Self.makeModel(
            events: [again, unknown, known], tracks: [known.track: item],
            calendar: Self.calendar("Asia/Shanghai"), now: now, calls: calls
        )
        await model.load()

        #expect(calls.resolved == [[known.track, unknown.track]])
        let rows = model.content.sections.flatMap(\.rows)
        #expect(rows.map(\.title) == ["晴天", "无法识别的歌曲", "晴天"])
        #expect(rows.map(\.recognition) == [.recognized, .unrecognized, .recognized])
        #expect(rows[0].detailText == "某乐队 · 听了 3 分 20 秒")
        #expect(rows[1].artistName == nil)
        #expect(rows[1].detailText == "听了 45 秒")
        #expect(rows.map(\.endReasonText) == ["播完", "跳过", "中断"])
        #expect(rows[2].durationText == "听了 1 小时 2 分")
        for row in rows {
            #expect(!row.title.contains("secret") && !row.detailText.contains("secret") && !row.accessibilityLabel.contains("secret"))
        }
    }

    @Test func resolveFailureStillShowsList() async {
        let now = Self.utc(day: 12, hour: 16, minute: 30)
        let events = [Self.event("i.a", at: now.addingTimeInterval(-300)), Self.event("i.b", at: now.addingTimeInterval(-60))]
        let model = Self.makeModel(events: events, failsToResolve: true, calendar: Self.calendar("UTC"), now: now)
        await model.load()
        #expect(model.phase == .loaded)
        let rows = model.content.sections.flatMap(\.rows)
        #expect(rows.count == 2)
        #expect(rows.allSatisfy { $0.title == ListeningLogText.unrecognizedTitle && $0.recognition == .unrecognized })
    }

    // MARK: 文案

    @Test func durationAndEndReasonTexts() {
        #expect(ListeningLogText.duration(seconds: 45) == "45 秒")
        #expect(ListeningLogText.duration(seconds: 44.6) == "45 秒")
        #expect(ListeningLogText.duration(seconds: 192) == "3 分 12 秒")
        #expect(ListeningLogText.duration(seconds: 180) == "3 分")
        #expect(ListeningLogText.duration(seconds: 3_600) == "1 小时")
        #expect(ListeningLogText.duration(seconds: 3_720) == "1 小时 2 分")
        #expect(ListeningLogText.duration(seconds: 3_725) == "1 小时 2 分")
        #expect(ListeningLogText.listened(seconds: 192) == "听了 3 分 12 秒")
        #expect(ListeningEndReason.allCases.map(ListeningLogText.endReason) == ["播完", "跳过", "切歌", "中断"])
        #expect(ListeningLogText.time(Self.utc(day: 3, hour: 9, minute: 5), calendar: Self.calendar("UTC")) == "09:05")
        #expect(ListeningLogText.time(Self.utc(day: 3, hour: 15, minute: 7), calendar: Self.calendar("UTC")) == "15:07")
    }
}
