import Foundation
import MusicMateCore
import Testing
@testable import MusicMate

// MARK: - 测试辅助

/// 手动拨动的时钟（整秒起点）。
@MainActor
private final class SettingsClock {
    var now = Date(timeIntervalSinceReferenceDate: Date.now.timeIntervalSinceReferenceDate.rounded())
}

/// 临时目录里的偏好存储 + 真实 `ListeningLogStore`（`available: false` 时为 nil）+ 记录器；模型每次新建，模拟再次进入页面。
@MainActor
private struct SettingsHarness {
    let store: JSONFileStore
    let clock: SettingsClock
    let recorder: ListeningRecorder

    init(available: Bool = true, preferences: AppPreferences? = nil) {
        let root = URL.temporaryDirectory
            .appending(path: "ListeningLogSettingsModelTests/\(UUID().uuidString)", directoryHint: .isDirectory)
        let store = JSONFileStore(directory: root.appending(path: "Store", directoryHint: .isDirectory))
        if let preferences { try? store.save(preferences, forKey: .preferences) }
        let clock = SettingsClock()
        let logStore = available
            ? ListeningLogStore(directory: root.appending(path: "ListeningLog", directoryHint: .isDirectory))
            : nil
        self.store = store
        self.clock = clock
        recorder = ListeningRecorder(logStore: logStore, store: store, log: AppLog(), now: { clock.now })
    }

    var preferences: AppPreferences? {
        store.load(AppPreferences.self, forKey: .preferences)
    }

    func makeModel() -> ListeningLogSettingsModel {
        ListeningLogSettingsModel(recorder: recorder, store: store, log: AppLog())
    }

    /// 播一首 30 秒后停止：写出一条记录（需已开启）。
    func recordOneEvent(_ number: Int) {
        let track = TrackItem(
            id: "t\(number)",
            ref: TrackRef(catalogId: "c\(number)")!,
            title: "Song \(number)",
            artistName: "Artist",
            duration: 300,
            source: .catalog
        )
        recorder.handle(.started(track, duration: 300))
        clock.now += 30
        recorder.handle(.stopped)
    }
}

// MARK: - 测试

@MainActor
struct ListeningLogSettingsModelTests {
    // MARK: 邀请卡

    @Test func inviteShowsOnFirstVisitAndNotAfterDeclining() {
        let harness = SettingsHarness(preferences: AppPreferences(hasCompletedOnboarding: true))
        let model = harness.makeModel()
        #expect(model.showsInvite)
        #expect(!model.isEnabled)

        model.declineInvite()
        #expect(!model.showsInvite)
        #expect(!model.isEnabled)
        #expect(harness.preferences?.showsListeningLogInvite == false)
        #expect(harness.preferences?.listeningLogEnabled == false)
        #expect(harness.preferences?.hasCompletedOnboarding == true) // 保留其他偏好
        #expect(!harness.makeModel().showsInvite) // 再次进入也不再邀请
    }

    @Test func acceptingTheInviteEnablesRecordingAndIsRemembered() {
        let harness = SettingsHarness()
        let model = harness.makeModel()
        #expect(harness.preferences == nil) // 只是进入页面不写偏好

        model.acceptInvite()
        #expect(model.isEnabled && harness.recorder.isEnabled)
        #expect(!model.showsInvite)
        #expect(harness.preferences?.listeningLogEnabled == true)
        #expect(harness.preferences?.showsListeningLogInvite == false)

        // 之后关掉开关：邀请也不会再出现。
        model.setEnabled(false)
        #expect(!model.showsInvite)
        let reopened = harness.makeModel()
        #expect(!reopened.showsInvite && !reopened.isEnabled)
    }

    @Test func inviteIsHiddenWhileRecordingIsOn() {
        // 偏好里已开启、邀请标记仍是默认 true：不显示，也不改标记。
        let harness = SettingsHarness(preferences: AppPreferences(listeningLogEnabled: true))
        #expect(!harness.makeModel().showsInvite)
        #expect(harness.preferences?.showsListeningLogInvite == true)
    }

    // MARK: 开关

    @Test func togglingWritesThePreferenceAndEndsTheInvite() {
        let harness = SettingsHarness(preferences: AppPreferences(hasCompletedOnboarding: true))
        let model = harness.makeModel()
        model.setEnabled(true)
        #expect(model.isEnabled && harness.recorder.isEnabled)
        #expect(!model.showsInvite)
        #expect(harness.preferences?.listeningLogEnabled == true)
        #expect(harness.preferences?.showsListeningLogInvite == false)
        #expect(harness.preferences?.hasCompletedOnboarding == true)

        model.setEnabled(false)
        #expect(!model.isEnabled && !harness.recorder.isEnabled)
        #expect(harness.preferences?.listeningLogEnabled == false)
        #expect(!harness.makeModel().showsInvite)
    }

    // MARK: 条数与清除

    @Test func countsRecordsAndClearingResetsToZero() async {
        let harness = SettingsHarness(preferences: AppPreferences(listeningLogEnabled: true))
        let model = harness.makeModel()
        #expect(model.eventCount == nil)
        #expect(model.countText == "正在统计…")
        await model.refreshCount()
        #expect(model.eventCount == 0)
        #expect(model.countText == "还没有记录")
        #expect(!model.hasRecords)

        harness.recordOneEvent(1)
        harness.recordOneEvent(2)
        await model.refreshCount()
        #expect(model.eventCount == 2)
        #expect(model.countText == "共 2 条记录")
        #expect(model.hasRecords)

        #expect(await model.clearAll())
        #expect(model.eventCount == 0)
        #expect(model.countText == "还没有记录")
        #expect(model.clearFailureCode == nil)
        #expect(!model.isClearing)
        #expect(await harness.recorder.eventCount() == 0)
        #expect(model.isEnabled) // 清除不改开关
    }

    // MARK: 不可用

    @Test func unavailableLogDisablesTheSwitchAndHidesTheInvite() async {
        let harness = SettingsHarness(available: false)
        let model = harness.makeModel()
        #expect(!model.isAvailable)
        #expect(!model.showsInvite)

        model.setEnabled(true) // 开关在界面上是禁用的；直接调用也不改状态、不写偏好
        #expect(!model.isEnabled)
        #expect(harness.preferences == nil)

        await model.refreshCount()
        #expect(model.countText == "还没有记录")
        #expect(!model.hasRecords)
        #expect(await model.clearAll())
        #expect(model.clearFailureCode == nil)
    }

    // MARK: 文案

    @Test func copyMatchesTheStoreLimitsAndStatus() {
        // 说明区写的是“365 天、5 万条”，与 ListeningLogStore 的默认上限一致。
        #expect(ListeningLogStore.defaultRetentionDays == 365)
        #expect(ListeningLogStore.defaultMaxEventCount == 50_000)
        #expect(ListeningLogText.facts.contains { $0.detail.contains("365 天") && $0.detail.contains("5 万条") })
        #expect(Set(ListeningLogText.facts.map(\.id)).count == ListeningLogText.facts.count)
        #expect(ListeningLogText.status(isEnabled: true) == "已开启")
        #expect(ListeningLogText.status(isEnabled: false) == "已关闭")
        #expect(ListeningLogText.clearFailure(code: "E1").contains("E1"))
    }
}
