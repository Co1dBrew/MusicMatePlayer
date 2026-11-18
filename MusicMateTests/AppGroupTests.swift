import Foundation
import MusicMateCore
import Testing

/// App Group 标识的读取，以及小组件扩展嵌进 App 包（PRD FR-WX-13）。
struct AppGroupTests {
    @Test func readsTrimmedIdentifier() {
        let group = AppGroup.from(infoDictionary: [AppGroup.infoPlistKey: " group.com.example.musicmate\n"])
        #expect(group?.identifier == "group.com.example.musicmate")
    }

    @Test func rejectsMissingOrInvalidIdentifier() {
        let invalid: [[String: Any]] = [
            [:],
            [AppGroup.infoPlistKey: ""],
            [AppGroup.infoPlistKey: "group."],
            [AppGroup.infoPlistKey: "com.example.musicmate"],
            [AppGroup.infoPlistKey: "group.$(BUNDLE_ID_PREFIX).musicmate"],
            [AppGroup.infoPlistKey: 42],
        ]
        for info in invalid {
            #expect(AppGroup.from(infoDictionary: info) == nil)
        }
        #expect(AppGroup.from(infoDictionary: nil) == nil)
    }

    /// App 的 Info.plist 在构建时展开成 group.<Bundle ID>（Bundle ID 为 <前缀>.musicmate），不写死前缀。
    @Test func appDeclaresExpandedGroup() throws {
        let bundleID = try #require(Bundle.main.bundleIdentifier)
        #expect(AppGroup.current?.identifier == "group.\(bundleID)")
    }

    /// 小组件扩展在 App 的 PlugIns 里：WidgetKit 扩展点，Bundle ID 为 <App>.widgets，组标识与 App 相同。
    @Test func widgetExtensionIsEmbedded() throws {
        let plugIns = try #require(Bundle.main.builtInPlugInsURL)
        let widgets = try #require(Bundle(url: plugIns.appendingPathComponent("MusicMateWidgets.appex")))
        let info = try #require(widgets.infoDictionary)
        let appBundleID = try #require(Bundle.main.bundleIdentifier)
        #expect(widgets.bundleIdentifier == "\(appBundleID).widgets")
        let extensionInfo = info["NSExtension"] as? [String: Any]
        #expect(extensionInfo?["NSExtensionPointIdentifier"] as? String == "com.apple.widgetkit-extension")
        #expect(AppGroup.current != nil)
        #expect(AppGroup.from(infoDictionary: info) == AppGroup.current)
    }
}
