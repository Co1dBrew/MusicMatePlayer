import Foundation

// 解析并规范化后的主题描述（manifest v1，见 docs/dev/theme-manifest-v1.md）。
// 导入的主题由 ThemeManifestParser 生成；内置主题可以直接用 memberwise init 在 Swift 代码里定义。

/// 图片来源。
public enum ThemeImageSource: Sendable, Hashable {
    /// 内置主题：App asset catalog 里的图片名。
    case bundleAsset(String)
    /// 导入的主题：相对主题包根目录的路径（以 `assets/` 开头，已通过路径安全检查）。
    case packageFile(String)
}

/// 资源槽位，rawValue 即 manifest `assets` 里的键名。
public enum ThemeAssetSlot: String, Sendable, Hashable, CaseIterable, Codable {
    case background
    case texture
    case decoration
    case vinylDisc
    case preview
}

/// 背景图裁切焦点，0–1，(0, 0) 为左上角。
public struct ThemeFocusPoint: Sendable, Hashable {
    public static let range: ClosedRange<Double> = 0...1

    public var x: Double
    public var y: Double

    public init(x: Double = 0.5, y: Double = 0.5) {
        self.x = x
        self.y = y
    }

    public static let center = ThemeFocusPoint()
}

/// 一张主题图片及其显示参数。
public struct ThemeImageRef: Sendable, Hashable {
    public static let opacityRange: ClosedRange<Double> = 0...1

    public var source: ThemeImageSource
    /// 裁切焦点（只有 background 使用）。
    public var focus: ThemeFocusPoint
    /// 不透明度（background、texture 使用；其他槽位恒为 1）。
    public var opacity: Double

    public init(source: ThemeImageSource, focus: ThemeFocusPoint = .center, opacity: Double = 1.0) {
        self.source = source
        self.focus = focus
        self.opacity = opacity
    }
}

/// 主题图片。全部可选：没有图片的主题只用颜色、字体与形状 Token。
public struct ThemeAssets: Sendable, Hashable {
    public var background: ThemeImageRef?
    public var texture: ThemeImageRef?
    public var decoration: ThemeImageRef?
    /// 只在 vinyl 布局显示。
    public var vinylDisc: ThemeImageRef?
    /// 主题列表里的预览图。
    public var preview: ThemeImageSource?

    public init(
        background: ThemeImageRef? = nil,
        texture: ThemeImageRef? = nil,
        decoration: ThemeImageRef? = nil,
        vinylDisc: ThemeImageRef? = nil,
        preview: ThemeImageSource? = nil
    ) {
        self.background = background
        self.texture = texture
        self.decoration = decoration
        self.vinylDisc = vinylDisc
        self.preview = preview
    }

    public static let empty = ThemeAssets()

    /// 某个槽位的图片来源。
    public func source(for slot: ThemeAssetSlot) -> ThemeImageSource? {
        switch slot {
        case .background: background?.source
        case .texture: texture?.source
        case .decoration: decoration?.source
        case .vinylDisc: vinylDisc?.source
        case .preview: preview
        }
    }

    /// 引用的包内文件（槽位 → 相对路径），供导入时核对文件是否存在、是否是合法图片。
    public var packageFiles: [ThemeAssetSlot: String] {
        var files: [ThemeAssetSlot: String] = [:]
        for slot in ThemeAssetSlot.allCases {
            if case .packageFile(let path) = source(for: slot) {
                files[slot] = path
            }
        }
        return files
    }
}

/// 一个主题的全部定义。
public struct ThemeManifest: Sendable, Hashable, Identifiable {
    /// App 支持的 manifest 版本。
    public static let supportedSchemaVersion = 1
    /// 保留给内置主题的 ID 前缀（不区分大小写）。
    public static let reservedIDPrefix = "app.musicmate."
    /// manifest.json 大小上限（字节，含 BOM）。
    public static let maxManifestBytes = 256 * 1024
    /// 文本长度上限，按 Unicode 标量计数。
    public static let maxIDLength = 100
    public static let maxNameLength = 40
    public static let maxAuthorLength = 60
    public static let maxDescriptionLength = 200
    /// 预置 App 图标（suggestedAppIconId 只有取这些值时才会切换图标）。
    public static let presetAppIconIDs: [String] = ["default", "noir", "vinyl", "neon"]

    /// 反向域名形式，例如 `com.yourname.theme.noir`。
    public var id: String
    public var name: String
    public var author: String?
    public var description: String?
    public var version: SemanticVersion
    public var minAppVersion: SemanticVersion?
    public var layoutId: ThemeLayoutID
    public var appearance: ThemeAppearance
    /// 浅色模式的已声明颜色（appearance 为 light 或 auto 时才有意义）。
    public var lightColors: PartialThemeColors?
    /// 深色模式的已声明颜色（appearance 为 dark 或 auto 时才有意义；auto 时 = tokens 叠加 darkTokens）。
    public var darkColors: PartialThemeColors?
    public var typography: TypographyTokens
    public var shape: ShapeTokens
    public var motion: MotionTokens
    /// 是否允许根据封面取色（App 端功能，主题只是声明意愿）。
    public var dynamicArtworkColors: Bool
    /// manifest 里写的图标 ID（字符串原样保留，不是字符串时为 nil）；是否预置图标见 `presetAppIconId`。
    public var suggestedAppIconId: String?
    public var assets: ThemeAssets

    public init(
        id: String,
        name: String,
        author: String? = nil,
        description: String? = nil,
        version: SemanticVersion = SemanticVersion(major: 1, minor: 0, patch: 0),
        minAppVersion: SemanticVersion? = nil,
        layoutId: ThemeLayoutID = .classic,
        appearance: ThemeAppearance = .auto,
        lightColors: PartialThemeColors? = nil,
        darkColors: PartialThemeColors? = nil,
        typography: TypographyTokens = .default,
        shape: ShapeTokens = .default,
        motion: MotionTokens = .default,
        dynamicArtworkColors: Bool = false,
        suggestedAppIconId: String? = nil,
        assets: ThemeAssets = .empty
    ) {
        self.id = id
        self.name = name
        self.author = author
        self.description = description
        self.version = version
        self.minAppVersion = minAppVersion
        self.layoutId = layoutId
        self.appearance = appearance
        self.lightColors = lightColors
        self.darkColors = darkColors
        self.typography = typography
        self.shape = shape
        self.motion = motion
        self.dynamicArtworkColors = dynamicArtworkColors
        self.suggestedAppIconId = suggestedAppIconId
        self.assets = assets
    }

    /// 某个模式的已声明颜色：appearance 没有声明这个模式、或该模式没有颜色时为 nil（这时整套取默认主题）。
    public func declaredColors(for mode: ThemeColorMode) -> PartialThemeColors? {
        guard appearance.declaredModes.contains(mode) else { return nil }
        switch mode {
        case .light: return lightColors
        case .dark: return darkColors
        }
    }

    /// suggestedAppIconId 是预置图标时返回它，否则 nil（“图标跟随主题”时不切换图标）。
    public var presetAppIconId: String? {
        guard let icon = suggestedAppIconId,
              Self.presetAppIconIDs.contains(where: { $0.isExactly(icon) }) else { return nil }
        return icon
    }

    /// manifest 的 tokens / darkTokens 按 appearance 得出各模式的已声明颜色：
    /// light → 浅色 = tokens；dark → 深色 = tokens；auto → 浅色 = tokens，深色 = tokens 叠加 darkTokens。
    static func declaredColors(
        appearance: ThemeAppearance,
        tokens: PartialThemeColors,
        darkTokens: PartialThemeColors
    ) -> (light: PartialThemeColors?, dark: PartialThemeColors?) {
        switch appearance {
        case .light: (tokens, nil)
        case .dark: (nil, tokens)
        case .auto: (tokens, tokens.overlaid(with: darkTokens))
        }
    }
}
