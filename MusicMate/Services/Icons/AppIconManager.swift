import Foundation
import MusicMateCore
import Observation
import UIKit

// MARK: - 系统接口

/// 切换 App 图标的系统接口（可注入；单测用假实现）。
@MainActor
protocol IconSetter: AnyObject {
    /// 设备是否支持备用图标。
    var supportsAlternateIcons: Bool { get }
    /// 当前的备用图标名；nil 表示主图标。
    var alternateIconName: String? { get }
    /// 切换图标，nil 恢复主图标。系统会弹出更换提示；失败时系统保持原图标并抛错。
    func setAlternateIconName(_ name: String?) async throws
}

/// 正式实现：`UIApplication.shared`。系统的更换确认由 iOS 控制，这里不绕过。
final class LiveIconSetter: IconSetter {
    var supportsAlternateIcons: Bool { UIApplication.shared.supportsAlternateIcons }
    var alternateIconName: String? { UIApplication.shared.alternateIconName }

    func setAlternateIconName(_ name: String?) async throws {
        try await UIApplication.shared.setAlternateIconName(name)
    }
}

// MARK: - 预置图标

/// 一款预置 App 图标（FR-IC-01）。`id` 与 `ThemeManifest.presetAppIconIDs`、`ThemeStore.selectedIconId` 一致。
nonisolated struct AppIconOption: Identifiable, Hashable, Sendable {
    let id: String
    /// 显示名称。
    let title: String
    /// 备用图标名（asset catalog 里的 appiconset 名）；nil 表示主图标 `AppIcon`。
    let alternateIconName: String?
    /// App 内缩略图（普通 imageset：运行时取不到 appiconset 的图片）。
    let previewImageName: String
    /// 是否需要 Pro（`ProFeature.alternateIcons`）。只有默认图标免费。
    let isPro: Bool

    var isDefault: Bool { alternateIconName == nil }

    /// 首发 4 款，顺序即选择器顺序。备用图标名须与 App target 的 `ASSETCATALOG_COMPILER_ALTERNATE_APPICON_NAMES`
    /// 及 `tools/gen_app_icons.py` 一致。
    static let presets: [AppIconOption] = [
        AppIconOption(id: "default", title: String(localized: "默认"), alternateIconName: nil, previewImageName: "IconPreview-default", isPro: false),
        AppIconOption(id: "noir", title: String(localized: "暗夜金"), alternateIconName: "AppIcon-Noir", previewImageName: "IconPreview-noir", isPro: true),
        AppIconOption(id: "vinyl", title: String(localized: "黑胶"), alternateIconName: "AppIcon-Vinyl", previewImageName: "IconPreview-vinyl", isPro: true),
        AppIconOption(id: "neon", title: String(localized: "霓虹"), alternateIconName: "AppIcon-Neon", previewImageName: "IconPreview-neon", isPro: true),
    ]
}

// MARK: - AppIconManager

/// App 图标（FR-IC-01、PRD 6.2）：预置图标切换与“图标跟随主题”。AppEnvironment 持有唯一实例（`icons`）。
///
/// - 当前图标以系统为准（`currentIconID`），`syncWithSystem()` 时同步到 `ThemeStore.selectedIconId`，切换成功后再写回。
/// - 备用图标需要 Pro；恢复默认永远允许。失败保留原图标，`lastError` 给出原因，可 `retry()`。
/// - 创建时接管 `ThemeStore.onThemeApplied`：开启跟随时，主题应用成功后排队尝试换成主题建议的图标；
///   没有建议、建议不是预置图标、需要 Pro 或设备不支持时保持原图标并设 `followNotice`（提示，不是错误）。
/// - 所有切换依次执行：系统一次处理一个请求（并会弹出更换提示），交错调用可能失败或顺序错乱。
@Observable
final class AppIconManager {
    /// 跟随主题时没有更换图标的原因（提示，不是错误）。
    nonisolated enum FollowNotice: Hashable, Sendable {
        /// 主题没有声明建议图标。
        case noSuggestion(themeName: String)
        /// 主题建议的图标不在 App 预置列表里（E2E-05）。
        case notPreset(themeName: String)
        /// 建议的是备用图标，但还没有 Pro。
        case requiresPro(themeName: String, iconTitle: String)
        /// 设备不支持备用图标。
        case unsupported

        /// 界面文案。
        var message: String {
            switch self {
            case .noSuggestion(let themeName):
                String(localized: "主题“\(themeName)”没有建议的图标，App 图标保持不变。")
            case .notPreset(let themeName):
                String(localized: "主题“\(themeName)”建议的图标不是 App 内置图标，App 图标保持不变。")
            case .requiresPro(let themeName, let iconTitle):
                String(localized: "主题“\(themeName)”建议使用“\(iconTitle)”图标，备用图标需要 Pro，App 图标保持不变。")
            case .unsupported:
                String(localized: "这台设备不支持更换 App 图标，App 图标保持不变。")
            }
        }
    }

    /// 一次切换失败：要换成的图标（重试用）与给用户看的原因。原图标保持不变。
    nonisolated struct Failure: Hashable, Sendable {
        let iconID: String
        let message: String
    }

    /// 切换操作的结果。
    nonisolated enum ChangeResult: Hashable, Sendable {
        /// 已换成目标图标。
        case changed
        /// 目标就是当前图标（或跟随主题时无需处理），没有调用系统。
        case unchanged
        /// 备用图标需要 Pro，没有调用系统。
        case requiresPro
        /// 未知图标、主题没有有效建议或设备不支持，没有调用系统。
        case unavailable
        /// 系统切换失败，保留原图标；原因见 `lastError`，可 `retry()`。
        case failed
    }

    static let defaultIconID = ActiveAppearance.defaultIconId

    /// 预置图标（选择器顺序）。
    let options: [AppIconOption] = AppIconOption.presets
    /// 系统当前实际使用的图标。
    private(set) var currentIconID: String
    /// 正在等系统完成切换（界面据此禁用选择）。
    private(set) var isChanging = false
    /// 最近一次切换失败；成功切换或 `dismissError()` 后清空。
    private(set) var lastError: Failure?
    /// 跟随主题时保持原图标的提示；下一次跟随尝试或 `dismissFollowNotice()` 时清空。
    private(set) var followNotice: FollowNotice?

    @ObservationIgnored private let themes: ThemeStore
    @ObservationIgnored private let setter: any IconSetter
    @ObservationIgnored private let log: AppLog
    @ObservationIgnored private let isUnlocked: @MainActor () -> Bool
    /// 最后一个排队的操作（新操作先等它做完）。
    @ObservationIgnored private var tail: Task<ChangeResult, Never>?

    /// - Parameter isUnlocked: 备用图标是否已解锁（AppEnvironment 传 `entitlements.isUnlocked(.alternateIcons)`）。
    init(themes: ThemeStore, setter: any IconSetter, log: AppLog, isUnlocked: @escaping @MainActor () -> Bool) {
        self.themes = themes
        self.setter = setter
        self.log = log
        self.isUnlocked = isUnlocked
        currentIconID = Self.iconID(forAlternateName: setter.alternateIconName)
        themes.onThemeApplied = { [weak self] theme in
            self?.themeDidApply(theme)
        }
    }

    // MARK: 查询

    /// 设备是否支持备用图标。
    var supportsAlternateIcons: Bool { setter.supportsAlternateIcons }

    /// 当前主题建议的预置图标（不是预置图标时为 nil）。
    var suggestedIconID: String? { themes.activeTheme.manifest.presetAppIconId }

    func option(withID id: String) -> AppIconOption? {
        options.first { $0.id == id }
    }

    /// 是否因为没有 Pro 而不能选。
    func isLocked(_ option: AppIconOption) -> Bool {
        option.isPro && !isUnlocked()
    }

    /// 图标跟随主题（映射 `ThemeStore.iconMode`，默认关闭，修改即保存）。打开时立即按当前主题尝试一次。
    var iconFollowsTheme: Bool {
        get { themes.iconMode == .followTheme }
        set {
            guard newValue != iconFollowsTheme else { return }
            themes.iconMode = newValue ? .followTheme : .manual
            log.info(.icons, "icon follows theme: \(newValue)")
            if newValue {
                let theme = themes.activeTheme
                schedule { [self] in await performFollow(theme) }
            } else {
                followNotice = nil
            }
        }
    }

    // MARK: 修改

    /// 重新读取系统当前图标，并让 `ThemeStore.selectedIconId` 与之一致（例如从备份恢复后系统回到了主图标）。
    /// AppEnvironment.start() 调用（App 已启动，系统状态可靠）；每次切换前也会重新读取。
    func syncWithSystem() {
        refreshCurrentIcon()
        themes.selectedIconId = currentIconID
    }

    /// 换成指定的预置图标（系统会弹出更换提示）。备用图标未解锁返回 `.requiresPro`；恢复默认永远允许。
    /// 成功后更新 `ThemeStore.selectedIconId`；失败保留原图标并设 `lastError`。
    @discardableResult
    func setIcon(id: String) async -> ChangeResult {
        await schedule { [self] in await performSetIcon(id: id) }.value
    }

    /// 重试最近一次失败的切换。
    @discardableResult
    func retry() async -> ChangeResult {
        guard let failure = lastError else { return .unchanged }
        return await setIcon(id: failure.iconID)
    }

    /// Pro 权益确定或变化时由 AppEnvironment 的唯一权益回调调用：失去 Pro 且当前是备用图标 → 换回默认图标。
    func enforceEntitlement(isPro: Bool) {
        guard !isPro else { return }
        schedule { [self] in
            refreshCurrentIcon()
            guard option(withID: currentIconID)?.isPro == true else { return .unchanged }
            log.info(.icons, "pro entitlement lost; reverting to default icon")
            return await change(to: defaultOption)
        }
    }

    func dismissError() {
        lastError = nil
    }

    func dismissFollowNotice() {
        followNotice = nil
    }

    /// 等排队中的图标操作做完（单测、需要确定结果的调用方用）。
    func waitUntilIdle() async {
        _ = await tail?.value
    }

    // MARK: 内部

    private var defaultOption: AppIconOption {
        options.first(where: \.isDefault) ?? options[0]
    }

    private static func iconID(forAlternateName name: String?) -> String {
        guard let name else { return defaultIconID }
        return AppIconOption.presets.first { $0.alternateIconName == name }?.id ?? defaultIconID
    }

    private func refreshCurrentIcon() {
        let id = Self.iconID(forAlternateName: setter.alternateIconName)
        if id != currentIconID {
            currentIconID = id
        }
    }

    @discardableResult
    private func schedule(_ operation: @escaping @MainActor () async -> ChangeResult) -> Task<ChangeResult, Never> {
        let previous = tail
        let task = Task {
            _ = await previous?.value
            return await operation()
        }
        tail = task
        return task
    }

    /// `ThemeStore.onThemeApplied`：开启跟随时排队尝试（不阻塞主题应用）。
    private func themeDidApply(_ theme: ThemeDefinition) {
        guard iconFollowsTheme else { return }
        schedule { [self] in await performFollow(theme) }
    }

    private func performSetIcon(id: String) async -> ChangeResult {
        guard let option = option(withID: id) else {
            log.error(.icons, "set icon: unknown icon id")
            return .unavailable
        }
        if isLocked(option) {
            log.info(.icons, "set icon: \(option.id) requires pro")
            return .requiresPro
        }
        return await change(to: option)
    }

    /// 只在建议的是预置图标且已解锁时切换；否则保持原图标并给出提示（不报错，也不假装成功）。
    private func performFollow(_ theme: ThemeDefinition) async -> ChangeResult {
        // 排队期间关掉了跟随，或又换了主题（之后的那次会再排队）。
        guard iconFollowsTheme, theme.id == themes.activeThemeID else { return .unchanged }
        followNotice = nil
        let themeName = theme.displayName
        guard theme.manifest.suggestedAppIconId != nil else {
            followNotice = .noSuggestion(themeName: themeName)
            return .unavailable
        }
        guard let id = theme.manifest.presetAppIconId, let option = option(withID: id) else {
            followNotice = .notPreset(themeName: themeName)
            log.info(.icons, "follow theme: suggested icon is not a preset; keeping current icon")
            return .unavailable
        }
        refreshCurrentIcon()
        guard option.id != currentIconID else { return .unchanged }
        if isLocked(option) {
            followNotice = .requiresPro(themeName: themeName, iconTitle: option.title)
            log.info(.icons, "follow theme: \(option.id) requires pro; keeping current icon")
            return .requiresPro
        }
        guard setter.supportsAlternateIcons else {
            followNotice = .unsupported
            return .unavailable
        }
        return await change(to: option)
    }

    /// 调系统切换。成功写回 `selectedIconId`；失败保留原图标并设 `lastError`。
    private func change(to option: AppIconOption) async -> ChangeResult {
        refreshCurrentIcon()
        guard option.id != currentIconID else {
            lastError = nil
            themes.selectedIconId = currentIconID
            return .unchanged
        }
        guard setter.supportsAlternateIcons else {
            log.error(.icons, "alternate icons unsupported")
            return .unavailable
        }
        isChanging = true
        defer { isChanging = false }
        do {
            try await setter.setAlternateIconName(option.alternateIconName)
            currentIconID = option.id
            themes.selectedIconId = option.id
            lastError = nil
            log.info(.icons, "icon changed: \(option.id)")
            return .changed
        } catch {
            refreshCurrentIcon()
            let code = AppLog.code(of: error)
            lastError = Failure(
                iconID: option.id,
                message: String(localized: "没能更换 App 图标，已保留原来的图标。请稍后重试（错误码 \(code)）。")
            )
            log.error(.icons, "icon change failed: \(code)")
            return .failed
        }
    }
}
