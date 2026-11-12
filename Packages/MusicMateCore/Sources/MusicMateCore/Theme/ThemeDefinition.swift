import Foundation

/// 主题从哪里来。
public enum ThemeOrigin: Sendable, Hashable {
    /// App 内置（Swift 代码定义，图片在 asset catalog）。
    case builtIn
    /// 用户导入，解包后的目录（manifest 里 `.packageFile` 路径相对这个目录）。
    case imported(directory: URL)
}

/// App 里的一个主题：manifest + 来源 + 本地信息。
public struct ThemeDefinition: Sendable, Hashable, Identifiable {
    public var manifest: ThemeManifest
    public var origin: ThemeOrigin
    /// 本地显示名（内置主题的本地化名称，或用户重命名后的名称）；nil 时显示 manifest 的 name。
    public var localizedName: String?
    /// 是否需要 Pro 才能使用。
    public var isPremium: Bool

    public init(manifest: ThemeManifest, origin: ThemeOrigin, localizedName: String? = nil, isPremium: Bool = false) {
        self.manifest = manifest
        self.origin = origin
        self.localizedName = localizedName
        self.isPremium = isPremium
    }

    public var id: String { manifest.id }

    /// 列表里显示的名字：有本地显示名用本地显示名，否则用 manifest 的 name。
    public var displayName: String {
        if let localizedName, !localizedName.isEmpty {
            return localizedName
        }
        return manifest.name
    }

    public var isBuiltIn: Bool {
        if case .builtIn = origin {
            return true
        }
        return false
    }
}
