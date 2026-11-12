/// 编译期构建风味（Debug / Beta / Release）。
/// 调试面板等功能一律用 `#if DEBUG_PANEL ... #endif` 在编译期排除，不要用这里的值做运行时开关。
nonisolated enum BuildFlavor {
    #if DEBUG_PANEL
    /// 当前构建是否编译了调试面板（Debug、Beta 为 true；Release 为 false）。
    static let isDebugPanelCompiled: Bool = true
    #else
    /// 当前构建是否编译了调试面板（Debug、Beta 为 true；Release 为 false）。
    static let isDebugPanelCompiled: Bool = false
    #endif

    #if DEBUG
    /// 当前构建配置名。
    static let configurationName = "Debug"
    #elseif BETA
    /// 当前构建配置名。
    static let configurationName = "Beta"
    #else
    /// 当前构建配置名。
    static let configurationName = "Release"
    #endif
}
