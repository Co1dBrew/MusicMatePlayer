import SwiftUI
import Testing

@testable import MusicMate

/// 视图 body 值大小的回归测试（F1d）。
///
/// 真机主线程的栈只有 1 MB。SwiftUI（AttributeGraph）按视图嵌套逐层更新属性，每一层都在栈上为该层的
/// body 值分配空间，大小就是 `MemoryLayout<X.Body>.size`，而且这些栈帧会沿着更新链叠起来。
/// 把分节写成计算属性 / `@ViewBuilder` 函数时，它们全部内联进同一个 body 类型：SettingsView 的 body
/// 值曾达到 56 KB，iPhone Duo 真机（Debug）点“设置”就在 `___chkstk_darwin` 栈溢出（EXC_BAD_ACCESS code=2），
/// 调用栈里没有递归，只有一层层的属性更新。
///
/// 大页面要把分节拆成独立的 `View` 结构体：父视图的 body 只含子视图的存储属性（服务引用、Binding、回调），
/// 子视图的 body 在自己那一层单独分配。另外 `.themedFont` / `.themedListRowBackground` / `.themedCard`
/// 等修饰和读 `@Environment(\.theme)` 的行视图都把整个 `Theme` 值存在视图里，用得越多 body 越大。
///
/// 超过上限时继续拆分，不要放宽上限。
struct ViewBodySizeTests {
    /// 已拆分的页面：上限收紧。拆分前（Debug）SettingsView 56,008、NaturalSelectionView 28,008、
    /// ThemeCenterView 23,256 字节；拆分后约 3.5 KB、4.2 KB、7.2 KB。
    @Test func splitPagesStayUnderTightLimits() {
        #expect(MemoryLayout<SettingsView.Body>.size <= 12 * 1024)
        #expect(MemoryLayout<NaturalSelectionView.Body>.size <= 12 * 1024)
        #expect(MemoryLayout<ThemeCenterView.Body>.size <= 12 * 1024)
    }

    /// 其余 body 偏大的页面（量过 16–20 KB）：不许继续长到 32 KB 以上。
    @Test func largePagesStayUnderGeneralLimit() {
        #expect(MemoryLayout<ThemePreviewView.Body>.size <= 32 * 1024)
        #expect(MemoryLayout<WeatherMusicView.Body>.size <= 32 * 1024)
        #expect(MemoryLayout<TrackSelectionBar.Body>.size <= 32 * 1024)
        #expect(MemoryLayout<ListeningLogSettingsView.Body>.size <= 32 * 1024)
        #expect(MemoryLayout<OnboardingView.Body>.size <= 32 * 1024)
        #expect(MemoryLayout<ProView.Body>.size <= 32 * 1024)
    }
}
