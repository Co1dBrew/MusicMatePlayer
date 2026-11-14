import Foundation

/// Pro（一次性买断）解锁的自有增值功能（PRD 1.4）。
///
/// 门控只出现在这些功能的入口（`EntitlementStore.isUnlocked(_:)`、`ProLockedButton`、`.proPaywall(feature:)`）；
/// 授权、搜索、播放、队列、资料库浏览永远免费，没有任何 Pro 门控（审核条款 4.5.2(i)）。
nonisolated enum ProFeature: String, CaseIterable, Identifiable, Hashable, Sendable {
    /// 导入主题包（FR-TH-02）。
    case importThemes
    /// 需要 Pro 的高级内置主题（免费的只有默认与 Noir 两套）。
    case premiumThemes
    /// 备用 App 图标（FR-IC-01）。
    case alternateIcons
    /// 规则式智能歌单（1.1 推出）。
    case smartRules

    var id: String { rawValue }

    /// 功能名称（购买页、锁定提示用）。
    var title: String {
        switch self {
        case .importThemes: String(localized: "导入主题包")
        case .premiumThemes: String(localized: "全部内置主题")
        case .alternateIcons: String(localized: "备用图标")
        case .smartRules: String(localized: "智能歌单")
        }
    }

    /// 一句话说明。
    var detail: String {
        switch self {
        case .importThemes: String(localized: "从“文件”导入 .mtheme 主题包，换上你喜欢的配色、字体与背景。")
        case .premiumThemes: String(localized: "解锁全部高级内置主题，包括黑胶唱片布局等专属样式。")
        case .alternateIcons: String(localized: "把 App 图标换成与主题相配的备用款式。")
        case .smartRules: String(localized: "按你设定的规则自动生成并更新歌单。")
        }
    }

    /// 尚未推出的功能在购买页标注推出版本；已可用为 nil。
    var availabilityNote: String? {
        switch self {
        case .smartRules: String(localized: "1.1 推出")
        case .importThemes, .premiumThemes, .alternateIcons: nil
        }
    }

    /// SF Symbol 名称。
    var symbolName: String {
        switch self {
        case .importThemes: "square.and.arrow.down"
        case .premiumThemes: "paintpalette"
        case .alternateIcons: "app.badge"
        case .smartRules: "wand.and.stars"
        }
    }
}
