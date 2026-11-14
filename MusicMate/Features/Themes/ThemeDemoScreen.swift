#if DEBUG_PANEL
import SwiftUI

/// 截图钩子（模拟器截图与文档用）：启动参数 `-MMDemoScreen <值>` 直接打开指定界面。
/// - `themeCenter`：主题中心
/// - `themePreview:<主题ID>`：主题中心 + 该主题的预览
/// - `iconPicker`：主题中心 → App 图标
/// - `importReview:<.mtheme 绝对路径>`：主题中心 + 导入面板（为了看到检查结果，会模拟 Pro）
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
}

/// 截图钩子的根视图：和正式入口一样的主题中心，按参数预先打开预览、图标页或导入面板。
struct ThemeDemoRootView: View {
    let screen: ThemeDemoScreen

    @Environment(ThemeImportCoordinator.self) private var themeImport
    @Environment(EntitlementStore.self) private var entitlements
    @State private var path: [ThemeCenterRoute] = []
    @State private var previewTarget: ThemePreviewTarget? = nil
    @State private var didStart = false

    var body: some View {
        NavigationStack(path: $path) {
            ThemeCenterView()
        }
        .sheet(item: $previewTarget) { target in
            ThemePreviewView(themeID: target.id)
        }
        .task {
            guard !didStart else { return }
            didStart = true
            switch screen {
            case .themeCenter:
                break
            case .themePreview(let themeID):
                previewTarget = ThemePreviewTarget(id: themeID)
            case .iconPicker:
                path = [.appIcon]
            case .importReview(let filePath):
                entitlements.simulatedPro = true
                await themeImport.beginImport(from: URL(filePath: filePath))
            }
        }
    }
}
#endif
