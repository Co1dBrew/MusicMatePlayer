import SwiftUI

/// 首启引导（`router.rootScreen == .onboarding`）：说明 Apple Music 权限的用途 →“继续”弹系统授权框 →
/// 已授权进入主界面；拒绝 / 受限时说明原因，可“去设置”或“暂不授权”（仍可使用主题与设置）。
/// 状态机见 `OnboardingFlow`；完成时 `router.completeOnboarding()` 写入首启标记。
struct OnboardingView: View {
    @Environment(MusicAuthService.self) private var auth
    @Environment(AppRouter.self) private var router
    @Environment(\.openURL) private var openURL
    @Environment(\.theme) private var theme
    @State private var flow = OnboardingFlow()
    @ScaledMetric(relativeTo: .largeTitle) private var badgeSize: CGFloat = 88

    var body: some View {
        ScrollView {
            Group {
                switch flow.step {
                case .intro, .requesting:
                    intro
                case .denied:
                    accessProblem(restricted: false)
                case .restricted:
                    accessProblem(restricted: true)
                }
            }
            .frame(maxWidth: 520)
            .padding(.horizontal, 24)
            .padding(.top, 48)
            .padding(.bottom, 24)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            actions
                .frame(maxWidth: 520)
                .padding(.horizontal, 24)
                .padding(.top, 12)
                .padding(.bottom, 16)
                .frame(maxWidth: .infinity)
                .background(theme.colors.background)
        }
        .themedBackground()
        .onChange(of: auth.authorization) { _, authorization in
            flow.authorizationDidChange(authorization)
        }
        .onChange(of: flow.isFinished) { _, finished in
            if finished { router.completeOnboarding() }
        }
    }

    // MARK: 内容

    private var intro: some View {
        VStack(spacing: 28) {
            badge(systemImage: "music.note")
            VStack(spacing: 10) {
                Text("欢迎使用 MusicMate")
                    .themedFont(.largeTitle, weight: .bold)
                    .foregroundStyle(theme.colors.textPrimary)
                    .accessibilityAddTraits(.isHeader)
                Text("MusicMate 会请求访问 Apple Music 与你的媒体资料库，只用于以下用途：")
                    .themedFont(.body)
                    .foregroundStyle(theme.colors.textSecondary)
            }
            .multilineTextAlignment(.center)
            VStack(alignment: .leading, spacing: 20) {
                featureRow(
                    systemImage: "magnifyingglass",
                    title: "搜索与播放",
                    detail: "在 Apple Music 曲库中搜索歌曲、专辑和艺人并播放。播放完整歌曲需要 Apple Music 订阅。"
                )
                featureRow(
                    systemImage: "square.stack",
                    title: "浏览你的资料库",
                    detail: "查看你添加到资料库的歌曲、专辑、艺人和歌单，播放已购买或已同步的歌曲。"
                )
                featureRow(
                    systemImage: "lock.shield",
                    title: "只在本机处理",
                    detail: "资料库内容只在这台设备上读取和整理，不会上传，也不会用于统计。"
                )
            }
            Text("不授权也可以先使用主题与设置，之后可随时在系统“设置”中开启。")
                .themedFont(.footnote)
                .foregroundStyle(theme.colors.textSecondary)
                .multilineTextAlignment(.center)
        }
    }

    private func accessProblem(restricted: Bool) -> some View {
        let title: LocalizedStringKey = restricted ? "Apple Music 访问受到限制" : "未获得 Apple Music 访问权限"
        let message: LocalizedStringKey = restricted
            ? "这台设备的“屏幕使用时间”或设备管理设置限制了媒体与 Apple Music 的访问。请在“设置”中检查相关限制，或联系设备管理者。"
            : "搜索、播放和浏览资料库需要这项权限。请在“设置”中找到 MusicMate，打开“媒体与 Apple Music”。"
        return VStack(spacing: 20) {
            badge(systemImage: restricted ? "lock" : "hand.raised")
            Text(title)
                .themedFont(.title2, weight: .bold)
                .foregroundStyle(theme.colors.textPrimary)
                .accessibilityAddTraits(.isHeader)
            Text(message)
                .themedFont(.body)
                .foregroundStyle(theme.colors.textSecondary)
            Text("暂不授权也可以使用主题与设置；搜索、资料库等页面会提示你开启权限。")
                .themedFont(.footnote)
                .foregroundStyle(theme.colors.textSecondary)
        }
        .multilineTextAlignment(.center)
    }

    @ViewBuilder
    private var actions: some View {
        switch flow.step {
        case .intro, .requesting:
            // 授权框之前的说明页只放一个“继续”（随后弹系统授权框）。
            Button {
                Task { await flow.requestAccess(using: auth) }
            } label: {
                HStack(spacing: 8) {
                    if flow.step == .requesting {
                        ProgressView()
                            .tint(theme.colors.onAccent)
                    }
                    Text("继续")
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.themedPrimary)
            .disabled(flow.step == .requesting)
        case .denied, .restricted:
            VStack(spacing: 4) {
                Button {
                    openURL.openAppSettings()
                } label: {
                    Text("去设置")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.themedPrimary)
                Button {
                    flow.skip()
                } label: {
                    Text("暂不授权")
                        .themedFont(.body, weight: .semibold)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(theme.colors.accent)
            }
        }
    }

    // MARK: 组件

    private func badge(systemImage: String) -> some View {
        Image(systemName: systemImage)
            .themedFont(.largeTitle, weight: .semibold)
            .foregroundStyle(theme.colors.onAccent)
            .frame(width: badgeSize, height: badgeSize)
            .background(Circle().fill(theme.colors.accent))
            .accessibilityHidden(true)
    }

    private func featureRow(systemImage: String, title: LocalizedStringKey, detail: LocalizedStringKey) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: systemImage)
                .themedFont(.title3, weight: .semibold)
                .foregroundStyle(theme.colors.accent)
                .frame(minWidth: 32)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .themedFont(.headline)
                    .foregroundStyle(theme.colors.textPrimary)
                Text(detail)
                    .themedFont(.subheadline)
                    .foregroundStyle(theme.colors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }
}
