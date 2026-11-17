import MusicMateCore
import SwiftUI
import UserNotifications

/// 设置 > 天气与通知 的“天气提醒”分组（1.4 FR-WX-08，在“推荐”与“天气数据”之间）：
/// - 通知权限被拒时最上面一行“通知已在系统设置中关闭”+“打开系统设置”（本 App 的通知设置页）。
/// - 四类提醒的开关，各带一行说明；打开走同意流程（先说明、再申请权限，见 `WeatherReminderConsentModel`），关掉立即生效。
/// - 早晨问候打开后显示问候时间（默认 7:30）；每天最多 1 / 2 / 3 条（默认 2）；免打扰开始 / 结束（默认 22:00 – 次日 8:00）。
/// - 分组底部如实说明排程方式与不准的可能。
struct WeatherReminderSettingsSection: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.theme) private var theme
    @Environment(\.openURL) private var openURL

    var body: some View {
        let consent = environment.weatherReminderConsent
        let reminders = consent.reminders
        let endTitle: LocalizedStringKey = reminders.quietHoursEnd < reminders.quietHoursStart ? "免打扰结束（次日）" : "免打扰结束"
        Section {
            if environment.weatherReminders.authorizationStatus == .denied {
                deniedRow
            }
            ForEach(WeatherReminderKind.allCases, id: \.self) { kind in
                reminderToggle(kind, consent: consent)
                if kind == .morningGreeting, consent.isOn(.morningGreeting) {
                    timeRow("问候时间", time: reminders.morningTime, consent: consent) { consent.setMorningTime($0) }
                }
            }
            Picker(selection: Binding(get: { reminders.dailyLimit }, set: { consent.setDailyLimit($0) })) {
                ForEach(Array(WeatherReminderSettings.dailyLimitRange), id: \.self) { limit in
                    Text("\(limit) 条").tag(limit)
                }
            } label: {
                rowTitle("每天最多")
            }
            .themedListRowBackground()
            timeRow("免打扰开始", time: reminders.quietHoursStart, consent: consent) { consent.setQuietHoursStart($0) }
            timeRow(endTitle, time: reminders.quietHoursEnd, consent: consent) { consent.setQuietHoursEnd($0) }
        } header: {
            Text("天气提醒")
        } footer: {
            Text("提醒按天气预报提前排好，系统决定后台刷新的时机，提醒可能提前、推迟或不准确；免打扰时段内不发（早晨问候按你选的时间发）；不转发气象预警。")
                .themedFont(.footnote)
                .foregroundStyle(theme.colors.textSecondary)
        }
    }

    private func reminderToggle(_ kind: WeatherReminderKind, consent: WeatherReminderConsentModel) -> some View {
        // 在 body 里读（含“正在打开”），状态变了整组重算，开关跟着回到正确的值。
        let isOn = consent.isOn(kind)
        return Toggle(isOn: Binding(get: { isOn }, set: { consent.setEnabled($0, for: kind) })) {
            VStack(alignment: .leading, spacing: 2) {
                Text(kind.displayName)
                    .themedFont(.body)
                    .foregroundStyle(theme.colors.textPrimary)
                Text(kind.settingsDescription)
                    .themedFont(.footnote)
                    .foregroundStyle(theme.colors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .themedListRowBackground()
    }

    private var deniedRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text("通知已在系统设置中关闭")
                        .themedFont(.body, weight: .semibold)
                        .foregroundStyle(theme.colors.textPrimary)
                    Text("天气提醒不会发出。可以在系统设置中允许 MusicMate 发送通知。")
                        .themedFont(.footnote)
                        .foregroundStyle(theme.colors.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } icon: {
                Image(systemName: "bell.slash")
                    .foregroundStyle(theme.colors.textSecondary)
                    .accessibilityHidden(true)
            }
            Button {
                if let url = NotificationSettingsLink.url { openURL(url) }
            } label: {
                Text("打开系统设置")
                    .themedFont(.body, weight: .semibold)
                    .foregroundStyle(theme.colors.accent)
                    .frame(minHeight: ThemeMetrics.minimumHitSize)
            }
            .buttonStyle(.borderless)
            .accessibilityHint(Text("打开系统设置里 MusicMate 的通知设置"))
        }
        .padding(.top, 4)
        .themedListRowBackground()
    }

    private func rowTitle(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .themedFont(.body)
            .foregroundStyle(theme.colors.textPrimary)
    }

    private func timeRow(
        _ title: LocalizedStringKey,
        time: WeatherReminderTimeOfDay,
        consent: WeatherReminderConsentModel,
        set: @escaping (Date) -> Void
    ) -> some View {
        DatePicker(
            selection: Binding(get: { consent.pickerDate(for: time) }, set: set),
            displayedComponents: .hourAndMinute
        ) {
            rowTitle(title)
        }
        .themedListRowBackground()
    }
}
