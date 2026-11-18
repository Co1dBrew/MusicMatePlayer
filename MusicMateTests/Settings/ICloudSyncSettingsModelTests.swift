import Foundation
import MusicMateCore
import Testing
@testable import MusicMate

/// 设置 > iCloud 同步的模型（FR-SYNC-01）：文案、关着时查账户、打开前确认、打开失败回关、关闭、删除云端数据。
@MainActor
struct ICloudSyncSettingsModelTests {
    private static let shanghai: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        calendar.locale = Locale(identifier: "zh_CN")
        return calendar
    }()

    private func makeModel() -> (SyncTestDevice, ICloudSyncSettingsModel) {
        let device = SyncTestDevice(cloud: MockCloud(), clock: SyncTestClock(), rules: ["r0": "rock"])
        return (device, ICloudSyncSettingsModel(sync: device.coordinator))
    }

    private func date(_ month: Int, _ day: Int, _ hour: Int, _ minute: Int) -> Date {
        Self.shanghai.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute))!
    }

    @Test("设置页行尾状态与不可用原因的文案")
    func summaryAndReasonTexts() {
        #expect(ICloudSyncText.summary(.off) == "关闭")
        #expect(ICloudSyncText.summary(.syncing) == "同步中")
        #expect(ICloudSyncText.summary(.synced(.now)) == "已开启")
        #expect(ICloudSyncText.summary(.unavailable(.network)) == "不可用")
        #expect(ICloudSyncText.reason(.noAccount) == "未登录 iCloud。在系统“设置”里登录 Apple 账户后再打开。")
        #expect(ICloudSyncText.reason(.quotaExceeded) == "iCloud 空间不足。清理 iCloud 空间后再试。")
        #expect(ICloudSyncText.reason(.restricted) == "这台设备不允许使用 iCloud（可能受屏幕使用时间或设备管理限制）。")
        #expect(ICloudSyncText.reason(.temporarilyUnavailable) == "iCloud 暂时不可用，稍后会自动重试。")
        #expect(ICloudSyncText.reason(.network) == "网络不可用，联网后会自动同步。")
    }

    @Test("状态行：上次同步（今天 / 昨天 / 更早）、正在同步、不可用原因；关闭时没有")
    func statusLineTexts() {
        let now = date(11, 18, 15, 0)
        let calendar = Self.shanghai
        #expect(ICloudSyncStatusLine.lastSynced(date(11, 18, 14, 32)).text(now: now, calendar: calendar) == "上次同步：今天 14:32")
        #expect(ICloudSyncStatusLine.lastSynced(date(11, 17, 9, 5)).text(now: now, calendar: calendar) == "上次同步：昨天 09:05")
        let older = ICloudSyncStatusLine.lastSynced(date(11, 10, 8, 0)).text(now: now, calendar: calendar)
        #expect(older == "上次同步：11月10日 08:00")
        #expect(ICloudSyncStatusLine.syncing.text(now: now, calendar: calendar) == "正在同步…")
        #expect(ICloudSyncStatusLine.unavailable(.noAccount).text(now: now, calendar: calendar) == ICloudSyncText.reason(.noAccount))
        #expect(ICloudSyncStatusLine(.off) == nil)
        #expect(ICloudSyncStatusLine(.syncing) == .syncing)
        #expect(ICloudSyncStatusLine(.synced(now)) == .lastSynced(now))
        #expect(ICloudSyncStatusLine(.unavailable(.restricted)) == .unavailable(.restricted))
    }

    @Test("关着进入页面查账户：未登录、空间不足、受限时开关禁用并显示原因；暂时不可用、网络不可用只显示原因",
          arguments: SyncUnavailableReason.allCases)
    func availabilityWhileOff(reason: SyncUnavailableReason) async {
        let (device, model) = makeModel()
        device.transport.accountStatus = .unavailable(reason)
        await model.refreshAvailability()
        #expect(!device.coordinator.isEnabled)
        #expect(!device.transport.isStarted)
        #expect(model.statusLine == .unavailable(reason))
        let blocks = [SyncUnavailableReason.noAccount, .quotaExceeded, .restricted].contains(reason)
        #expect(model.isToggleDisabled == blocks)
        #expect(model.blockingReason == (blocks ? reason : nil))
        model.setOn(true)
        #expect(model.isConfirmingEnable == !blocks)
        model.dismissEnableConfirmation()

        device.transport.accountStatus = .available
        await model.refreshAvailability()
        #expect(device.coordinator.status == .off)
        #expect(model.statusLine == nil)
        #expect(!model.isToggleDisabled)
        #expect(!model.isOn)
    }

    @Test("打开要先确认：拨开关只弹确认，取消回关；确认后才调用 enable，打开中开关保持打开并禁用")
    func enableRequiresConfirmation() async {
        let (device, model) = makeModel()
        model.setOn(true)
        #expect(model.isConfirmingEnable)
        #expect(model.isOn)
        #expect(!device.coordinator.isEnabled)
        #expect(!device.transport.isStarted)
        #expect(device.cloud.records.isEmpty)

        model.dismissEnableConfirmation()
        #expect(!model.isConfirmingEnable)
        #expect(!model.isOn)
        #expect(!device.coordinator.isEnabled)

        model.setOn(true)
        let enabling = model.confirmEnable()
        #expect(!model.isConfirmingEnable)
        #expect(model.isOn)
        #expect(model.isToggleDisabled)
        #expect(!model.canDelete)
        #expect(await enabling.value)
        #expect(device.coordinator.isEnabled)
        #expect(model.isOn)
        #expect(!model.isToggleDisabled)
        #expect(model.canDelete)
        #expect(!device.cloud.records.isEmpty)
        guard case .lastSynced? = model.statusLine else {
            Issue.record("status line is \(String(describing: model.statusLine))")
            return
        }
    }

    @Test("确认后 enable 失败（打开时账户不可用）：开关回关，显示原因；未登录时开关随之禁用")
    func enableFailureTurnsBackOff() async {
        let (device, model) = makeModel()
        await model.refreshAvailability()
        #expect(!model.isToggleDisabled)

        device.transport.accountStatus = .unavailable(.temporarilyUnavailable)
        model.setOn(true)
        #expect(await model.confirmEnable().value == false)
        #expect(!model.isOn)
        #expect(!device.coordinator.isEnabled)
        #expect(model.statusLine == .unavailable(.temporarilyUnavailable))
        #expect(!model.isToggleDisabled)

        device.transport.accountStatus = .unavailable(.noAccount)
        model.setOn(true)
        #expect(await model.confirmEnable().value == false)
        #expect(!model.isOn)
        #expect(model.statusLine == .unavailable(.noAccount))
        #expect(model.isToggleDisabled)
        #expect(device.cloud.records.isEmpty)
    }

    @Test("关闭不确认，直接停止同步；本机与云端数据都保留")
    func disableWithoutConfirmation() async {
        let (device, model) = makeModel()
        model.setOn(true)
        #expect(await model.confirmEnable().value)
        let cloudRecords = device.cloud.records.count
        #expect(cloudRecords > 0)

        model.setOn(false)
        #expect(!model.isConfirmingEnable)
        #expect(!model.isOn)
        #expect(!device.coordinator.isEnabled)
        #expect(model.statusLine == nil)
        #expect(device.cloud.records.count == cloudRecords)
        #expect(device.rules.rules == ["r0": "rock"])
    }

    @Test("删除 iCloud 中的数据：进行中按钮与开关禁用；成功后云端清空、同步关闭，本机数据保留")
    func deleteCloudDataSucceeds() async {
        let (device, model) = makeModel()
        model.setOn(true)
        #expect(await model.confirmEnable().value)
        #expect(!device.cloud.records.isEmpty)

        let deletion = model.confirmDelete()
        #expect(model.isDeleting)
        #expect(!model.canDelete)
        #expect(model.isToggleDisabled)
        #expect(await deletion.value)
        #expect(!model.isDeleting)
        #expect(model.canDelete)
        #expect(model.deleteFailureText == nil)
        #expect(device.cloud.records.isEmpty)
        #expect(!device.coordinator.isEnabled)
        #expect(!model.isOn)
        #expect(device.rules.rules == ["r0": "rock"])
    }

    @Test("删除失败（离线）：显示原因，同步与云端都不变；再删成功时清掉失败说明")
    func deleteCloudDataFails() async {
        let (device, model) = makeModel()
        model.setOn(true)
        #expect(await model.confirmEnable().value)
        device.transport.isOffline = true

        #expect(await model.confirmDelete().value == false)
        #expect(model.deleteFailure == .network)
        #expect(model.deleteFailureText == "删除失败：网络不可用，联网后再试。")
        #expect(!model.isDeleting)
        #expect(device.coordinator.isEnabled)
        #expect(!device.cloud.records.isEmpty)

        device.transport.isOffline = false
        #expect(await model.confirmDelete().value)
        #expect(model.deleteFailure == nil)
        #expect(device.cloud.records.isEmpty)
    }
}
