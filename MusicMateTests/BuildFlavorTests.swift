import MusicMateCore
import Testing
@testable import MusicMate

struct BuildFlavorTests {
    /// 单测固定跑 Debug 配置：调试面板应被编译进来。
    @Test func debugConfigurationCompilesDebugPanel() {
        #expect(BuildFlavor.isDebugPanelCompiled)
        #expect(BuildFlavor.configurationName == "Debug")
    }

    /// App 宿主已链接 MusicMateCore，测试 target 可以直接 import。
    @Test func coreModuleIsAvailable() {
        #expect(MusicMateCore.schemaVersion == 1)
    }
}
