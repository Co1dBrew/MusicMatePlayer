#if DEBUG_PANEL
import Foundation
import MusicMateCore

/// 调试面板的状态与操作（可单测）。只经 AppEnvironment 和各服务的公开接口改状态，不直接碰播放引擎实例。
@Observable
final class DebugPanelModel {
    let environment: AppEnvironment
    /// 能力矩阵探测进行中。
    private(set) var isProbing = false
    /// 最近一次能力矩阵报告（运行后存进 JSONFileStore；进入能力矩阵页时读取）。
    private(set) var capabilityReport: PlaylistCapabilityReport?
    /// 正在写入示例收听日志。
    private(set) var isWritingSampleListeningLog = false
    /// 正在重新生成今天的每日推荐。
    private(set) var isRegeneratingDailyRecommendations = false
    /// “模拟 iCloud 账户”的选择（存一份，Picker 才会刷新；假同步传输本身不是 Observable）。
    private var syncAccountSelection: DebugSyncAccountSimulation

    init(environment: AppEnvironment) {
        self.environment = environment
        syncAccountSelection = DebugSyncAccountSimulation(environment.mockSyncTransport?.accountStatus)
    }

    // MARK: 开关

    /// 真实数据 / Mock：交给 `AppEnvironment.useMockData`（换数据仓库、模拟授权，并经 `player.replaceEngine`
    /// 换引擎；PlayerCoordinator 实例不变）。
    var useMockData: Bool {
        get { environment.useMockData }
        set { environment.useMockData = newValue }
    }

    /// 模拟 Pro：未模拟 / Pro / 非 Pro（`EntitlementStore.simulatedPro`）。
    var proSimulation: DebugProSimulation {
        get { DebugProSimulation(environment.entitlements.simulatedPro) }
        set { environment.entitlements.simulatedPro = newValue.simulatedPro }
    }

    /// 模拟授权状态；nil = 真实状态（`MusicAuthService.simulate(_:)`）。
    var authSimulation: MusicAuthService.SimulatedState? {
        get { environment.auth.simulatedState }
        set { environment.auth.simulate(newValue) }
    }

    /// 折痕 / 保留区域 / 安全区叠加层（`DebugLayoutSettings.shared`）。
    var showsCreaseOverlay: Bool {
        get { DebugLayoutSettings.shared.showsCreaseOverlay }
        set { DebugLayoutSettings.shared.showsCreaseOverlay = newValue }
    }

    /// 天气使用模拟实现（`AppEnvironment.useMockWeather`；模拟器上默认打开）。
    var useMockWeather: Bool {
        get { environment.useMockWeather }
        set { environment.useMockWeather = newValue }
    }

    /// 自然语言选曲使用模拟模型（`AppEnvironment.useMockNaturalSelection`；模拟器上默认打开）。
    var useMockNaturalSelection: Bool {
        get { environment.useMockNaturalSelection }
        set { environment.useMockNaturalSelection = newValue }
    }

    /// 模拟模型的可用性（模拟“不可用”，检查界面是否隐藏入口）；只在使用模拟模型时有意义。
    var mockNaturalSelectionAvailability: NaturalSelectionAvailability {
        get { environment.mockNaturalSelectionGenerator?.availability ?? .available }
        set { environment.mockNaturalSelectionGenerator?.availability = newValue }
    }

    /// 同步分支覆盖（智能歌单同步）：nil = 自动（能力探测报告 → 发布默认 B）；保存在本地存储，重启后仍生效。
    var syncBranchOverride: PlaylistSyncMode? {
        get { environment.smartSync.branchPolicy.debugOverride }
        set { environment.smartSync.branchPolicy.debugOverride = newValue }
    }

    /// 能否模拟 iCloud 账户：只有模拟器调试包用假同步传输（真机构建用 CloudKit，不显示这一项）。
    var canSimulateSyncAccount: Bool { environment.mockSyncTransport != nil }

    /// 模拟 iCloud 账户（可用 / 未登录 / 空间不足）：改假同步传输的账户状态。开着同步时随即通知协调器；
    /// 关着时 iCloud 同步页下次查账户（进入页面、回到前台）时生效。
    var syncAccountSimulation: DebugSyncAccountSimulation {
        get { syncAccountSelection }
        set {
            syncAccountSelection = newValue
            environment.mockSyncTransport?.accountStatus = newValue.accountStatus
        }
    }

    func forceDefaultTheme() {
        environment.themes.forceDefaultTheme()
        environment.router.showNotice("已回退到默认主题", systemImage: "paintpalette")
    }

    // MARK: 工具

    /// 重置首启引导：写回“未完成首启”（保留其他偏好）并立即回到引导页。
    func resetOnboarding() {
        environment.router.resetOnboarding()
    }

    /// 清空本地存储：按需先删除已导入主题，最后清空 JSONFileStore 的全部键。内存里的状态不变，需要重启 App。
    @discardableResult
    func resetLocalStorage(deleteImportedThemes: Bool) -> DebugStorageResetOutcome {
        let themeIDs = deleteImportedThemes ? environment.themes.installedThemes.map(\.id) : []
        let themeImport = environment.themeImport
        let outcome = DebugStorageReset.run(store: environment.store, importedThemeIDs: themeIDs) { id in
            try themeImport.delete(themeID: id)
        }
        capabilityReport = nil
        environment.log.info(.debug, "local storage cleared: themes \(outcome.deletedThemeIDs.count), failures \(outcome.failures.count)")
        return outcome
    }

    /// 写入示例收听日志（`AppEnvironment.writeSampleListeningLog`：当前数据来源资料库前 100 首、最近 30 天、
    /// 未开启记录时一并开启；种子取当前时间，每次不同）。完成后用提示条显示写入条数或错误码。
    func writeSampleListeningLog(now: Date = Date()) async {
        guard !isWritingSampleListeningLog else { return }
        isWritingSampleListeningLog = true
        defer { isWritingSampleListeningLog = false }
        do {
            let count = try await environment.writeSampleListeningLog(
                now: now, seed: UInt64(max(0, now.timeIntervalSince1970))
            )
            if count > 0 {
                environment.router.showNotice("已写入 \(count) 条示例收听日志", systemImage: "checkmark.circle")
            } else {
                environment.router.showNotice("资料库里没有歌曲，未写入示例收听日志", systemImage: "exclamationmark.triangle")
            }
        } catch {
            let code = AppLog.code(of: error)
            environment.log.error(.debug, "write sample listening log failed: \(code)")
            environment.router.showNotice("写入示例收听日志失败（错误码：\(code)）", systemImage: "exclamationmark.triangle")
        }
    }

    /// 忽略缓存重新生成今天的每日推荐（`DailyRecommendationsModel.regenerate()`：按当前数据来源生成，替换缓存里今天的那份，
    /// 前一天的不变）；完成后用提示条显示首数或原因。每日推荐页下次出现（`load()`）时读到新的缓存。
    func regenerateDailyRecommendations() async {
        guard !isRegeneratingDailyRecommendations else { return }
        isRegeneratingDailyRecommendations = true
        defer { isRegeneratingDailyRecommendations = false }
        let daily = DailyRecommendationsModel(environment: environment)
        await daily.regenerate()
        let notice = Self.dailyRegenerationNotice(for: daily.phase)
        environment.router.showNotice(notice.message, systemImage: notice.systemImage)
    }

    /// 重新生成每日推荐后的提示条文案与图标。
    nonisolated static func dailyRegenerationNotice(for phase: DailyRecommendationsPhase) -> (message: String, systemImage: String) {
        switch phase {
        case let .loaded(entries, _, _):
            (String(localized: "已重新生成今天的每日推荐（\(entries.count) 首）"), "checkmark.circle")
        case let .unavailable(message):
            (String(localized: "没有生成出每日推荐：\(message)"), "exclamationmark.triangle")
        case let .failed(reason):
            (String(localized: "重新生成每日推荐失败：\(reason)"), "exclamationmark.triangle")
        case .idle, .loading:
            (String(localized: "每日推荐没有生成出来"), "exclamationmark.triangle")
        }
    }

    // MARK: API 能力矩阵

    func loadSavedCapabilityReport() {
        capabilityReport = environment.store.load(PlaylistCapabilityReport.self, forKey: .playlistCapabilityReport)
    }

    /// 运行探测（默认用调 MusicLibrary 的实时客户端），报告存进 JSONFileStore。
    func runCapabilityProbe(client: (any PlaylistCapabilityClient)? = nil, at date: Date = Date()) async {
        guard !isProbing else { return }
        isProbing = true
        defer { isProbing = false }
        let probe = PlaylistCapabilityProbe(client: client ?? LivePlaylistCapabilityClient())
        let report = await probe.run(at: date, context: Self.probeContext)
        capabilityReport = report
        do {
            try environment.store.save(report, forKey: .playlistCapabilityReport)
        } catch {
            environment.log.error(.debug, "save capability report failed: \(AppLog.code(of: error))")
        }
        environment.log.info(.debug, "capability probe finished: \(report.recommendation.rawValue)")
    }

    /// 报告里的运行环境：版本、构建配置、系统、真机 / 模拟器。
    static var probeContext: String {
        #if targetEnvironment(simulator)
        let device = "模拟器"
        #else
        let device = "真机"
        #endif
        return "MusicMate \(AppVersionInfo.current.displayText) · \(BuildFlavor.configurationName) · \(ProcessInfo.processInfo.operatingSystemVersionString) · \(device)"
    }
}

/// 调试面板“模拟 iCloud 账户”的选项（假同步传输的账户状态）。
nonisolated enum DebugSyncAccountSimulation: String, CaseIterable, Hashable, Sendable {
    case available
    case noAccount
    case quotaExceeded

    /// 由假传输当前的账户状态得出（面板没有的状态算“可用”）。
    init(_ status: SyncAccountStatus?) {
        switch status {
        case .unavailable(.noAccount)?: self = .noAccount
        case .unavailable(.quotaExceeded)?: self = .quotaExceeded
        default: self = .available
        }
    }

    var title: String {
        switch self {
        case .available: "可用"
        case .noAccount: "未登录"
        case .quotaExceeded: "空间不足"
        }
    }

    var accountStatus: SyncAccountStatus {
        switch self {
        case .available: .available
        case .noAccount: .unavailable(.noAccount)
        case .quotaExceeded: .unavailable(.quotaExceeded)
        }
    }
}

/// 模拟 Pro 的三种选择。
nonisolated enum DebugProSimulation: String, CaseIterable, Hashable, Sendable {
    case off
    case pro
    case notPro

    init(_ simulatedPro: Bool?) {
        switch simulatedPro {
        case nil: self = .off
        case true?: self = .pro
        case false?: self = .notPro
        }
    }

    var simulatedPro: Bool? {
        switch self {
        case .off: nil
        case .pro: true
        case .notPro: false
        }
    }

    var title: String {
        switch self {
        case .off: "未模拟"
        case .pro: "Pro"
        case .notPro: "非 Pro"
        }
    }
}

// MARK: - 清空本地存储

nonisolated struct DebugStorageResetOutcome: Equatable, Sendable {
    var deletedThemeIDs: [String] = []
    var failures: [String] = []
    var clearedStore = false
}

enum DebugStorageReset {
    /// 先删已导入主题（删除可能写回外观设置），最后清空 JSONFileStore 的全部键，保证清完后存储为空。
    static func run(
        store: JSONFileStore,
        importedThemeIDs: [String],
        deleteTheme: (String) throws -> Void
    ) -> DebugStorageResetOutcome {
        var outcome = DebugStorageResetOutcome()
        for id in importedThemeIDs {
            do {
                try deleteTheme(id)
                outcome.deletedThemeIDs.append(id)
            } catch {
                outcome.failures.append("删除主题 \(id) 失败：\(AppLog.code(of: error))")
            }
        }
        do {
            try store.removeAll()
            outcome.clearedStore = true
        } catch {
            outcome.failures.append("清空本地存储失败：\(AppLog.code(of: error))")
        }
        return outcome
    }
}

// MARK: - 日志筛选

nonisolated enum DebugLogFilter {
    static let displayLimit = 300

    /// 新的在前；`minimumLevel` 为 nil 时不按级别筛（否则保留该级别及更严重的），`category` 为 nil 时不按分类筛。
    static func apply(
        _ entries: [AppLog.Entry],
        minimumLevel: AppLog.Level?,
        category: AppLog.Category?,
        limit: Int = displayLimit
    ) -> [AppLog.Entry] {
        let levels = AppLog.Level.allCases
        let minimumRank = minimumLevel.flatMap { levels.firstIndex(of: $0) } ?? 0
        var result: [AppLog.Entry] = []
        for entry in entries.reversed() {
            guard result.count < limit else { break }
            let rank = levels.firstIndex(of: entry.level) ?? 0
            guard rank >= minimumRank, category == nil || entry.category == category else { continue }
            result.append(entry)
        }
        return result
    }

    /// 导出文本（按时间先后，格式同 `AppLog.exportText()`）。
    static func exportText(_ newestFirst: [AppLog.Entry]) -> String {
        let style = Date.ISO8601FormatStyle(includingFractionalSeconds: true, timeZone: .current)
        return newestFirst.reversed()
            .map { "\($0.date.formatted(style)) [\($0.level.rawValue)] [\($0.category.rawValue)] \($0.message)" }
            .joined(separator: "\n")
    }

    static func time(_ date: Date) -> String {
        date.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).second(.twoDigits))
    }
}
#endif
