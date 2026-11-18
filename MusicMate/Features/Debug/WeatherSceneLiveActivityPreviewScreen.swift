#if DEBUG_PANEL
import MusicMateCore
import SwiftUI

/// 实时活动预览（截图钩子 `-MMDemoScreen liveActivityPreview[:<情境>]`，见 `AppDemoScreen`）：情境播放的实时活动（FR-WX-15）的
/// 锁屏横幅（浅色、深色）与灵动岛（展开、紧凑、最小），界面与小组件扩展同一份（`MusicMateShared/WeatherSceneLiveActivityViews.swift`）。
/// 内容按控制器的规则现算（`WeatherSceneLiveActivityController.contentState`）：温度取当前（模拟）天气，歌名为示例；
/// Apple 天气标识图读 App Group（模拟器构建没有容器时显示文字）。最后一份是没有天气时的横幅（不显示温度与标识区）。
struct WeatherSceneLiveActivityPreviewScreen: View {
    let scene: WeatherScene
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let state = Self.sampleState(scene: scene, temperature: environment.weather.current?.temperature)
        let marks = WeatherSceneActivityMarks.load(containerURL: AppGroup.current?.containerURL())
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(verbatim: "实时活动预览 · " + state.sceneName)
                        .font(.headline)
                    Spacer()
                    Button("关闭") { dismiss() }
                }
                caption("锁屏（浅色 / 深色）")
                lockScreenBanner(state, marks: marks, colorScheme: .light)
                lockScreenBanner(state, marks: marks, colorScheme: .dark)
                caption("灵动岛展开")
                expandedIsland(state, marks: marks)
                caption("灵动岛紧凑 / 最小")
                HStack(spacing: 16) {
                    compactIsland(state)
                    minimalIsland(state)
                }
                caption("没有天气时（不显示温度与标识区）")
                lockScreenBanner(Self.withoutWeather(state), marks: marks, colorScheme: .dark)
            }
            .padding(16)
        }
    }

    private static func sampleState(scene: WeatherScene, temperature: Double?) -> WeatherSceneActivityAttributes.ContentState {
        WeatherSceneLiveActivityController.contentState(
            scene: scene,
            songTitle: String(localized: "示例歌曲"),
            artistName: String(localized: "示例艺人"),
            temperatureCelsius: temperature
        )
    }

    private static func withoutWeather(
        _ state: WeatherSceneActivityAttributes.ContentState
    ) -> WeatherSceneActivityAttributes.ContentState {
        var state = state
        state.temperatureText = nil
        return state
    }

    private func caption(_ text: String) -> some View {
        Text(verbatim: text)
            .font(.footnote)
            .foregroundStyle(.secondary)
    }

    /// 锁屏上的横幅，底色近似系统的半透明材质。
    private func lockScreenBanner(
        _ state: WeatherSceneActivityAttributes.ContentState,
        marks: WeatherSceneActivityMarks,
        colorScheme: ColorScheme
    ) -> some View {
        WeatherSceneActivityBanner(state: state, marks: marks)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .fill(colorScheme == .dark ? Color(white: 0.16) : Color(white: 0.93))
            )
            .environment(\.colorScheme, colorScheme)
    }

    /// 灵动岛展开：三个区域按扩展里的位置排开（左上情境、右上温度、下方歌与标识），黑底。
    private func expandedIsland(
        _ state: WeatherSceneActivityAttributes.ContentState,
        marks: WeatherSceneActivityMarks
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center) {
                WeatherSceneActivityExpandedLeading(state: state)
                Spacer(minLength: 8)
                WeatherSceneActivityExpandedTrailing(state: state)
            }
            WeatherSceneActivityExpandedBottom(state: state, marks: marks)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 16)
        .frame(maxWidth: 380)
        .background(Color.black, in: RoundedRectangle(cornerRadius: 44, style: .continuous))
        .environment(\.colorScheme, .dark)
        .frame(maxWidth: .infinity)
    }

    private func compactIsland(_ state: WeatherSceneActivityAttributes.ContentState) -> some View {
        HStack(spacing: 0) {
            WeatherSceneActivitySceneIcon(state: state)
            Spacer(minLength: 96)
            WeatherSceneActivityCompactName(state: state)
        }
        .padding(.horizontal, 14)
        .frame(height: 37)
        .background(Color.black, in: Capsule())
        .environment(\.colorScheme, .dark)
    }

    private func minimalIsland(_ state: WeatherSceneActivityAttributes.ContentState) -> some View {
        WeatherSceneActivitySceneIcon(state: state)
            .frame(width: 37, height: 37)
            .background(Color.black, in: Circle())
            .environment(\.colorScheme, .dark)
    }
}
#endif
