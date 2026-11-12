import Foundation

// 错误码与警告码。rawValue 与 docs/dev/theme-manifest-v1.md、tools/themekit.py 的 ERROR_CODES / WARNING_CODES 一致；
// message 与 ThemeSpec/README.md 第 14、15 节表格里的说明一字不差（单测会逐条核对）。

/// 导入主题被拒绝的原因（任何一个错误都会拒绝导入）。
public enum ThemeErrorCode: String, Sendable, Hashable, CaseIterable, Codable {
    case archiveTooLarge
    case expandedTooLarge
    case tooManyEntries
    case zipBomb
    case unsafePath
    case symlinkNotAllowed
    case encryptedEntry
    case disallowedFile
    case corruptArchive
    case manifestMissing
    case manifestInvalid
    case unsupportedSchemaVersion
    case appVersionTooLow
    case reservedId
    case missingRequiredToken
    case invalidToken
    case assetMissing
    case assetInvalidImage
    case assetTooLarge
    case embeddedURL

    /// 面向用户的中文说明（同 README 第 14 节）。
    public var message: String {
        switch self {
        case .archiveTooLarge: "压缩包超过 20 MB"
        case .expandedTooLarge: "展开后总大小超过 60 MB（按实际解出的字节计）"
        case .tooManyEntries: "压缩包条目超过 256 个（含目录条目和会被忽略的条目）"
        case .zipBomb: "疑似 zip bomb：单个条目压缩比 > 100:1 且展开 > 1 MB，或条目数据区互相重叠"
        case .unsafePath: "不安全的路径：.. 段、绝对路径、反斜杠、控制字符、空段或 . 段、大小写不敏感重名"
        case .symlinkNotAllowed: "包含符号链接"
        case .encryptedEntry: "包含加密条目"
        case .disallowedFile: "包含不允许的文件：脚本、可执行文件、非图片文件，或不在 manifest.json / assets/ 位置"
        case .corruptArchive: "压缩包损坏或无法解析（截断、CRC 错误、大小与头部不符、不支持的压缩方法）"
        case .manifestMissing: "根目录（或唯一的外层文件夹）里没有 manifest.json"
        case .manifestInvalid: "manifest.json 不是合法的 UTF-8 JSON 对象，或必填字段缺失、类型或格式错误"
        case .unsupportedSchemaVersion: "schemaVersion 高于 App 支持的版本"
        case .appVersionTooLow: "App 版本低于主题要求的 minAppVersion"
        case .reservedId: "使用了保留给内置主题的 ID 前缀 app.musicmate."
        case .missingRequiredToken: "缺少必填颜色 Token"
        case .invalidToken: "必填颜色 Token 不是合法的 #RRGGBB / #RRGGBBAA"
        case .assetMissing: "manifest 引用的资源文件在包内不存在"
        case .assetInvalidImage: "图片文件头可识别，但内容损坏或无法解析"
        case .assetTooLarge: "图片尺寸超过 4096 × 4096 像素"
        case .embeddedURL: "manifest 中包含 URL"
        }
    }
}

/// 导入失败。`errorDescription` 是错误码的固定中文说明，`detail` 是具体位置与原因（同样是中文，可直接展示）。
public struct ThemeImportError: Error, LocalizedError, Sendable, Hashable, CustomStringConvertible {
    public var code: ThemeErrorCode
    public var detail: String

    public init(code: ThemeErrorCode, detail: String = "") {
        self.code = code
        self.detail = detail
    }

    public var errorDescription: String? { code.message }
    public var failureReason: String? { detail.isEmpty ? nil : detail }
    public var description: String { detail.isEmpty ? code.rawValue : "\(code.rawValue)：\(detail)" }
}

/// 不影响导入的问题（App 会忽略、钳制或回退）。
public enum ThemeWarningCode: String, Sendable, Hashable, CaseIterable, Codable {
    case unknownField
    case valueClamped
    case invalidOptionalValue
    case unknownLayoutId
    case unknownAppIconId
    case darkTokensIgnored
    case contrastFallback
    case contrastUnresolved
    case assetUnused
    case assetUnusedByLayout
    case vinylDiscNotSquare
    case nonAsciiPath

    /// 面向用户的中文说明（同 README 第 15 节）。
    public var message: String {
        switch self {
        case .unknownField: "未知字段，App 会忽略（兼容风险）"
        case .valueClamped: "数值越界，App 会钳制到允许范围"
        case .invalidOptionalValue: "可选字段类型或取值无效，App 会忽略并使用默认值"
        case .unknownLayoutId: "未知 layoutId，App 回退为 classic"
        case .unknownAppIconId: "suggestedAppIconId 不是预置图标，App 不会切换图标"
        case .darkTokensIgnored: "appearance 不是 auto，darkTokens 不生效"
        case .contrastFallback: "对比度不足，该颜色 Token 会被回退"
        case .contrastUnresolved: "回退为黑/白后仍未达到对比度要求"
        case .assetUnused: "（仅工具检查）assets/ 中有未被 manifest 引用的图片，白白增大包体"
        case .assetUnusedByLayout: "（仅工具检查）资源在当前布局下不会显示"
        case .vinylDiscNotSquare: "（仅工具检查）唱片图不是正方形"
        case .nonAsciiPath: "（仅工具检查）文件名含非 ASCII 字符，不同系统的 Unicode 规范化可能导致找不到资源"
        }
    }

    /// 只有校验工具会报的警告（App 导入时不检查）。
    public var isToolOnly: Bool {
        switch self {
        case .assetUnused, .assetUnusedByLayout, .vinylDiscNotSquare, .nonAsciiPath: true
        default: false
        }
    }
}

/// 一条警告。`path` 是 manifest 里的位置（例如 `tokens.cornerRadius`），没有具体位置时为 nil。
public struct ThemeWarning: Sendable, Hashable, CustomStringConvertible {
    public var code: ThemeWarningCode
    public var path: String?
    public var detail: String

    public init(code: ThemeWarningCode, path: String? = nil, detail: String = "") {
        self.code = code
        self.path = path
        self.detail = detail
    }

    /// 警告码的固定中文说明。
    public var message: String { code.message }
    public var description: String { detail.isEmpty ? code.rawValue : "\(code.rawValue)：\(detail)" }
}
