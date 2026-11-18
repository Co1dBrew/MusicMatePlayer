import Foundation
import Observation

/// 设置 > iCloud 同步的状态与操作（`ICloudSyncSettingsView`，可单测）。开关、状态与删除都经 `SyncCoordinator`（`env.sync`）。
///
/// - 打开前先确认：`setOn(true)` 只弹确认，`confirmEnable()` 才调 `enable()`；确认与打开期间开关显示为打开（打开期间禁用），
///   `enable()` 失败（未登录等）时回到关闭，状态行给出原因。关闭不确认，直接 `disable()`。
/// - 关着时进入页面、回到前台时查一次账户（`refreshAvailability()`）：未登录、空间不足、受限时开关禁用并说明原因（PRD FR-SYNC-01）；
///   暂时不可用、网络不可用只说明原因，开关仍可用（打开时再查）。
/// - 删除 iCloud 中的数据：确认后调用，进行中按钮禁用；成功后协调器已关闭同步，失败时给出原因。
/// - 不做 Pro 门控（同步免费）。
@MainActor
@Observable
final class ICloudSyncSettingsModel {
    private enum EnablePhase {
        case idle
        /// 打开前的确认在显示。
        case confirming
        /// 已确认，`enable()` 还没返回。
        case enabling
    }

    private var enablePhase = EnablePhase.idle
    /// 正在删除 iCloud 中的数据。
    private(set) var isDeleting = false
    /// 最近一次删除失败的原因；再次删除时清空。
    private(set) var deleteFailure: SyncUnavailableReason?

    @ObservationIgnored private let sync: SyncCoordinator

    init(sync: SyncCoordinator) {
        self.sync = sync
    }

    /// 开关的显示：已开启，或正在确认 / 打开（失败再回关）。
    var isOn: Bool {
        enablePhase != .idle || sync.isEnabled
    }

    /// 开关是否禁用：删除进行中、打开中还没开启（查账户）、关着且账户不可用（未登录、空间不足、受限）。
    var isToggleDisabled: Bool {
        if isDeleting { return true }
        if sync.isEnabled { return false }
        if enablePhase == .enabling { return true }
        return blockingReason != nil
    }

    /// 关着时挡住打开的原因（未登录、空间不足、受限）；没有为 nil。
    var blockingReason: SyncUnavailableReason? {
        guard !sync.isEnabled, case .unavailable(let reason) = sync.status, Self.blocksEnabling(reason) else { return nil }
        return reason
    }

    /// 打开前的确认是否在显示（`alert` 的 isPresented）。
    var isConfirmingEnable: Bool {
        enablePhase == .confirming
    }

    /// 开关下面的状态行：开着时“上次同步：…”/“正在同步…”/不可用原因；关着时只在查账户或打开失败后给出原因。
    var statusLine: ICloudSyncStatusLine? {
        ICloudSyncStatusLine(sync.status)
    }

    /// “删除 iCloud 中的数据”是否可用（删除进行中、打开中禁用）。
    var canDelete: Bool {
        !isDeleting && enablePhase != .enabling
    }

    /// 删除失败的说明；没有失败为 nil。
    var deleteFailureText: String? {
        deleteFailure.map(ICloudSyncText.deleteFailure)
    }

    /// 未登录、空间不足、受限时开关禁用；暂时不可用、网络不可用可以再试。
    nonisolated static func blocksEnabling(_ reason: SyncUnavailableReason) -> Bool {
        switch reason {
        case .noAccount, .quotaExceeded, .restricted: true
        case .temporarilyUnavailable, .network: false
        }
    }

    // MARK: 开关

    /// 拨开关：打开只弹确认（确认后才调 `enable()`）；关闭不确认，直接 `disable()`。开关禁用时忽略打开。
    func setOn(_ on: Bool) {
        if on {
            guard enablePhase == .idle, !sync.isEnabled, !isToggleDisabled else { return }
            enablePhase = .confirming
        } else {
            guard sync.isEnabled else { return }
            enablePhase = .idle
            sync.disable()
        }
    }

    /// 确认弹窗消失（点“取消”或被系统收起）：开关回关。点“打开”后已进入打开流程，不受影响。
    func dismissEnableConfirmation() {
        if enablePhase == .confirming {
            enablePhase = .idle
        }
    }

    /// 确认打开：当场进入打开流程（开关保持打开、禁用，不闪回关闭），再调 `enable()`；失败时开关回关，状态行给出原因。
    /// 返回的任务的值为是否已开启；不在确认中时什么也不做。
    @discardableResult
    func confirmEnable() -> Task<Bool, Never> {
        guard enablePhase == .confirming else {
            let isEnabled = sync.isEnabled
            return Task { isEnabled }
        }
        enablePhase = .enabling
        return Task {
            let enabled = await sync.enable()
            if enablePhase == .enabling {
                enablePhase = .idle
            }
            return enabled
        }
    }

    /// 进入页面、回到前台时调用：关着时查一次账户（`SyncCoordinator.refreshAvailability()`）。确认或打开中不查。
    func refreshAvailability() async {
        guard enablePhase == .idle else { return }
        await sync.refreshAvailability()
    }

    // MARK: 删除

    /// 确认删除：当场标记进行中（按钮禁用），再删云端数据；成功后协调器已关闭同步，失败时 `deleteFailure` 给出原因。
    /// 返回的任务的值为是否删除成功；不可删时什么也不做。
    @discardableResult
    func confirmDelete() -> Task<Bool, Never> {
        guard canDelete else { return Task { false } }
        isDeleting = true
        deleteFailure = nil
        return Task {
            defer { isDeleting = false }
            do throws(SyncTransportError) {
                try await sync.deleteCloudData()
                return true
            } catch {
                deleteFailure = error.reason
                return false
            }
        }
    }
}

/// iCloud 同步页开关下面的状态行。
nonisolated enum ICloudSyncStatusLine: Equatable, Sendable {
    /// “上次同步：今天 14:32”。
    case lastSynced(Date)
    /// “正在同步…”。
    case syncing
    /// 不可用原因。
    case unavailable(SyncUnavailableReason)

    /// 由协调器状态得出；关闭（`.off`）时没有状态行。
    init?(_ status: SyncCoordinator.Status) {
        switch status {
        case .off: return nil
        case .syncing: self = .syncing
        case .synced(let date): self = .lastSynced(date)
        case .unavailable(let reason): self = .unavailable(reason)
        }
    }

    func text(now: Date = .now, calendar: Calendar = .current) -> String {
        switch self {
        case .lastSynced(let date): ICloudSyncText.lastSynced(date, now: now, calendar: calendar)
        case .syncing: String(localized: "正在同步…")
        case .unavailable(let reason): ICloudSyncText.reason(reason)
        }
    }

    var systemImage: String {
        switch self {
        case .lastSynced: "checkmark.icloud"
        case .syncing: "arrow.triangle.2.circlepath.icloud"
        case .unavailable: "exclamationmark.icloud"
        }
    }
}

/// “会同步 / 不会同步”里的一行。
nonisolated struct ICloudSyncItem: Identifiable, Hashable, Sendable {
    let title: String
    let systemImage: String

    var id: String { title }
}

/// iCloud 同步的文案（设置页行尾状态、状态行、原因）。
nonisolated enum ICloudSyncText {
    /// 设置页“iCloud 同步”行尾：关闭 / 已开启 / 同步中 / 不可用。
    static func summary(_ status: SyncCoordinator.Status) -> String {
        switch status {
        case .off: String(localized: "关闭")
        case .syncing: String(localized: "同步中")
        case .synced: String(localized: "已开启")
        case .unavailable: String(localized: "不可用")
        }
    }

    /// 不可用的原因（状态行；关着时查账户、打开失败也用它）。
    static func reason(_ reason: SyncUnavailableReason) -> String {
        switch reason {
        case .noAccount: String(localized: "未登录 iCloud。在系统“设置”里登录 Apple 账户后再打开。")
        case .quotaExceeded: String(localized: "iCloud 空间不足。清理 iCloud 空间后再试。")
        case .restricted: String(localized: "这台设备不允许使用 iCloud（可能受屏幕使用时间或设备管理限制）。")
        case .temporarilyUnavailable: String(localized: "iCloud 暂时不可用，稍后会自动重试。")
        case .network: String(localized: "网络不可用，联网后会自动同步。")
        }
    }

    /// 删除 iCloud 中的数据失败的说明（删除不会自动重试，不用状态行那句“稍后会自动重试 / 联网后会自动同步”）。
    static func deleteFailure(_ reason: SyncUnavailableReason) -> String {
        switch reason {
        case .noAccount: String(localized: "删除失败：未登录 iCloud。")
        case .quotaExceeded: String(localized: "删除失败：iCloud 空间不足。")
        case .restricted: String(localized: "删除失败：这台设备不允许使用 iCloud。")
        case .temporarilyUnavailable: String(localized: "删除失败：iCloud 暂时不可用，请稍后再试。")
        case .network: String(localized: "删除失败：网络不可用，联网后再试。")
        }
    }

    /// “上次同步：今天 14:32”：今天 / 昨天，更早为月日（不是今年时带年份）；时刻 24 小时制，按 `calendar` 的时区。
    static func lastSynced(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        let day: String
        switch calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day {
        case let days? where days <= 0:
            day = String(localized: "今天")
        case 1?:
            day = String(localized: "昨天")
        default:
            var style = Date.FormatStyle(
                locale: calendar.locale ?? .autoupdatingCurrent, calendar: calendar, timeZone: calendar.timeZone
            )
            .month(.abbreviated).day()
            if calendar.component(.year, from: date) != calendar.component(.year, from: now) {
                style = style.year()
            }
            day = date.formatted(style)
        }
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        let time = String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
        return String(localized: "上次同步：\(day) \(time)")
    }

    /// 会同步的内容。
    static let syncedItems: [ICloudSyncItem] = [
        ICloudSyncItem(title: String(localized: "MusicMate 歌单（含快速收藏歌单的选择）"), systemImage: "music.note.list"),
        ICloudSyncItem(title: String(localized: "智能歌单规则及同步到 Apple Music 的记录"), systemImage: "wand.and.stars"),
        ICloudSyncItem(title: String(localized: "收听日志（含天气）"), systemImage: "clock.arrow.circlepath"),
        ICloudSyncItem(title: String(localized: "搜索与识曲记录"), systemImage: "magnifyingglass"),
        ICloudSyncItem(title: String(localized: "设置（个性化开关、天气位置与提醒、外观）"), systemImage: "gearshape"),
        ICloudSyncItem(title: String(localized: "“猜你喜欢”的记忆"), systemImage: "sparkles"),
    ]

    /// 不会同步的内容。
    static let notSyncedItems: [ICloudSyncItem] = [
        ICloudSyncItem(title: String(localized: "播放队列与进度"), systemImage: "list.number"),
        ICloudSyncItem(title: String(localized: "每日推荐（每台设备各自生成）"), systemImage: "calendar"),
        ICloudSyncItem(title: String(localized: "导入的主题包（只同步当前主题的名字）"), systemImage: "paintpalette"),
        ICloudSyncItem(title: String(localized: "Pro 购买（通过 App Store 恢复）"), systemImage: "cart"),
    ]
}
