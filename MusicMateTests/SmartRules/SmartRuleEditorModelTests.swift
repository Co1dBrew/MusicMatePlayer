#if DEBUG_PANEL
import Foundation
import MusicMateCore
import Testing
@testable import MusicMate

/// 测试用的可调时钟。
@MainActor
private final class TestClock {
    var now = Date(timeIntervalSince1970: 1_800_000_000)
}

/// 规则编辑模型、即时预览与资料库快照（PRD FR-LIB-02、E2E-08）。
@MainActor
struct SmartRuleEditorModelTests {
    private static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return calendar
    }

    private func makeModel(rule: SmartRule? = nil, template: SmartRule? = nil) -> SmartRuleEditorModel {
        SmartRuleEditorModel(
            rule: rule,
            template: template,
            calendar: Self.calendar,
            previewDelay: .zero,
            now: { Date(timeIntervalSince1970: 1_800_000_000) }
        )
    }

    private func makeStore() -> SmartRuleStore {
        SmartRuleStore(fileStore: JSONFileStore(
            directory: URL.temporaryDirectory.appending(path: "SmartRuleEditorTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        ))
    }

    @Test func addEditAndRemoveConditions() {
        let model = makeModel()
        model.addCondition(.genre)
        model.addCondition(.playCount)
        model.addCondition(.lastPlayed)
        #expect(model.conditions.map(\.field) == [.genre, .playCount, .lastPlayed])
        #expect(model.predicates[1] == .playCount(.greaterThan, 5))
        #expect(model.predicates[2] == .notPlayedWithinLastDays(30))

        model.conditions[0].text = "摇滚"
        model.conditions[0].textOperator = .contains
        model.conditions[2].playedOperator = .withinLastDays
        model.conditions[2].days = 7
        #expect(model.predicates[0] == .genre(.contains, "摇滚"))
        #expect(model.predicates[2] == .playedWithinLastDays(7))

        model.removeCondition(id: model.conditions[1].id)
        #expect(model.conditions.map(\.field) == [.genre, .lastPlayed])
        model.removeConditions(atOffsets: IndexSet(integer: 0))
        #expect(model.conditions.map(\.field) == [.lastPlayed])
    }

    @Test func dayConditionsBecomeLocalMidnights() throws {
        let calendar = Self.calendar
        let afternoon = try #require(calendar.date(from: DateComponents(year: 2026, month: 3, day: 10, hour: 15, minute: 30)))
        let midnight = try #require(calendar.date(from: DateComponents(year: 2026, month: 3, day: 10)))
        let nextMidnight = try #require(calendar.date(from: DateComponents(year: 2026, month: 3, day: 11)))

        let model = makeModel()
        model.addCondition(.addedDate)
        model.conditions[0].dateOperator = .before
        model.conditions[0].day = afternoon
        #expect(model.predicates == [.addedBefore(midnight)])
        model.conditions[0].dateOperator = .after
        #expect(model.predicates == [.addedAfter(nextMidnight)])
        model.conditions[0].dateOperator = .notWithinLastDays
        model.conditions[0].days = 90
        #expect(model.predicates == [.addedNotWithinLastDays(90)])

        // 重新打开：显示用户选的那一天，原样写回。
        let reopened = makeModel(rule: SmartRule(title: "x", predicates: [.addedAfter(nextMidnight), .addedBefore(midnight)]))
        #expect(reopened.conditions.map(\.dateOperator) == [.after, .before])
        #expect(reopened.conditions.map(\.day) == [midnight, midnight])
        #expect(reopened.predicates == [.addedAfter(nextMidnight), .addedBefore(midnight)])
    }

    @Test func blockingWarningsDisableSave() {
        let model = makeModel()
        model.title = "常听"
        #expect(model.warnings == [.noPredicates])
        #expect(!model.canSave)

        model.addCondition(.genre)
        #expect(model.warnings == [.invalidPredicate(index: 0)])
        #expect(!model.canSave)
        #expect(model.saveBlockReason != nil)
        #expect(model.save(to: makeStore()) == nil)

        model.conditions[0].text = "爵士"
        #expect(model.canSave)

        model.addCondition(.lastPlayed)
        model.conditions[1].days = 0
        #expect(model.warnings.first == .invalidPredicate(index: 1))
        #expect(!model.canSave)

        model.conditions[1].days = 90
        // 降级警告只提示，不阻断。
        #expect(model.warnings == [.lastPlayedMayReflectThisDeviceOnly(predicateIndices: [1])])
        #expect(model.canSave)

        model.title = "  "
        #expect(!model.canSave)
    }

    @Test func saveAddsThenUpdatesRule() throws {
        let store = makeStore()
        let model = makeModel(template: SmartRule(title: "模板", predicates: [.playCount(.greaterThan, 5)]))
        #expect(model.isNew)
        let saved = try #require(model.save(to: store))
        #expect(store.all().map(\.id) == [saved.id])

        let editor = makeModel(rule: saved)
        #expect(!editor.isNew)
        editor.title = "改名"
        editor.conditions[0].threshold = 10
        let updated = try #require(editor.save(to: store))
        #expect(updated.id == saved.id)
        #expect(store.all().count == 1)
        #expect(store.rule(id: saved.id)?.title == "改名")
        #expect(store.rule(id: saved.id)?.predicates == [.playCount(.greaterThan, 10)])
    }

    /// E2E-08：播放次数为 nil 的歌曲单独列入"未知"并注明"播放次数未知"，不当作 0 次误筛。
    @Test func previewListsUnknownPlayCountsSeparately() async throws {
        let repository = MockMusicRepository(latency: .zero)
        let provider = LibrarySnapshotProvider()
        let snapshot = try #require(await provider.load(from: repository))
        let songs = repository.data.librarySongs
        #expect(snapshot.items.count == songs.count)
        let missing = songs.filter { $0.playCount == nil }
        try #require(!missing.isEmpty)

        let model = makeModel(template: SmartRule(title: "常听", predicates: [.playCount(.greaterThan, 5)]))
        await model.setLibrary(snapshot)
        let evaluation = try #require(model.evaluation)
        #expect(evaluation.matchedCount == songs.filter { ($0.playCount ?? -1) > 5 }.count)
        #expect(evaluation.unknownCount == missing.count)
        #expect(evaluation.notMatchedCount == songs.filter { $0.playCount.map { $0 <= 5 } ?? false }.count)
        #expect(Set(evaluation.unknown.map(\.track.ref)) == Set(missing.map(\.ref)))

        let entries = model.unknownEntries(limit: 5)
        #expect(entries.count == min(5, missing.count))
        #expect(entries.allSatisfy { $0.reasons == ["播放次数未知"] && $0.item?.playCount == nil })
        #expect(model.unknownBreakdown() == [
            SmartRuleUnknownBreakdown(predicateIndex: 0, condition: "播放次数 > 5", reason: "播放次数未知", count: missing.count),
        ])
        #expect(model.sampleItems(limit: 10).allSatisfy { ($0.playCount ?? 0) > 5 })
        #expect(model.warnings == [.playCountMayBeMissing(predicateIndices: [0])])

        #expect(model.isPreviewCurrent)
        model.conditions[0].threshold = 6
        #expect(!model.isPreviewCurrent)
        await model.refreshPreview()
        #expect(model.isPreviewCurrent)
        #expect(model.evaluation?.unknownCount == missing.count)
    }

    @Test func unknownReasonsNameTheUndeterminedCondition() {
        let predicates: [RulePredicate] = [.notPlayedWithinLastDays(90), .playCount(.greaterThan, 5), .genre(.equals, "")]
        #expect(SmartRuleText.unknownReasons([0, 1], predicates: predicates) == ["上次播放时间未知", "播放次数未知"])
        #expect(SmartRuleText.unknownReasons([2, 2], predicates: predicates) == ["条件不完整"])
        #expect(SmartRuleText.summary(of: Array(predicates.prefix(2))) == "最近 90 天未播放 且 播放次数 > 5")
    }

    @Test func snapshotPagesCachesAndKeepsMissingFields() async throws {
        let repository = MockMusicRepository(latency: .zero)
        let clock = TestClock()
        let provider = LibrarySnapshotProvider(pageSize: 100, maximumTrackCount: 150, maximumAge: 60, now: { clock.now })
        let first = try #require(await provider.load(from: repository))
        #expect(first.items.count == 150)
        #expect(first.isTruncated)
        #expect(first.ruleTracks.count == 150)
        for (item, track) in zip(first.items, first.ruleTracks) {
            #expect(track.ref == item.ref && track.playCount == item.playCount && track.lastPlayedDate == item.lastPlayedDate)
        }

        clock.now += 30
        let cached = try #require(await provider.load(from: repository))
        #expect(cached.loadedAt == first.loadedAt)

        clock.now += 1
        let refreshed = try #require(await provider.refresh(from: repository))
        #expect(refreshed.loadedAt == clock.now)

        // 换数据仓库：缓存失效，重新拉取。
        clock.now += 1
        let other = MockMusicRepository(latency: .zero)
        let fresh = try #require(await provider.load(from: other))
        #expect(fresh.loadedAt == clock.now)
        #expect(provider.loadedCount == 150)
    }
}
#endif
