import SwiftUI

/// 根视图（占位）。后续由 AppEnvironment 装配依赖后替换为正式导航结构。
struct RootView: View {
    var body: some View {
        ContentUnavailableView {
            Label("MusicMate", systemImage: "music.note")
        } description: {
            Text("正在搭建中")
        }
        #if DEBUG_PANEL
        .safeAreaInset(edge: .bottom) {
            Text("构建配置：\(BuildFlavor.configurationName)")
        }
        #endif
    }
}

#Preview {
    RootView()
}
