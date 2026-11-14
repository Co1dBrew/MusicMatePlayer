import CoreTransferable
import Foundation
import UIKit
import UniformTypeIdentifiers

/// 诊断信息（设置 > 帮助 > 诊断信息）：只含 `Key` 列出的白名单字段，不含资料库内容和听歌记录。
/// 页面显示与导出共用同一份字段；导出时再附上 `AppLog.exportText()`（日志本身只记事件类型、状态与错误码）。
nonisolated struct DiagnosticsReport: Equatable, Sendable {
    /// 白名单字段（顺序即显示顺序）。新增字段前先确认不含个人数据。
    nonisolated enum Key: String, CaseIterable, Hashable, Sendable {
        case version, build, configuration, device, system, authorization, subscription, theme, pro

        var title: String {
            switch self {
            case .version: String(localized: "版本")
            case .build: String(localized: "构建号")
            case .configuration: String(localized: "构建配置")
            case .device: String(localized: "设备型号")
            case .system: String(localized: "系统版本")
            case .authorization: String(localized: "音乐授权")
            case .subscription: String(localized: "订阅状态")
            case .theme: String(localized: "当前主题 ID")
            case .pro: String(localized: "Pro 状态")
            }
        }
    }

    nonisolated struct Field: Hashable, Sendable, Identifiable {
        let key: Key
        let value: String
        var id: Key { key }
        var title: String { key.title }
    }

    static let title = "MusicMate 诊断信息"
    static let logHeader = String(localized: "日志（只含事件类型、状态与错误码，不含资料库内容和听歌记录）")

    let fields: [Field]

    init(
        version: AppVersionInfo,
        configuration: String,
        device: DeviceInfo,
        authorization: MusicAuthService.Authorization,
        subscription: MusicAuthService.Subscription,
        themeID: String,
        isPro: Bool,
        isProDetermined: Bool
    ) {
        var pro = isPro ? String(localized: "已解锁") : String(localized: "未解锁")
        if !isProDetermined {
            pro += String(localized: "（尚未核对）")
        }
        fields = [
            Field(key: .version, value: version.version),
            Field(key: .build, value: version.build),
            Field(key: .configuration, value: configuration),
            Field(key: .device, value: device.model),
            Field(key: .system, value: device.system),
            Field(key: .authorization, value: MusicAccessText.authorization(authorization)),
            Field(key: .subscription, value: MusicAccessText.subscription(subscription, authorization: authorization)),
            Field(key: .theme, value: themeID),
            Field(key: .pro, value: pro),
        ]
    }

    func value(for key: Key) -> String? {
        fields.first { $0.key == key }?.value
    }

    /// 导出的纯文本：标题、白名单字段（每行“名称: 值”）、空行、日志标题、日志。
    func exportText(log: String) -> String {
        var lines = [Self.title]
        lines += fields.map { "\($0.title): \($0.value)" }
        lines += ["", Self.logHeader, log.isEmpty ? String(localized: "（暂无日志）") : log]
        return lines.joined(separator: "\n") + "\n"
    }
}

/// 设备型号与系统版本（诊断信息用）。
nonisolated struct DeviceInfo: Equatable, Sendable {
    var model: String
    var system: String

    /// 当前设备。
    @MainActor static var current: DeviceInfo {
        DeviceInfo(model: modelIdentifier(), system: "\(UIDevice.current.systemName) \(UIDevice.current.systemVersion)")
    }

    /// utsname 的 machine（如 iPhone18,1）；模拟器上 machine 是 arm64，改取它模拟的机型并注明。
    static func modelIdentifier(environment: [String: String] = ProcessInfo.processInfo.environment) -> String {
        if let simulated = environment["SIMULATOR_MODEL_IDENTIFIER"], !simulated.isEmpty {
            return "\(simulated) (Simulator)"
        }
        var info = utsname()
        uname(&info)
        let bytes = withUnsafeBytes(of: info.machine) { Array($0.prefix { $0 != 0 }) }
        return String(decoding: bytes, as: UTF8.self)
    }
}

/// “导出诊断日志”的分享内容：用户点了导出、选好分享目标时才生成文本（含那一刻的日志）。
nonisolated struct DiagnosticsExport: Transferable, Sendable {
    static let fileName = "MusicMate-Diagnostics.txt"

    let report: DiagnosticsReport
    let log: AppLog

    var text: String { report.exportText(log: log.exportText()) }

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .utf8PlainText) { export in
            Data(export.text.utf8)
        }
        .suggestedFileName(fileName)
    }
}
