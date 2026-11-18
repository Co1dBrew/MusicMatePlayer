import Foundation
import Testing
@testable import MusicMate

/// 隐私：App 包里带自己的隐私清单（`MusicMate/Resources/PrivacyInfo.xcprivacy`），隐私说明页不写编造的网址。
@Suite("隐私清单与隐私说明")
struct PrivacyManifestTests {
    /// 不追踪、没有追踪域名；收集的数据只有粗略位置（发给 Apple 天气服务取天气）：不关联身份、不用于追踪、只用于 App 功能。
    /// 需声明理由的 API 只有文件时间戳（C617.1）与开机时间（35F9.1）。
    @Test func appBundleContainsPrivacyManifest() throws {
        let url = try #require(Bundle.main.url(forResource: "PrivacyInfo", withExtension: "xcprivacy"))
        let object = try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil)
        let plist = try #require(object as? [String: Any])
        #expect(plist["NSPrivacyTracking"] as? Bool == false)
        #expect((plist["NSPrivacyTrackingDomains"] as? [Any])?.isEmpty == true)

        let collected = try #require(plist["NSPrivacyCollectedDataTypes"] as? [[String: Any]])
        // 1.4 iCloud 同步只存进用户自己的 iCloud 私有数据库、开发者读不到，不算“收集”，不加数据类型。
        #expect(collected.count == 1)
        let location = try #require(collected.first)
        #expect(location["NSPrivacyCollectedDataType"] as? String == "NSPrivacyCollectedDataTypeCoarseLocation")
        #expect(location["NSPrivacyCollectedDataTypeLinked"] as? Bool == false)
        #expect(location["NSPrivacyCollectedDataTypeTracking"] as? Bool == false)
        #expect(location["NSPrivacyCollectedDataTypePurposes"] as? [String] == ["NSPrivacyCollectedDataTypePurposeAppFunctionality"])

        let entries = try #require(plist["NSPrivacyAccessedAPITypes"] as? [[String: Any]])
        var reasons: [String: [String]] = [:]
        for entry in entries {
            let type = try #require(entry["NSPrivacyAccessedAPIType"] as? String)
            reasons[type] = entry["NSPrivacyAccessedAPITypeReasons"] as? [String]
        }
        #expect(reasons == [
            "NSPrivacyAccessedAPICategoryFileTimestamp": ["C617.1"],
            "NSPrivacyAccessedAPICategorySystemBootTime": ["35F9.1"],
        ])
    }

    /// 隐私说明页覆盖约定的几项（访问的数据、本机处理、无广告与统计、诊断日志、收听日志、自然语言选曲、导入主题、iCloud 同步），且不含任何网址。
    @Test func privacyStatementCoversRequiredTopicsWithoutURLs() {
        let ids = Set(PrivacyStatementItem.all.map(\.id))
        #expect(ids.isSuperset(of: [
            "access", "local", "ads", "diagnostics", "listeningLog", "searchAndRecognitionHistory", "recommendations",
            "naturalSelection", "themes", "recognition", "localPlaylists", "weatherAndLocation", "weatherReminders",
            "iCloudSync",
        ]))
        let recognition = PrivacyStatementItem.all.first { $0.id == "recognition" }
        #expect(recognition?.detail.contains("麦克风") == true)
        #expect(recognition?.detail.contains("不保存、不上传录音") == true)
        #expect(recognition?.detail.contains("不保留识别历史") == false)
        let listeningLog = PrivacyStatementItem.all.first { $0.id == "listeningLog" }
        #expect(listeningLog?.detail.contains("设置 > 收听日志与隐私 > 收听日志") == true)
        #expect(listeningLog?.detail.contains("默认关闭；首次启动时会询问你是否开启") == true)
        // 1.4 第三批：天气回顾与智能歌单的“收听时天气”条件也只在本机读收听日志；同步只写入命中的歌曲。
        #expect(listeningLog?.detail.contains("天气回顾和智能歌单的“收听时天气”条件也只在本机读取收听日志") == true)
        #expect(listeningLog?.detail.contains("不包括收听记录") == true)
        let signals = PrivacyStatementItem.all.first { $0.id == "searchAndRecognitionHistory" }
        #expect(signals?.detail.contains("默认关闭") == true)
        #expect(signals?.detail.contains("保存在本机") == true)
        let recommendations = PrivacyStatementItem.all.first { $0.id == "recommendations" }
        #expect(recommendations?.detail.contains("不会发给 Apple Music 或我们") == true)
        // 1.4：位置经 WeatherKit 发给 Apple 天气服务、不用于追踪；天气提醒默认关闭，先说明再请求通知权限。
        let weather = PrivacyStatementItem.all.first { $0.id == "weatherAndLocation" }
        #expect(weather?.detail.contains("WeatherKit") == true)
        #expect(weather?.detail.contains("不用于追踪") == true)
        let reminders = PrivacyStatementItem.all.first { $0.id == "weatherReminders" }
        #expect(reminders?.detail.contains("默认全部关闭") == true)
        #expect(reminders?.detail.contains("确认后才请求系统通知权限") == true)
        let naturalSelection = PrivacyStatementItem.all.first { $0.id == "naturalSelection" }
        #expect(naturalSelection?.detail.contains("端上模型") == true)
        #expect(naturalSelection?.detail.contains("不会上传") == true)
        // 1.4 第二批：提到天气时把当前天气交给端上模型；小组件只读 App 写进共用存储的天气摘要（不含坐标、城市名），
        // 自己不联网、不定位；Siri 只把选中的操作与情境交给 App。
        #expect(naturalSelection?.detail.contains("天气情境") == true)
        let widgets = PrivacyStatementItem.all.first { $0.id == "widgetsAndSiri" }
        #expect(widgets?.detail.contains("不含位置坐标或城市名") == true)
        #expect(widgets?.detail.contains("不联网、不定位") == true)
        #expect(widgets?.detail.contains("只收到你选的操作和情境") == true)
        // 1.4 iCloud 同步：默认关闭、存在用户自己的 iCloud、开发者读不到；关闭只停止同步，可删除 iCloud 中的数据。
        // 原来写“只保存在本机 / 不会离开这台设备”的条目都补了“打开 iCloud 同步时……”（导入的主题包不同步，仍只在本机）。
        let sync = PrivacyStatementItem.all.first { $0.id == "iCloudSync" }
        #expect(sync?.detail.contains("默认关闭") == true)
        #expect(sync?.detail.contains("设置 > iCloud 同步") == true)
        #expect(sync?.detail.contains("开发者无法读取") == true)
        #expect(sync?.detail.contains("本机数据和 iCloud 中已有的数据都保留") == true)
        #expect(sync?.detail.contains("删除 iCloud 中的数据") == true)
        #expect(sync?.detail.contains("不含同步的内容") == true)
        for id in ["local", "listeningLog", "searchAndRecognitionHistory", "recommendations", "weatherAndLocation", "localPlaylists", "themes"] {
            let detail = PrivacyStatementItem.all.first { $0.id == id }?.detail ?? ""
            #expect(detail.contains("iCloud 同步"), "\(id)")
            #expect(!detail.contains("不会离开这台设备") && !detail.contains("不会上传、同步"), "\(id)")
        }
        for item in PrivacyStatementItem.all {
            #expect(!item.title.isEmpty && !item.detail.isEmpty, "\(item.id)")
            #expect(!item.detail.contains("http") && !item.detail.contains("www."), "\(item.id)")
        }
    }
}
