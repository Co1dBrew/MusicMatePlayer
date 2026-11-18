import Foundation
import MusicMateCore
import Observation

/// 外观的唯一入口（PRD FR-TH-01/03、6.2、12.3；ARCHITECTURE 第 4 节）：主题列表、当前主题、外观策略，
/// 以及 `ActiveAppearance`（主题、外观策略、图标方式、选中的图标）的读写与持久化。
///
/// - 主题列表 = 内置主题（`BuiltInThemes`）+ 已导入主题（`register(installed:)`，由 T2 接 Core 的 ThemeLibrary 后调用；
///   导入、删除、重命名都在那边完成，完成后把完整列表交给这里）。
/// - 只管渲染：不持有、也不调用 `PlayerCoordinator`，切换主题、外观策略不会触发任何播放命令。
/// - 不读 Pro 状态：需要判断时由调用方传入 `isPro`（`isLocked(_:isPro:)`、`enforceEntitlement(isPro:)`）。
/// - 启动时读取 `ActiveAppearance`：文件缺失或损坏、主题未知、图标未知时回退默认值（损坏的文件由 JSONFileStore 隔离）。
///   未知主题若不是内置 ID（可能是 ThemeLibrary 还没加载的导入主题），先按默认主题渲染并保留这个选择，
///   `register(installed:)` 带上它时自动恢复，列表里没有就回退默认主题。
@MainActor
@Observable
final class ThemeStore {
    /// 需要界面提示用户的事件；展示后调用 `dismissNotice()`。
    nonisolated enum Notice: Hashable, Sendable {
        /// Pro 权益失效（撤销、退款、过期），当前主题需要 Pro，已切回默认主题。
        case proThemeRevoked(themeName: String)

        var message: String {
            switch self {
            case .proThemeRevoked(let themeName):
                String(localized: "“\(themeName)”需要 Pro，已切换回默认主题。", comment: "Pro 失效后主题回退的提示")
            }
        }
    }

    /// 内置主题（固定顺序，免费在前）。
    let builtInThemes: [ThemeDefinition] = BuiltInThemes.all
    /// 已导入主题（`register(installed:)` 设置）。
    private(set) var installedThemes: [ThemeDefinition] = []
    /// 主题中心列表：内置在前，导入在后。
    var themes: [ThemeDefinition] { builtInThemes + installedThemes }

    /// 当前渲染的主题。
    private(set) var activeTheme: ThemeDefinition
    var activeThemeID: String { activeTheme.id }
    /// 用户选的主题（已保存的 `ActiveAppearance.themeId`）：通常等于 `activeThemeID`，选中的导入主题尚未注册时不同。
    /// iCloud 同步读它，免得启动时还没注册的导入主题被当成换成了默认主题。
    var selectedThemeID: String { settings.themeId }

    /// 外观策略：跟随系统 / 浅色 / 深色（`setAppearanceMode(_:)` 修改）。
    var appearanceMode: AppearanceMode { settings.appearanceMode }

    /// App 图标的选择方式（供 AppIconManager 使用；修改即保存）。
    var iconMode: IconMode {
        get { settings.iconMode }
        set {
            guard newValue != settings.iconMode else { return }
            settings.iconMode = newValue
            persist()
        }
    }

    /// 天气背景效果开关（设置 > 外观，FR-WX-09；默认关，修改即保存到 ActiveAppearance）。只控制渲染，不碰播放。
    var weatherBackgroundEffectsEnabled: Bool {
        get { settings.weatherBackgroundEffectsEnabled }
        set {
            guard newValue != settings.weatherBackgroundEffectsEnabled else { return }
            settings.weatherBackgroundEffectsEnabled = newValue
            persist()
        }
    }

    /// 选中的 App 图标 ID（供 AppIconManager 使用；修改即保存）。只接受预置图标
    /// （`ThemeManifest.presetAppIconIDs`），其他值忽略并记日志。
    var selectedIconId: String {
        get { settings.selectedIconId }
        set {
            guard Self.isPresetIconID(newValue) else {
                log.error(.theme, "ignored unknown app icon id")
                return
            }
            guard newValue != settings.selectedIconId else { return }
            settings.selectedIconId = newValue
            persist()
        }
    }

    /// 待展示的提示（例如 Pro 失效后主题被切回默认）。
    private(set) var notice: Notice?

    /// `apply(themeID:)` 成功后调用（用户主动应用主题；回退默认、强制默认、注册导入主题都不调用）。
    /// AppIconManager 创建时接管，用于“图标跟随主题”；主题应用不等待、也不依赖图标切换的结果。
    @ObservationIgnored var onThemeApplied: (@MainActor (ThemeDefinition) -> Void)?

    /// 外观设置（`ActiveAppearance`：主题选择、图标方式、天气背景效果等）每次保存后调用，含回退默认主题与同步写回。
    /// 由 `SettingsSyncAdapter` 设置（FR-SYNC-01）。
    @ObservationIgnored var onAppearanceChange: (@MainActor () -> Void)?

    /// 已保存的外观设置。`settings.themeId` 是用户的选择：通常等于 `activeThemeID`，只有选中的导入主题尚未注册时不同。
    private var settings: ActiveAppearance

    @ObservationIgnored private let store: JSONFileStore
    @ObservationIgnored private let log: AppLog

    init(store: JSONFileStore, log: AppLog) {
        self.store = store
        self.log = log
        let fileExists = store.exists(forKey: .activeAppearance)
        var settings = store.load(ActiveAppearance.self, forKey: .activeAppearance) ?? .default
        if fileExists, !store.exists(forKey: .activeAppearance) {
            log.error(.theme, "active appearance file was corrupt; using defaults")
        }
        if !Self.isPresetIconID(settings.selectedIconId) {
            log.error(.theme, "stored app icon id unknown; using default icon")
            settings.selectedIconId = ActiveAppearance.defaultIconId
        }
        var active = BuiltInThemes.defaultTheme
        if let theme = BuiltInThemes.definition(id: settings.themeId) {
            active = theme
        } else if Self.isReservedID(settings.themeId) {
            // 内置前缀的未知 ID（已下线的内置主题）不可能再出现：直接回退。
            log.error(.theme, "stored built-in theme id unknown; using default theme")
            settings.themeId = BuiltInThemes.defaultID
        } else {
            log.info(.theme, "stored theme not registered yet; rendering default theme until imported themes load")
        }
        self.settings = settings
        self.activeTheme = active
    }

    // MARK: 查询

    func theme(withID id: String) -> ThemeDefinition? {
        themes.first { $0.id == id }
    }

    /// 是否需要 Pro：Pro 内置主题与全部导入主题。
    static func requiresPro(_ theme: ThemeDefinition) -> Bool {
        theme.isPremium || !theme.isBuiltIn
    }

    /// 当前权益下这个主题是否锁定（主题中心显示锁标、点“应用”前先走付费墙）。
    func isLocked(_ theme: ThemeDefinition, isPro: Bool) -> Bool {
        !isPro && Self.requiresPro(theme)
    }

    // MARK: 渲染

    /// 当前主题按外观策略与系统外观解析出的 Token（根视图用）。
    func resolvedTokens(systemIsDark: Bool) -> ResolvedThemeTokens {
        resolvedTokens(for: activeTheme, systemIsDark: systemIsDark)
    }

    /// 任意主题按当前外观策略解析（主题中心预览用，不改全局状态）。
    func resolvedTokens(for theme: ThemeDefinition, systemIsDark: Bool) -> ResolvedThemeTokens {
        Self.resolve(theme, policy: appearanceMode, systemIsDark: systemIsDark)
    }

    /// 导入主题先过 `ThemeValidator.checkReadability`，用回退后的 manifest 解析；
    /// 结果里的 `contrastFallbacks` 仍填这个模式实际发生的回退（供提示、调试面板使用）。
    nonisolated static func resolve(
        _ theme: ThemeDefinition,
        policy: AppearanceMode,
        systemIsDark: Bool
    ) -> ResolvedThemeTokens {
        guard !theme.isBuiltIn else {
            return ThemeResolver.resolve(theme.manifest, policy: policy, systemIsDark: systemIsDark)
        }
        let report = ThemeValidator.checkReadability(theme.manifest)
        var resolved = ThemeResolver.resolve(report.manifest, policy: policy, systemIsDark: systemIsDark)
        if !resolved.usedModeFallback {
            resolved.contrastFallbacks = report.fallbacks.filter { $0.mode == resolved.mode }
        }
        return resolved
    }

    // MARK: 修改

    /// 切换主题并保存。只换渲染状态，不触发任何播放命令。
    /// 未知 ID 回退默认主题（记日志）并返回 false。Pro 门控由调用方先用 `isLocked(_:isPro:)` 判断。
    @discardableResult
    func apply(themeID: String) -> Bool {
        guard let theme = theme(withID: themeID) else {
            log.error(.theme, "apply: unknown theme id; falling back to default theme")
            activate(BuiltInThemes.defaultTheme)
            return false
        }
        clearRevertedTheme()
        activate(theme)
        log.info(.theme, "applied theme \(Self.logLabel(for: theme))")
        onThemeApplied?(theme)
        return true
    }

    /// 修改外观策略并保存。
    func setAppearanceMode(_ mode: AppearanceMode) {
        guard mode != settings.appearanceMode else { return }
        settings.appearanceMode = mode
        persist()
        log.info(.theme, "appearance mode: \(mode.rawValue)")
    }

    /// 强制切回内置默认主题并保存（调试面板“强制回退默认主题”、崩溃恢复、资源失效时用）。外观策略与图标设置不变。
    func forceDefaultTheme() {
        clearRevertedTheme()
        activate(BuiltInThemes.defaultTheme)
        log.info(.theme, "forced default theme")
    }

    /// Pro 权益确定或变化时由 AppEnvironment 调用（EntitlementStore 接入后）。只传已确定的状态
    /// （缓存的 ProEntitlement 或 StoreKit 核对结果），权益未知时不要传 false，否则会误把 Pro 用户的主题切回默认。
    ///
    /// 失去 Pro 且当前主题需要 Pro 时切回默认主题、保存并设置 `notice`；尚未注册的导入主题选择一并放弃（导入主题都要 Pro）。
    func enforceEntitlement(isPro: Bool) {
        guard !isPro else {
            restoreRevertedTheme()
            return
        }
        if isLocked(activeTheme, isPro: false) {
            let name = activeTheme.displayName
            // 记下被切走的主题：权益之后恢复（StoreKit 一时没返回交易、退款后重新购买）时还原。
            settings.revertedThemeId = activeTheme.id
            activate(BuiltInThemes.defaultTheme)
            persist()
            notice = .proThemeRevoked(themeName: name)
            log.info(.theme, "pro entitlement lost; reverted to default theme")
        } else if settings.themeId != activeTheme.id {
            settings.revertedThemeId = settings.themeId
            settings.themeId = activeTheme.id
            persist()
        }
    }

    /// 权益恢复：之前因失去 Pro 被切走的主题还在、且用户之后没有自己换过主题时换回去（图标跟随主题时一并换回），
    /// 并撤掉“已切换回默认主题”的提示。主题已不存在时只清掉记录。
    private func restoreRevertedTheme() {
        guard let themeID = settings.revertedThemeId else { return }
        settings.revertedThemeId = nil
        guard activeTheme.id == BuiltInThemes.defaultID, let theme = theme(withID: themeID) else {
            persist()
            return
        }
        activate(theme)
        persist()
        if case .proThemeRevoked = notice { notice = nil }
        log.info(.theme, "pro entitlement restored; re-applied \(Self.logLabel(for: theme))")
        onThemeApplied?(theme)
    }

    func dismissNotice() {
        notice = nil
    }

    /// 设置已导入主题的完整列表（ThemeLibrary 加载、导入、删除、重命名、替换版本之后调用）。
    /// - 内置主题、与内置 ID 重复、列表内重复的条目忽略（记日志）。
    /// - 用户选中的主题在列表里：渲染新的定义（包括启动时还没注册的导入主题）。
    /// - 不在列表里（已删除或资源失效）：切回默认主题并保存。
    func register(installed: [ThemeDefinition]) {
        var seen = Set(builtInThemes.map(\.id))
        var accepted: [ThemeDefinition] = []
        for theme in installed where !theme.isBuiltIn && seen.insert(theme.id).inserted {
            accepted.append(theme)
        }
        if accepted.count != installed.count {
            log.error(.theme, "register: ignored \(installed.count - accepted.count) built-in or duplicate entries")
        }
        if accepted != installedThemes {
            installedThemes = accepted
        }
        if let selected = theme(withID: settings.themeId) {
            if selected != activeTheme {
                activeTheme = selected
            }
        } else {
            log.error(.theme, "selected imported theme unavailable; falling back to default theme")
            activate(BuiltInThemes.defaultTheme)
        }
    }

    // MARK: 内部

    private func activate(_ theme: ThemeDefinition) {
        if theme != activeTheme {
            activeTheme = theme
        }
        if settings.themeId != theme.id {
            settings.themeId = theme.id
            persist()
        }
    }

    /// 用户自己换了主题：不再还原之前被切走的主题。
    private func clearRevertedTheme() {
        guard settings.revertedThemeId != nil else { return }
        settings.revertedThemeId = nil
        persist()
    }

    private func persist() {
        do {
            try store.save(settings, forKey: .activeAppearance)
        } catch {
            log.error(.theme, "save active appearance failed: \(AppLog.code(of: error))")
        }
        onAppearanceChange?()
    }

    private static func isPresetIconID(_ id: String) -> Bool {
        ThemeManifest.presetAppIconIDs.contains(id)
    }

    private static func isReservedID(_ id: String) -> Bool {
        id.lowercased().hasPrefix(ThemeManifest.reservedIDPrefix)
    }

    /// 日志只记内置主题的 ID；导入主题的 ID 由作者自定，可能含个人信息，只记类别。
    private static func logLabel(for theme: ThemeDefinition) -> String {
        theme.isBuiltIn ? theme.id : "(imported)"
    }
}
