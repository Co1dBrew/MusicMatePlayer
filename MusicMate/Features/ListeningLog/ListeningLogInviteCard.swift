import MusicMateCore
import Observation
import SwiftUI

/// 收听日志的一次性邀请（PRD FR-REC-01：首次进入收听日志设置页或“为你推荐”时说明用途并邀请开启）。
///
/// 状态来自偏好 `AppPreferences.showsListeningLogInvite`（默认 true）：用户点“开启”“暂不”或直接拨“记录收听日志”开关后
/// 置 false 并保存（load-modify-save，保留其他偏好），之后哪里都不再邀请。收听日志已开启或不可用时不显示（不改偏好）。
///
/// 用法（设置页与“为你推荐”相同）：页面持一个实例
/// `ListeningLogInvite(recorder: env.listening, store: env.store, log: env.log)`，
/// `if invite.isVisible { ListeningLogInviteCard(onEnable: invite.accept, onDecline: invite.decline) }`；
/// 页面上另有开关时，拨开关后调 `markHandled()`。
@MainActor
@Observable
final class ListeningLogInvite {
    /// 偏好里还没邀请过（`showsListeningLogInvite`）。
    private(set) var isPending: Bool

    @ObservationIgnored private let recorder: ListeningRecorder
    @ObservationIgnored private let store: JSONFileStore
    @ObservationIgnored private let log: AppLog

    init(recorder: ListeningRecorder, store: JSONFileStore, log: AppLog) {
        self.recorder = recorder
        self.store = store
        self.log = log
        isPending = store.load(AppPreferences.self, forKey: .preferences)?.showsListeningLogInvite ?? true
    }

    /// 是否显示邀请卡：还没邀请过，且收听日志未开启、日志目录可用。
    var isVisible: Bool { isPending && !recorder.isEnabled && recorder.isAvailable }

    /// “开启”：打开收听日志，并记为已邀请。
    func accept() {
        recorder.setEnabled(true)
        markHandled()
    }

    /// “暂不”：只记为已邀请，收听日志保持关闭。
    func decline() {
        markHandled()
    }

    /// 记为已邀请并保存；已记过则什么也不做。偏好保存失败只记错误码，本次运行仍不再显示。
    func markHandled() {
        guard isPending else { return }
        isPending = false
        var preferences = store.load(AppPreferences.self, forKey: .preferences) ?? .default
        preferences.showsListeningLogInvite = false
        do {
            try store.save(preferences, forKey: .preferences)
        } catch {
            log.error(.listening, "save preferences failed: \(AppLog.code(of: error))")
        }
    }
}

/// 收听日志邀请卡（设置 > 收听日志与隐私 > 收听日志 的页顶；1.2 “为你推荐”复用）：用途说明 +“开启”/“暂不”。
/// 只负责展示；是否显示、点按后的处理交给 `ListeningLogInvite`。卡片自带 `.themedCard()`；放进 List 时给这一行加
/// `.listRowInsets(EdgeInsets())` 与 `.listRowBackground(Color.clear)`。
struct ListeningLogInviteCard: View {
    /// 默认的用途说明。换成别的说法（如“为你推荐”）时保留：记录什么、存本机不上传给开发者（开启 iCloud 同步时同步）、可随时关闭或清除。
    static let defaultMessage: LocalizedStringKey = "开启后，本 App 会在这台设备上记录你在本 App 内播放的歌曲（歌曲 ID、开始时间、听了多久、怎样结束，不含歌名；有天气数据时还记当时的天气情境、白天或夜晚、冷热程度，不记位置），用于“为你推荐”中根据本地规则的推荐并说明理由。记录保存在本机（开启 iCloud 同步时存到你自己的 iCloud），不会上传给开发者；可以随时关闭或清除。"

    private let message: LocalizedStringKey
    private let onEnable: () -> Void
    private let onDecline: () -> Void
    @Environment(\.theme) private var theme

    init(
        message: LocalizedStringKey = ListeningLogInviteCard.defaultMessage,
        onEnable: @escaping () -> Void,
        onDecline: @escaping () -> Void
    ) {
        self.message = message
        self.onEnable = onEnable
        self.onDecline = onDecline
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label {
                Text("开启收听日志？")
                    .themedFont(.headline)
                    .foregroundStyle(theme.colors.textPrimary)
            } icon: {
                Image(systemName: "clock.arrow.circlepath")
                    .themedFont(.headline)
                    .foregroundStyle(theme.colors.accent)
            }
            .accessibilityAddTraits(.isHeader)
            Text(message)
                .themedFont(.subheadline)
                .foregroundStyle(theme.colors.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 12) {
                Button(action: onEnable) {
                    Text("开启")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.themedPrimary)
                Button(action: onDecline) {
                    Text("暂不")
                        .themedFont(.headline)
                        .foregroundStyle(theme.colors.accent)
                        .frame(maxWidth: .infinity, minHeight: ThemeMetrics.minimumHitSize)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .themedCard()
    }
}

#Preview("收听日志邀请卡") {
    ListeningLogInviteCard(onEnable: {}, onDecline: {})
        .padding()
        .themedBackground()
}
