#if DEBUG_PANEL
import Foundation
import MusicMateCore
import Testing
@testable import MusicMate

/// 同步界面流程（准备 → 确认 → 执行 → 结果；已是最新；失败后重试；另存为新歌单）、删除规则、入口门控（E2E-09）。
/// 装配用 `LibraryWriteHarness`（每批 2 首、默认分支 B）。
@MainActor
struct SmartRuleSyncFlowTests {
    @Test func prepareConfirmExecuteShowsResult() async throws {
        let h = LibraryWriteHarness()
        let flow = SmartRuleSyncFlow(service: h.sync)
        flow.begin(rule: h.rule, evaluation: h.evaluate([1, 2, 3]))
        guard case let .reviewing(preparation) = flow.stage else {
            Issue.record("应先显示确认面板")
            return
        }
        #expect(preparation.kind == .createPlaylist)
        #expect(preparation.impact == SyncImpact(addedCount: 3, removedCount: 0, totalCount: 3))
        #expect(h.client.calls.isEmpty, "准备阶段不写入")

        flow.playlistName = "  我的规则歌单 "
        flow.requestConfirmation()
        #expect(flow.isAwaitingFinalConfirmation)
        #expect(SmartSyncText.confirmationMessage(preparation, playlistName: "我的规则歌单").contains("3 首"))
        await flow.confirm()

        let result = try #require(flow.result)
        #expect(result.status == .succeeded)
        #expect(!flow.isAwaitingFinalConfirmation)
        let id = try #require(result.playlistID)
        #expect(h.client.tracks(inPlaylist: id) == h.refs([1, 2, 3]))
        #expect(h.client.name(ofPlaylist: id) == "我的规则歌单")
        #expect(!result.batches.isEmpty)
        #expect(result.batches.allSatisfy { SmartSyncText.batchLine($0).contains("成功") })

        flow.dismiss()
        #expect(!flow.isPresented)
    }

    @Test func upToDateAndNothingMatchedShowNotices() async throws {
        let h = LibraryWriteHarness()
        let flow = SmartRuleSyncFlow(service: h.sync)
        // 还没有同步记录时，没有命中 → 不建空歌单。
        flow.begin(rule: h.rule, evaluation: h.evaluate([]))
        let empty = try #require(flow.preparation)
        #expect(empty.kind == .nothingMatched)
        #expect(!flow.offersSaveAsNew)
        #expect(SmartSyncText.noticeMessage(empty).contains("不会创建空歌单"))
        flow.begin(rule: h.rule, evaluation: h.evaluate([1, 2]))
        flow.requestConfirmation()
        await flow.confirm()
        #expect(flow.result?.status == .succeeded)

        flow.begin(rule: h.rule, evaluation: h.evaluate([1, 2]))
        guard case let .notice(upToDate) = flow.stage else {
            Issue.record("同一快照应显示“已是最新”")
            return
        }
        let playlistID = try #require(upToDate.destinationPlaylistID)
        #expect(upToDate.kind == .upToDate(playlistID: playlistID))
        #expect(SmartSyncText.title(upToDate) == "已是最新")
        #expect(flow.offersSaveAsNew, "分支 B 已是最新时仍可另存为新歌单")
        flow.requestConfirmation()
        #expect(!flow.isAwaitingFinalConfirmation, "不需要写入时没有确认")
    }

    @Test func failedBatchThenRetryWritesOnlyTheRest() async throws {
        let h = LibraryWriteHarness()
        let flow = SmartRuleSyncFlow(service: h.sync)
        h.client.failWrites(after: 1, with: .unknown("test"))
        flow.begin(rule: h.rule, evaluation: h.evaluate([1, 2, 3]))
        flow.requestConfirmation()
        await flow.confirm()

        let failed = try #require(flow.result)
        #expect(failed.status == .failed)
        #expect(failed.canRetry)
        #expect(failed.failedBatchIndex != nil)
        #expect(failed.batches.contains { SmartSyncText.batchLine($0).contains("失败") })
        #expect(!flow.offersSettings)
        let id = try #require(failed.playlistID)

        await flow.retry()
        let retried = try #require(flow.result)
        #expect(retried.status == .succeeded)
        #expect(retried.playlistID == id)
        #expect(h.client.tracks(inPlaylist: id) == h.refs([1, 2, 3]), "只补写剩下的，不重复")
        #expect(h.client.playlistCount == 1)
    }

    @Test func notAuthorizedOffersSettings() async throws {
        let h = LibraryWriteHarness()
        h.auth.isAuthorized = false
        let flow = SmartRuleSyncFlow(service: h.sync)
        flow.begin(rule: h.rule, evaluation: h.evaluate([1]))
        flow.requestConfirmation()
        await flow.confirm()
        #expect(flow.result?.failure == .write(.notAuthorized))
        #expect(flow.offersSettings)
        #expect(flow.result?.canRetry == false)
    }

    @Test func saveAsNewPlaylistBecomesSyncTarget() async throws {
        let h = LibraryWriteHarness()
        let flow = SmartRuleSyncFlow(service: h.sync)
        flow.begin(rule: h.rule, evaluation: h.evaluate([1, 2]))
        flow.requestConfirmation()
        await flow.confirm()
        let original = try #require(flow.result?.playlistID)

        flow.begin(rule: h.rule, evaluation: h.evaluate([2, 3]))
        guard case let .reviewing(update) = flow.stage else {
            Issue.record("有新增时应显示确认面板")
            return
        }
        #expect(update.kind == .updatePlaylist(id: original))
        #expect(update.impact.addedCount == 1)
        #expect(flow.offersSaveAsNew)

        flow.beginSaveAsNew()
        guard case let .reviewing(saveAsNew) = flow.stage else {
            Issue.record("另存为新歌单也要先确认")
            return
        }
        #expect(saveAsNew.isSaveAsNew)
        #expect(saveAsNew.kind == .createPlaylist)
        #expect(!flow.offersSaveAsNew)
        flow.requestConfirmation()
        await flow.confirm()

        let result = try #require(flow.result)
        #expect(result.status == .succeeded)
        let newID = try #require(result.playlistID)
        #expect(newID != original)
        #expect(h.client.tracks(inPlaylist: newID) == h.refs([2, 3]))
        #expect(h.client.tracks(inPlaylist: original) == h.refs([1, 2]))
        #expect(h.sync.currentRecord(forRule: h.rule.id)?.destinationPlaylistID == newID)
    }

    @Test func deletingRuleClearsSyncRecords() async throws {
        let h = LibraryWriteHarness()
        let store = SmartRuleStore(fileStore: h.store)
        try store.add(h.rule)
        let result = await h.sync.execute(h.sync.prepare(rule: h.rule, evaluation: h.evaluate([1])))
        #expect(result.status == .succeeded)

        let model = SmartRuleListModel(store: store, sync: h.sync)
        model.reload()
        #expect(model.rules.map(\.id) == [h.rule.id])
        #expect(model.statuses[h.rule.id] != nil)

        #expect(model.delete(h.rule))
        #expect(store.rule(id: h.rule.id) == nil)
        #expect(h.records.records(forRule: h.rule.id).isEmpty)
        #expect(model.rules.isEmpty)
        #expect(model.statuses.isEmpty)
    }

    @Test func entryIsLockedWithoutPro() {
        let environment = AppEnvironment.preview()
        environment.entitlements.simulatedPro = false
        #expect(SmartRulesEntry.isLocked(environment.entitlements))
        environment.entitlements.simulatedPro = true
        #expect(!SmartRulesEntry.isLocked(environment.entitlements))
    }
}
#endif
