import MusicMateCore
import SwiftUI
import UIKit

// 天气提醒同意流程的界面（状态与规则见 `WeatherReminderConsentModel`）：根视图挂一次的说明 sheet 与“去系统设置”提示，
// 以及首页天气卡片下方的一次性邀请行。

/// 系统设置里本 App 的通知设置页。
enum NotificationSettingsLink {
    static var url: URL? { URL(string: UIApplication.openNotificationSettingsURLString) }
}

extension View {
    /// 天气提醒打开前的说明 sheet 与“可以在系统设置中允许 MusicMate 发送通知”提示（根视图挂一次；设置页开关与首页邀请
    /// 共用 `AppEnvironment.weatherReminderConsent`）。
    func weatherReminderConsentPresenter() -> some View {
        modifier(WeatherReminderConsentPresenter())
    }
}

private struct WeatherReminderConsentPresenter: ViewModifier {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.openURL) private var openURL

    func body(content: Content) -> some View {
        let consent = environment.weatherReminderConsent
        content
            .sheet(isPresented: Binding(
                get: { consent.isExplanationPresented },
                set: { isPresented in
                    // 下滑关掉 = “暂不开启”；“继续”已先把它置回 false，这里不会再动。
                    if !isPresented { consent.declineExplanation() }
                }
            )) {
                WeatherReminderConsentSheet(consent: consent)
            }
            .alert(
                Text("通知已关闭"),
                isPresented: Binding(
                    get: { consent.isDeniedNoticePresented },
                    set: { consent.isDeniedNoticePresented = $0 }
                )
            ) {
                Button("打开系统设置") {
                    if let url = NotificationSettingsLink.url { openURL(url) }
                }
                Button("好", role: .cancel) {}
            } message: {
                Text("可以在系统设置中允许 MusicMate 发送通知，天气提醒才会发出。")
            }
    }
}

/// 打开天气提醒前的说明（审核条款 4.5.4）：会发哪几类、每天最多几条（取当前设置）、免打扰、可能不准、随时可关；
/// “继续”后才申请通知权限，“暂不开启”开关回到关闭。
struct WeatherReminderConsentSheet: View {
    let consent: WeatherReminderConsentModel
    @Environment(\.theme) private var theme

    var body: some View {
        let reminders = consent.reminders
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    header
                    VStack(alignment: .leading, spacing: 14) {
                        ForEach(WeatherReminderKind.allCases, id: \.self) { kind in
                            kindRow(kind)
                        }
                    }
                    VStack(alignment: .leading, spacing: 12) {
                        point("number.circle", Text("每天最多 \(reminders.dailyLimit) 条（可在设置里改为 1 到 3 条），同一类 6 小时内不重复。"))
                        if let quiet = reminders.quietHoursText {
                            point("moon.zzz", Text("免打扰时段（\(quiet)）内不发，早晨问候按你选的时间发。"))
                        } else {
                            point("moon.zzz", Text("没有设免打扰时段。"))
                        }
                        point("exclamationmark.triangle", Text("提醒按天气预报提前排好，可能提前、推迟或不准确；这不是气象预警，也不转发气象预警。"))
                        point("switch.2", Text("随时可以在 设置 > 天气与通知 里关掉。"))
                    }
                }
                .padding(.horizontal, 24)
                .padding(.top, 32)
                .padding(.bottom, 16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            buttons
        }
        .themedBackground()
        .presentationDragIndicator(.visible)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            Image(systemName: "bell.badge")
                .themedFont(.title2)
                .foregroundStyle(theme.colors.accent)
                .accessibilityHidden(true)
            Text("开启天气提醒")
                .themedFont(.title2, weight: .bold)
                .foregroundStyle(theme.colors.textPrimary)
            Text(subtitle)
                .themedFont(.body)
                .foregroundStyle(theme.colors.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var subtitle: LocalizedStringKey {
        if let kind = consent.pendingKind {
            "你正在打开“\(kind.displayName)”。MusicMate 会按天气预报在本机排好提醒，可能发这几类（每类单独开关）："
        } else {
            "MusicMate 会按天气预报在本机排好提醒，可能发这几类（每类单独开关）："
        }
    }

    private func kindRow(_ kind: WeatherReminderKind) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: kind.symbolName)
                .themedFont(.body)
                .foregroundStyle(theme.colors.accent)
                .frame(width: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(kind.displayName)
                    .themedFont(.subheadline, weight: .semibold)
                    .foregroundStyle(theme.colors.textPrimary)
                Text(kind.settingsDescription)
                    .themedFont(.footnote)
                    .foregroundStyle(theme.colors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func point(_ symbol: String, _ text: Text) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .themedFont(.body)
                .foregroundStyle(theme.colors.textSecondary)
                .frame(width: 28)
                .accessibilityHidden(true)
            text
                .themedFont(.subheadline)
                .foregroundStyle(theme.colors.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var buttons: some View {
        VStack(spacing: 10) {
            Text("点“继续”后，系统会询问是否允许 MusicMate 发送通知。")
                .themedFont(.footnote)
                .foregroundStyle(theme.colors.textSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                Task { await consent.confirmExplanation() }
            } label: {
                Text("继续")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.themedPrimary)
            Button {
                consent.declineExplanation()
            } label: {
                Text("暂不开启")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(WeatherSecondaryButtonStyle())
        }
        .padding(.horizontal, 24)
        .padding(.top, 8)
        .padding(.bottom, 16)
    }
}

/// 首页天气卡片下方的一次性邀请“下雨前提醒我？”（何时出现见 `WeatherReminderConsentModel`）：“开启”走同一个说明 → 权限流程
/// 打开降水提醒，“不用了”收起。放在卡片外、紧贴下方，不压卡片上的播放按钮与天气标识。
struct WeatherReminderInviteRow: View {
    let consent: WeatherReminderConsentModel
    @Environment(\.theme) private var theme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: theme.shape.cornerRadius, style: .continuous)
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                message
                Spacer(minLength: 4)
                dismissButton
                acceptButton
            }
            VStack(alignment: .leading, spacing: 10) {
                message
                HStack(spacing: 10) {
                    dismissButton
                    acceptButton
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(theme.colors.surface, in: shape)
    }

    private var message: some View {
        Label {
            Text("下雨前提醒我？")
                .themedFont(.subheadline, weight: .semibold)
                .foregroundStyle(theme.colors.textPrimary)
        } icon: {
            Image(systemName: "bell.badge")
                .foregroundStyle(theme.colors.accent)
                .accessibilityHidden(true)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var dismissButton: some View {
        Button("不用了") {
            consent.dismissHomeInvite()
        }
        .buttonStyle(WeatherSecondaryButtonStyle())
        .accessibilityHint(Text("不开启天气提醒，以后不再询问"))
    }

    private var acceptButton: some View {
        Button("开启") {
            Task { await consent.acceptHomeInvite() }
        }
        .buttonStyle(.themedPrimary)
        .accessibilityHint(Text("先看说明，再决定是否允许通知"))
    }
}
