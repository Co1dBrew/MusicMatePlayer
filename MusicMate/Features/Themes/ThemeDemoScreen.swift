#if DEBUG_PANEL
import SwiftUI

/// 截图钩子（模拟器截图与文档用）：启动参数 `-MMDemoScreen <值>` 直接打开指定界面。主题不是标签：都是跳过首启、
/// 切到设置标签，再在设置导航栈里推入（`settingsRoute`，`AppRouter.openSettings(_:)`；由 `RootView` 处理）。
/// - `themeCenter`：设置 → 主题中心
/// - `themePreview:<主题ID>`：设置 → 主题中心 + 该主题的预览
/// - `iconPicker`：设置 → App 图标
/// - `importReview:<.mtheme 绝对路径>`：设置 → 主题中心 + 导入面板（为了看到检查结果，会模拟 Pro）
///
///     xcrun simctl launch <UDID> <bundle id> -MMDemoScreen themePreview:app.musicmate.noir
enum ThemeDemoScreen: Equatable {
    case themeCenter
    case themePreview(themeID: String)
    case iconPicker
    case importReview(path: String)

    static let argument = "-MMDemoScreen"

    /// 从启动参数读取；没有或认不出时为 nil（正常启动）。
    static func fromLaunchArguments(_ arguments: [String] = ProcessInfo.processInfo.arguments) -> ThemeDemoScreen? {
        guard let index = arguments.firstIndex(of: argument), arguments.indices.contains(index + 1) else { return nil }
        return parse(arguments[index + 1])
    }

    static func parse(_ value: String) -> ThemeDemoScreen? {
        switch value {
        case "themeCenter": return .themeCenter
        case "iconPicker": return .iconPicker
        default: break
        }
        let previewPrefix = "themePreview:"
        if value.hasPrefix(previewPrefix) {
            let themeID = String(value.dropFirst(previewPrefix.count))
            return themeID.isEmpty ? nil : .themePreview(themeID: themeID)
        }
        let importPrefix = "importReview:"
        if value.hasPrefix(importPrefix) {
            let path = String(value.dropFirst(importPrefix.count))
            return path.hasPrefix("/") ? .importReview(path: path) : nil
        }
        return nil
    }

    /// 在设置导航栈里推入的页（和正式入口“设置 > 外观 > 主题 / App 图标”同一个目的地）。
    var settingsRoute: SettingsRoute {
        switch self {
        case .themeCenter, .importReview: .themeCenter
        case .themePreview(let themeID): .themePreview(themeID: themeID)
        case .iconPicker: .appIcon
        }
    }
}
#endif
