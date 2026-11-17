import MusicMateCore
import SwiftUI

/// 首页天气卡片（1.4 FR-WX-03）：“继续播放”下方、“猜你喜欢 / 每日推荐”两张卡片上方，全宽单独一行。显示什么见 ``WeatherCardContent``：
/// 有天气 → ``WeatherBanner``（点空白处推入“天气与音乐”页）；没有位置 → 邀请选择城市 / 使用当前位置；
/// 请求失败 / 离线 → 整块不显示（不占位）；第一次取天气 → 同尺寸的低调占位。
/// 插图是静态图；开启“减弱动态效果”时卡片不做任何动画（出现 / 切换都去掉动画，含上层传下来的）。
/// 有天气时卡片正下方可能出现一次“下雨前提醒我？”邀请（`WeatherReminderInviteRow`，只问一次，规则见 `WeatherReminderConsentModel`）。
struct HomeWeatherCard: View {
    @Environment(WeatherStore.self) private var weather
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(AppEnvironment.self) private var environment

    private var consent: WeatherReminderConsentModel { environment.weatherReminderConsent }

    var body: some View {
        let disablesAnimations = reduceMotion
        Group {
            switch WeatherCardContent.resolve(
                state: weather.state,
                location: weather.settings.location,
                today: weather.today,
                scene: weather.currentScene
            ) {
            case .hidden:
                EmptyView()
            case .placeholder:
                WeatherCardPlaceholder()
                    .padding(.horizontal)
            case .noLocation:
                HomeWeatherNoLocationCard()
                    .padding(.horizontal)
            case let .weather(summary):
                VStack(spacing: 10) {
                    WeatherBanner(summary: summary, opensWeatherMusic: true)
                    // 天气提醒邀请（只问一次，见 `WeatherReminderConsentModel`）：紧贴卡片下方，不压卡片上的播放按钮与标识。
                    if consent.showsHomeInvite {
                        WeatherReminderInviteRow(consent: consent)
                    }
                }
                .padding(.horizontal)
                .onAppear { consent.showHomeInviteIfEligible() }
            }
        }
        .transaction { transaction in
            guard disablesAnimations else { return }
            transaction.animation = nil
            transaction.disablesAnimations = true
        }
    }
}

/// 第一次取天气（手上还没有这里的天气）时的低调占位：与天气卡片同尺寸的空卡片，取到后原地换成内容，下面的卡片不跳。
private struct WeatherCardPlaceholder: View {
    @Environment(\.theme) private var theme

    var body: some View {
        WeatherCardFrame {
            Color.clear
                .frame(height: 0)
        } backdrop: {
            theme.colors.surface
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("正在获取天气"))
    }
}

/// 没有位置时（PRD FR-WX-03）：插图用通用图，“看看今天的天气适合听什么”，下面“选择城市”（弹城市选择）与“使用当前位置”
/// （`useCurrentLocation()`，进行中显示小进度）；有一次性的位置提示（如定位权限被拒）时显示在卡片下方。
private struct HomeWeatherNoLocationCard: View {
    @Environment(WeatherStore.self) private var weather
    @Environment(\.theme) private var theme
    @State private var isPickerPresented = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            WeatherCardFrame {
                VStack(alignment: .leading, spacing: 12) {
                    // 分两行，标题留在左侧渐变里，不压到插图主体。
                    Text("看看今天的天气\n适合听什么")
                        .themedFont(.headline, weight: .semibold)
                        .foregroundStyle(theme.colors.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 10) {
                            chooseCityButton
                            currentLocationButton
                        }
                        VStack(alignment: .leading, spacing: 10) {
                            chooseCityButton
                            currentLocationButton
                        }
                    }
                }
            } backdrop: {
                WeatherArtworkView(imageName: WeatherArtworkName.resolve(category: nil, isDaylight: true))
                    .overlay { WeatherCardScrim() }
            }
            if let notice = weather.locationNotice {
                WeatherLocationNoticeView(notice: notice)
            }
        }
        .sheet(isPresented: $isPickerPresented) {
            WeatherCityPickerView()
        }
    }

    private var chooseCityButton: some View {
        Button {
            isPickerPresented = true
        } label: {
            Label("选择城市", systemImage: "magnifyingglass")
        }
        .buttonStyle(.themedPrimary)
        .accessibilityHint(Text("搜索并选择一个城市来取天气"))
    }

    private var currentLocationButton: some View {
        Button {
            Task { await weather.useCurrentLocation() }
        } label: {
            HStack(spacing: 6) {
                if weather.isLocating {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Image(systemName: "location")
                }
                Text("使用当前位置")
            }
        }
        .buttonStyle(WeatherSecondaryButtonStyle())
        .disabled(weather.isLocating)
        .accessibilityLabel(Text(weather.isLocating ? "正在定位" : "使用当前位置"))
        .accessibilityHint(Text("只取粗略位置，用来取当地天气"))
    }
}

/// 次要按钮（“使用当前位置”，天气提醒邀请的“不用了”、说明里的“暂不开启”）：surfaceSecondary 底、accent 字，字体、圆角与高度
/// 同主按钮（≥ 44）；禁用时字改 textSecondary。
struct WeatherSecondaryButtonStyle: ButtonStyle {
    @Environment(\.theme) private var theme
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: theme.shape.cornerRadius, style: .continuous)
        return configuration.label
            .themedFont(.headline)
            .foregroundStyle(isEnabled ? theme.colors.accent : theme.colors.textSecondary)
            .padding(.horizontal, theme.shape.spacing)
            .padding(.vertical, 12)
            .frame(minWidth: ThemeMetrics.minimumHitSize, minHeight: ThemeMetrics.minimumHitSize)
            .background(theme.colors.surfaceSecondary, in: shape)
            .opacity(configuration.isPressed ? 0.7 : 1)
            .contentShape(shape)
    }
}
