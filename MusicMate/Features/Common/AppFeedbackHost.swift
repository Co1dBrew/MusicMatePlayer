import MusicKit
import SwiftUI

extension View {
    /// 全局反馈的宿主：播放错误（`player.lastError` 的中文原因 + 按 `recoveryAction` 的按钮）、Apple Music 订阅页、全局提示条。
    /// 只挂在当前最上层的界面上：主界面挂一个（完整播放器打开时 `isActive: false`），完整播放器里再挂一个——
    /// SwiftUI 不能在已弹出的界面下面再弹 Alert / 订阅页。
    func appFeedbackHost(isActive: Bool = true) -> some View {
        modifier(AppFeedbackHost(isActive: isActive))
    }
}

private struct AppFeedbackHost: ViewModifier {
    let isActive: Bool

    @Environment(PlayerCoordinator.self) private var player
    @Environment(AppRouter.self) private var router
    @Environment(\.openURL) private var openURL
    @Environment(\.theme) private var theme
    /// 正在提示的错误。与 `player.lastError` 分开：点“重试”后到新命令开始前 lastError 还在，不能据此再弹一次。
    /// 文案在出错时按 `player.lastErrorStation` 定下（电台没有订阅时用电台的说法）。
    @State private var presentedError: PlayerErrorMessage?

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .top) {
                ZStack {
                    if isActive, let notice = router.notice {
                        NoticeBanner(notice: notice)
                            .padding(.horizontal, 16)
                            .padding(.top, 8)
                            .transition(.move(edge: .top).combined(with: .opacity))
                            .task(id: notice.id) {
                                try? await Task.sleep(for: .seconds(3))
                                router.dismissNotice(id: notice.id)
                            }
                    }
                }
                .animation(theme.motion.animation, value: router.notice)
            }
            .onChange(of: player.lastError) { _, error in
                guard isActive, let error else { return }
                presentedError = error.message(station: player.lastErrorStation)
            }
            .alert(errorTitle, isPresented: errorBinding, presenting: presentedError) { message in
                errorActions(for: message.error)
            } message: { message in
                if let suggestion = message.suggestion {
                    Text(suggestion)
                }
            }
            .musicSubscriptionOffer(isPresented: offerBinding, options: offerOptions) { [router] (error: (any Error)?) in
                guard error != nil else { return }
                Task { @MainActor in router.subscriptionOfferDidFailToLoad() }
            }
    }

    // MARK: 播放错误

    private var errorTitle: String {
        presentedError?.title ?? String(localized: "播放出错")
    }

    private var errorBinding: Binding<Bool> {
        Binding(
            get: { isActive && presentedError != nil },
            set: { presented in
                if !presented { presentedError = nil }
            }
        )
    }

    @ViewBuilder
    private func errorActions(for error: PlayerError) -> some View {
        switch error.recoveryAction {
        case .retry:
            // retry() 开始时会清掉 lastError；失败的话会再写一次，这里再提示。
            Button("重试") {
                Task { await player.retry() }
            }
            Button("取消", role: .cancel) {
                player.clearError()
            }
        case .openSettings:
            Button("去设置") {
                player.clearError()
                openURL.openAppSettings()
            }
            Button("取消", role: .cancel) {
                player.clearError()
            }
        case .showSubscriptionOffer:
            Button("了解 Apple Music") {
                player.clearError()
                router.presentSubscriptionOffer(message: .playMusic)
            }
            Button("取消", role: .cancel) {
                player.clearError()
            }
        case .none:
            Button("好", role: .cancel) {
                player.clearError()
            }
        }
    }

    // MARK: 订阅页

    private var offerBinding: Binding<Bool> {
        Binding(
            get: { isActive && router.subscriptionOffer != nil },
            set: { presented in
                if !presented { router.dismissSubscriptionOffer() }
            }
        )
    }

    private var offerOptions: MusicSubscriptionOffer.Options {
        guard let request = router.subscriptionOffer else { return .default }
        return MusicSubscriptionOffer.Options(
            messageIdentifier: request.message.musicKitIdentifier,
            itemID: request.itemID.map { MusicItemID($0) }
        )
    }
}

private extension AppRouter.SubscriptionOfferRequest.Message {
    var musicKitIdentifier: MusicSubscriptionOffer.MessageIdentifier {
        switch self {
        case .join: .join
        case .playMusic: .playMusic
        case .addMusic: .addMusic
        }
    }
}

/// 顶部提示条：轻点关闭；出现时让 VoiceOver 朗读。
private struct NoticeBanner: View {
    let notice: AppRouter.Notice

    @Environment(AppRouter.self) private var router
    @Environment(\.theme) private var theme

    var body: some View {
        Button {
            router.dismissNotice(id: notice.id)
        } label: {
            HStack(spacing: 10) {
                if let systemImage = notice.systemImage {
                    Image(systemName: systemImage)
                        .foregroundStyle(theme.colors.accent)
                        .accessibilityHidden(true)
                }
                Text(notice.message)
                    .foregroundStyle(theme.colors.textPrimary)
                    .multilineTextAlignment(.leading)
            }
            .themedFont(.subheadline, weight: .medium)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(minHeight: 44)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(theme.colors.surface)
                    .shadow(color: theme.shadowColor, radius: 8, y: 2)
            )
        }
        .buttonStyle(.plain)
        .accessibilityHint(Text("轻点关闭"))
        .onAppear {
            AccessibilityNotification.Announcement(notice.message).post()
        }
    }
}
