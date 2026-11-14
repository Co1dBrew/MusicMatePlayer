import Foundation

/// 已安装主题的库内信息，保存在主题目录里的 `library-meta.json`（不属于主题包本身）。
public struct ThemeLibraryMeta: Codable, Sendable, Hashable {
    /// 用户改过的显示名；nil 表示用 manifest 的 name。
    public var displayName: String?
    /// 导入（或替换）的时间。
    public var importedAt: Date
    /// 导入时的 .mtheme 文件名，仅供展示。
    public var sourceFileName: String?
    /// 导入时 manifest 的 version。
    public var version: String

    public init(displayName: String? = nil, importedAt: Date, sourceFileName: String? = nil, version: String) {
        self.displayName = displayName
        self.importedAt = importedAt
        self.sourceFileName = sourceFileName
        self.version = version
    }
}

/// 一个已安装（导入）的主题。
public struct InstalledTheme: Sendable, Hashable, Identifiable {
    /// origin 为 `.imported(directory:)`，localizedName 为用户改过的显示名（没改过为 nil）。
    public var definition: ThemeDefinition
    public var meta: ThemeLibraryMeta
    /// 可读性回退后的 manifest（渲染用）。
    public var renderManifest: ThemeManifest
    /// 主题根目录（manifest.json、assets/、library-meta.json 所在处）。
    public var directory: URL

    public init(definition: ThemeDefinition, meta: ThemeLibraryMeta, renderManifest: ThemeManifest, directory: URL) {
        self.definition = definition
        self.meta = meta
        self.renderManifest = renderManifest
        self.directory = directory
    }

    public var id: String { definition.id }
    public var displayName: String { definition.displayName }
}

/// 扫描已安装目录时跳过的条目（manifest 损坏、与当前 App 不兼容、目录名不合法等）。
public struct SkippedInstalledTheme: Sendable, Hashable {
    /// `installed/` 下的目录名。
    public var directoryName: String
    /// 跳过的原因（给日志用）。
    public var reason: String

    public init(directoryName: String, reason: String) {
        self.directoryName = directoryName
        self.reason = reason
    }
}

/// `ThemeLibrary.scan()` 的结果。
public struct ThemeLibraryScan: Sendable, Hashable {
    /// 可用的主题，按导入时间、ID 排序。
    public var themes: [InstalledTheme]
    public var skipped: [SkippedInstalledTheme]

    public init(themes: [InstalledTheme], skipped: [SkippedInstalledTheme]) {
        self.themes = themes
        self.skipped = skipped
    }
}

/// 待导入主题与已安装主题的冲突（按 ID 判断）。
public enum ThemeImportConflict: Sendable, Hashable {
    /// 没有同 ID 的可用主题（同 ID 目录已损坏时也算没有，安装时直接替换）。
    case none
    /// 同 ID、同版本。
    case sameVersion(existing: InstalledTheme)
    /// 同 ID、不同版本（更新或降级，比较 `existing.definition.manifest.version` 即可）。
    case differentVersion(existing: InstalledTheme)

    public var existing: InstalledTheme? {
        switch self {
        case .none: nil
        case .sameVersion(let existing), .differentVersion(let existing): existing
        }
    }
}

/// 提交导入时的处理方式。
public enum ThemeImportResolution: Sendable, Hashable, CaseIterable {
    /// 直接安装（要求没有同 ID 的可用主题）。
    case install
    /// 覆盖同 ID 的主题（库内信息随之重置，包括改过的显示名）。
    case replace
    /// 另存为副本：新 ID 为最后一段加 `-copy`、`-copy-2`……，显示名加“（副本）”。
    case saveAsCopy
}

/// `ThemeLibrary.prepareImport` 的结果：已检查并写入暂存目录、尚未安装的主题包。
/// 交给 `commit` 安装或 `discard` 放弃；两者都会消耗掉暂存目录。
public struct ImportPreparation: Sendable, Hashable, Identifiable {
    /// 检查结果（manifest、renderManifest、可读性回退、警告、文件清单等）。
    public let package: InspectedThemePackage
    /// 原始文件名（仅展示用）。
    public let sourceFileName: String?
    /// 准备时的冲突情况（提交时会重新检查）。
    public let conflict: ThemeImportConflict

    public var id: URL { package.rootDirectory }
    public var manifest: ThemeManifest { package.manifest }
    /// 暂存的主题根目录。
    public var stagedDirectory: URL { package.rootDirectory }
}

/// 主题库操作（提交导入、删除、重命名）的错误。导入包本身的问题由 `prepareImport` 以 `ThemeImportError` 抛出。
public enum ThemeLibraryError: Error, LocalizedError, Sendable, Hashable {
    /// 选择了直接安装，但同 ID 的主题已安装；暂存保留，可改选替换或另存为副本。
    case alreadyInstalled(id: String)
    /// 暂存的主题包已失效（已安装、已放弃，或不属于这个主题库），需要重新导入。
    case preparationUnavailable
    /// 没有这个已安装主题。
    case notFound(id: String)
    /// 显示名去掉首尾空白后为空，或超过 40 个 Unicode 标量。
    case invalidDisplayName
    /// 无法为副本生成合法且未被占用的 ID。
    case copyIDUnavailable(id: String)
    /// 改写副本的 manifest.json 后不再是合法的主题。
    case invalidManifest(ThemeImportError)
    /// 文件读写失败（detail 写明原因）。
    case fileSystem(String)

    public var errorDescription: String? {
        switch self {
        case .alreadyInstalled(let id): "已安装同 ID 的主题（\(id)），请选择替换或另存为副本。"
        case .preparationUnavailable: "暂存的主题包已失效，请重新导入。"
        case .notFound(let id): "找不到已安装的主题：\(id)。"
        case .invalidDisplayName: "名称去掉首尾空白后不能为空，且不能超过 \(ThemeLibrary.maxDisplayNameLength) 个字符。"
        case .copyIDUnavailable(let id): "无法为 \(id) 生成可用的副本 ID。"
        case .invalidManifest(let error): "改写 manifest.json 失败：\(error.description)"
        case .fileSystem(let detail): detail
        }
    }
}
