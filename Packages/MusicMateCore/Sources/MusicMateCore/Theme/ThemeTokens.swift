// 主题 Token 类型。默认值与取值范围以 docs/dev/theme-manifest-v1.md 为准（与 tools/themekit.py 一致）。

/// 颜色角色。rawValue 即 manifest `tokens` / `darkTokens` 里的键名。
public enum ThemeColorRole: String, Sendable, Hashable, CaseIterable, Codable {
    case background
    case surface
    case surfaceSecondary
    case textPrimary
    case textSecondary
    case accent
    case progress
    case separator
    case danger
    case onAccent

    /// 必填颜色（manifest 缺少或格式错误 → 拒绝导入），顺序同检查顺序。
    public static let required: [ThemeColorRole] = [.background, .surface, .textPrimary, .textSecondary, .accent]
    /// 可选颜色（缺省时取默认主题同模式的值；onAccent 取黑/白中与 accent 对比度更高者）。
    public static let optional: [ThemeColorRole] = [.surfaceSecondary, .progress, .separator, .danger, .onAccent]

    public var isRequired: Bool { Self.required.contains(self) }
}

/// 实际渲染用的颜色模式。
public enum ThemeColorMode: String, Sendable, Hashable, CaseIterable, Codable {
    case light
    case dark
}

/// 一套完整的颜色（每个角色都有值）。
public struct ThemeColors: Sendable, Hashable {
    public var background: RGBAColor
    public var surface: RGBAColor
    public var surfaceSecondary: RGBAColor
    public var textPrimary: RGBAColor
    public var textSecondary: RGBAColor
    public var accent: RGBAColor
    public var progress: RGBAColor
    public var separator: RGBAColor
    public var danger: RGBAColor
    public var onAccent: RGBAColor

    public init(
        background: RGBAColor,
        surface: RGBAColor,
        surfaceSecondary: RGBAColor,
        textPrimary: RGBAColor,
        textSecondary: RGBAColor,
        accent: RGBAColor,
        progress: RGBAColor,
        separator: RGBAColor,
        danger: RGBAColor,
        onAccent: RGBAColor
    ) {
        self.background = background
        self.surface = surface
        self.surfaceSecondary = surfaceSecondary
        self.textPrimary = textPrimary
        self.textSecondary = textSecondary
        self.accent = accent
        self.progress = progress
        self.separator = separator
        self.danger = danger
        self.onAccent = onAccent
    }

    public subscript(role: ThemeColorRole) -> RGBAColor {
        get {
            switch role {
            case .background: background
            case .surface: surface
            case .surfaceSecondary: surfaceSecondary
            case .textPrimary: textPrimary
            case .textSecondary: textSecondary
            case .accent: accent
            case .progress: progress
            case .separator: separator
            case .danger: danger
            case .onAccent: onAccent
            }
        }
        set {
            switch role {
            case .background: background = newValue
            case .surface: surface = newValue
            case .surfaceSecondary: surfaceSecondary = newValue
            case .textPrimary: textPrimary = newValue
            case .textSecondary: textSecondary = newValue
            case .accent: accent = newValue
            case .progress: progress = newValue
            case .separator: separator = newValue
            case .danger: danger = newValue
            case .onAccent: onAccent = newValue
            }
        }
    }
}

/// 主题声明的一套颜色（可选角色可以缺省）。
/// 来自导入包时，必填的 5 个角色一定有值（解析器保证）；用 Swift 代码定义内置主题时请同样给全必填角色。
public struct PartialThemeColors: Sendable, Hashable {
    public var background: RGBAColor?
    public var surface: RGBAColor?
    public var surfaceSecondary: RGBAColor?
    public var textPrimary: RGBAColor?
    public var textSecondary: RGBAColor?
    public var accent: RGBAColor?
    public var progress: RGBAColor?
    public var separator: RGBAColor?
    public var danger: RGBAColor?
    public var onAccent: RGBAColor?

    public init(
        background: RGBAColor? = nil,
        surface: RGBAColor? = nil,
        surfaceSecondary: RGBAColor? = nil,
        textPrimary: RGBAColor? = nil,
        textSecondary: RGBAColor? = nil,
        accent: RGBAColor? = nil,
        progress: RGBAColor? = nil,
        separator: RGBAColor? = nil,
        danger: RGBAColor? = nil,
        onAccent: RGBAColor? = nil
    ) {
        self.background = background
        self.surface = surface
        self.surfaceSecondary = surfaceSecondary
        self.textPrimary = textPrimary
        self.textSecondary = textSecondary
        self.accent = accent
        self.progress = progress
        self.separator = separator
        self.danger = danger
        self.onAccent = onAccent
    }

    /// 把完整颜色当作“全部已声明”。
    public init(_ colors: ThemeColors) {
        self.init()
        for role in ThemeColorRole.allCases {
            self[role] = colors[role]
        }
    }

    public subscript(role: ThemeColorRole) -> RGBAColor? {
        get {
            switch role {
            case .background: background
            case .surface: surface
            case .surfaceSecondary: surfaceSecondary
            case .textPrimary: textPrimary
            case .textSecondary: textSecondary
            case .accent: accent
            case .progress: progress
            case .separator: separator
            case .danger: danger
            case .onAccent: onAccent
            }
        }
        set {
            switch role {
            case .background: background = newValue
            case .surface: surface = newValue
            case .surfaceSecondary: surfaceSecondary = newValue
            case .textPrimary: textPrimary = newValue
            case .textSecondary: textSecondary = newValue
            case .accent: accent = newValue
            case .progress: progress = newValue
            case .separator: separator = newValue
            case .danger: danger = newValue
            case .onAccent: onAccent = newValue
            }
        }
    }

    /// 已声明的角色。
    public var declaredRoles: [ThemeColorRole] { ThemeColorRole.allCases.filter { self[$0] != nil } }

    /// `overrides` 里有值的角色覆盖自身（用于 darkTokens 覆盖 tokens）。
    public func overlaid(with overrides: PartialThemeColors) -> PartialThemeColors {
        var result = self
        for role in ThemeColorRole.allCases {
            if let value = overrides[role] {
                result[role] = value
            }
        }
        return result
    }
}

// MARK: - 字体

public enum ThemeFontDesign: String, Sendable, Hashable, CaseIterable, Codable {
    case `default`
    case serif
    case rounded
    case monospaced
}

public enum ThemeFontWeight: String, Sendable, Hashable, CaseIterable, Codable {
    case regular
    case medium
    case semibold
    case bold
    case heavy
}

/// 字体 Token（只能用系统字体）。
public struct TypographyTokens: Sendable, Hashable {
    public static let fontScaleRange: ClosedRange<Double> = 0.85...1.25
    public static let letterSpacingRange: ClosedRange<Double> = -0.5...2.0

    public var fontDesign: ThemeFontDesign
    /// 叠加在 Dynamic Type 之上的缩放。
    public var fontScale: Double
    /// nil = 由 App 按控件决定字重。
    public var titleWeight: ThemeFontWeight?
    public var bodyWeight: ThemeFontWeight?
    /// 字间距（pt）。
    public var letterSpacing: Double

    public init(
        fontDesign: ThemeFontDesign = .default,
        fontScale: Double = 1.0,
        titleWeight: ThemeFontWeight? = nil,
        bodyWeight: ThemeFontWeight? = nil,
        letterSpacing: Double = 0
    ) {
        self.fontDesign = fontDesign
        self.fontScale = fontScale
        self.titleWeight = titleWeight
        self.bodyWeight = bodyWeight
        self.letterSpacing = letterSpacing
    }

    public static let `default` = TypographyTokens()
}

// MARK: - 形状与布局

public enum MiniPlayerStyle: String, Sendable, Hashable, CaseIterable, Codable {
    case floating
    case docked
}

/// 形状与布局 Token（单位 pt；shadowOpacity、artworkScale 为比例）。
public struct ShapeTokens: Sendable, Hashable {
    public static let cornerRadiusRange: ClosedRange<Double> = 0...32
    public static let artworkRadiusRange: ClosedRange<Double> = 0...40
    public static let borderWidthRange: ClosedRange<Double> = 0...4
    public static let shadowRadiusRange: ClosedRange<Double> = 0...30
    public static let shadowOpacityRange: ClosedRange<Double> = 0...0.6
    public static let spacingRange: ClosedRange<Double> = 8...24
    public static let artworkScaleRange: ClosedRange<Double> = 0.6...1.0

    public var cornerRadius: Double
    public var artworkRadius: Double
    public var borderWidth: Double
    public var shadowRadius: Double
    public var shadowOpacity: Double
    public var spacing: Double
    /// 正在播放页封面占可用宽度的比例。
    public var artworkScale: Double
    public var miniPlayerStyle: MiniPlayerStyle

    public init(
        cornerRadius: Double = 14,
        artworkRadius: Double = 12,
        borderWidth: Double = 0,
        shadowRadius: Double = 10,
        shadowOpacity: Double = 0.25,
        spacing: Double = 16,
        artworkScale: Double = 0.85,
        miniPlayerStyle: MiniPlayerStyle = .floating
    ) {
        self.cornerRadius = cornerRadius
        self.artworkRadius = artworkRadius
        self.borderWidth = borderWidth
        self.shadowRadius = shadowRadius
        self.shadowOpacity = shadowOpacity
        self.spacing = spacing
        self.artworkScale = artworkScale
        self.miniPlayerStyle = miniPlayerStyle
    }

    public static let `default` = ShapeTokens()
}

// MARK: - 动效

public enum MotionPreset: String, Sendable, Hashable, CaseIterable, Codable {
    case none
    case subtle
    case lively
}

/// 动效 Token（Reduce Motion 打开时由 App 关闭旋转、视差等动画，不看这里的值）。
public struct MotionTokens: Sendable, Hashable {
    public static let intensityRange: ClosedRange<Double> = 0...1
    /// 秒。
    public static let durationRange: ClosedRange<Double> = 0.1...1.0

    public var preset: MotionPreset
    public var intensity: Double
    public var duration: Double

    public init(preset: MotionPreset = .subtle, intensity: Double = 0.5, duration: Double = 0.35) {
        self.preset = preset
        self.intensity = intensity
        self.duration = duration
    }

    public static let `default` = MotionTokens()
}

// MARK: - 布局与外观

public enum ThemeLayoutID: String, Sendable, Hashable, CaseIterable, Codable {
    case classic
    case vinyl
}

/// 主题声明的外观：只支持浅色、只支持深色，或两者都支持（auto）。
public enum ThemeAppearance: String, Sendable, Hashable, CaseIterable, Codable {
    case light
    case dark
    case auto

    /// 主题声明了颜色的模式（检查顺序：先浅后深）。
    public var declaredModes: [ThemeColorMode] {
        switch self {
        case .light: [.light]
        case .dark: [.dark]
        case .auto: [.light, .dark]
        }
    }
}
