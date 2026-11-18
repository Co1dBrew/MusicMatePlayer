import SwiftUI

/// “开启个性化推荐”邀请（sheet）：说明记录什么、用来做什么，“开启”/“暂不开启”二选一（不能下滑关闭）。
/// 版式照引导页：可滚动的说明 + 底部固定的按钮区，颜色与字体取当前主题 Token。选择的处理见 `PersonalizationInvite`。
struct PersonalizationInviteView: View {
    let invite: PersonalizationInvite
    /// 点了任一按钮之后（收起 sheet）。
    let onFinish: () -> Void

    @Environment(\.theme) private var theme
    @ScaledMetric(relativeTo: .largeTitle) private var badgeSize: CGFloat = 72

    var body: some View {
        ScrollView {
            content
                .frame(maxWidth: 520)
                .padding(.horizontal, 24)
                .padding(.top, 40)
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
        .interactiveDismissDisabled()
    }

    private var content: some View {
        VStack(spacing: 28) {
            Image(systemName: "sparkles")
                .themedFont(.largeTitle, weight: .semibold)
                .foregroundStyle(theme.colors.onAccent)
                .frame(width: badgeSize, height: badgeSize)
                .background(Circle().fill(theme.colors.accent))
                .accessibilityHidden(true)
            VStack(spacing: 10) {
                Text("开启个性化推荐")
                    .themedFont(.title2, weight: .bold)
                    .foregroundStyle(theme.colors.textPrimary)
                    .accessibilityAddTraits(.isHeader)
                Text("MusicMate 可以在这台设备上记录你的收听日志、搜索词和听歌识曲结果，用来生成“猜你喜欢”和“每日推荐”。")
                    .themedFont(.body)
                    .foregroundStyle(theme.colors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .multilineTextAlignment(.center)
            VStack(alignment: .leading, spacing: 18) {
                point(systemImage: "lock.shield", text: "记录保存在本机，开启 iCloud 同步时存到你自己的 iCloud，开发者看不到，也不会出售")
                point(systemImage: "bell.slash", text: "推荐只在 App 里显示，不会发送通知")
                point(systemImage: "gearshape", text: "随时可以在 设置 > 收听日志与隐私 中关闭或清除")
            }
            if !invite.canEnableListeningLog {
                Text("这台设备现在无法保存收听日志，开启后只记录搜索词和听歌识曲结果。")
                    .themedFont(.footnote)
                    .foregroundStyle(theme.colors.textSecondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func point(systemImage: String, text: LocalizedStringKey) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Image(systemName: systemImage)
                .themedFont(.title3, weight: .semibold)
                .foregroundStyle(theme.colors.accent)
                .frame(minWidth: 32)
                .accessibilityHidden(true)
            Text(text)
                .themedFont(.body)
                .foregroundStyle(theme.colors.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    private var actions: some View {
        VStack(spacing: 4) {
            Button {
                invite.accept()
                onFinish()
            } label: {
                Text("开启")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.themedPrimary)
            Button {
                invite.decline()
                onFinish()
            } label: {
                Text("暂不开启")
                    .themedFont(.body, weight: .semibold)
                    .frame(maxWidth: .infinity, minHeight: ThemeMetrics.minimumHitSize)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(theme.colors.accent)
        }
    }
}

extension View {
    /// 挂在主界面上（`RootView` 的 `.main`：在主题导入面板之内、`MainTabView` 自己的完整播放器与订阅页之外），
    /// 需要时弹出“开启个性化推荐”。见 `PersonalizationInvitePresenter`。
    func personalizationInvitePresenter() -> some View {
        modifier(PersonalizationInvitePresenter())
    }
}

/// 主界面出现后按 `PersonalizationInvitePolicy` 弹出邀请：
/// - 新装在引导完成、根界面切到主界面时弹（同一次运行）；老用户在启动进入主界面时弹。先等 `settleDelay`：
///   让根界面的切换动画走完，也让启动时的其他弹出（从其他 App 打开主题包时的导入面板）先出现。
/// - 完整播放器、订阅页或主题导入面板显示时先不弹，都关掉后再弹；已弹出时主题导入开始（RootView 会收起其他弹出），
///   邀请也先收起（不记为已询问），导入结束后再弹。
private struct PersonalizationInvitePresenter: ViewModifier {
    @Environment(AppEnvironment.self) private var environment
    @Environment(AppRouter.self) private var router
    @Environment(ThemeImportCoordinator.self) private var themeImport
    @State private var invite: PersonalizationInvite?
    @State private var isPresented = false

    private static let settleDelay: Duration = .milliseconds(600)

    private static let launchOverride: PersonalizationInvitePolicy.LaunchOverride = {
        #if DEBUG_PANEL
        return PersonalizationInvitePolicy.LaunchOverride(arguments: ProcessInfo.processInfo.arguments)
        #else
        return .none
        #endif
    }()

    private struct Trigger: Hashable {
        var wantsInvite: Bool
        var canPresent: Bool
    }

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $isPresented) {
                if let invite {
                    PersonalizationInviteView(invite: invite) { isPresented = false }
                }
            }
            .task(id: Trigger(wantsInvite: wantsInvite, canPresent: canPresent)) { await update() }
    }

    private var wantsInvite: Bool {
        guard let invite else { return false }
        return PersonalizationInvitePolicy.shouldPresent(
            hasCompletedOnboarding: router.hasCompletedOnboarding,
            hasShownInvite: invite.hasShown,
            isRunningUnitTests: AppEnvironment.isRunningUnitTests,
            launchOverride: Self.launchOverride
        )
    }

    private var canPresent: Bool {
        PersonalizationInvitePolicy.canPresentNow(
            isNowPlayingPresented: router.isNowPlayingPresented,
            isSubscriptionOfferPresented: router.subscriptionOffer != nil,
            isThemeImportActive: themeImport.phase != .idle
        )
    }

    private func update() async {
        guard invite != nil else {
            // 第一次出现：读偏好建好状态（wantsInvite 随之变化，task 重跑）。
            invite = PersonalizationInvite(environment: environment, ignoresStoredFlag: Self.launchOverride == .forced)
            return
        }
        guard canPresent else {
            if isPresented { isPresented = false }
            return
        }
        guard wantsInvite, !isPresented else { return }
        try? await Task.sleep(for: Self.settleDelay)
        guard !Task.isCancelled, wantsInvite, canPresent else { return }
        isPresented = true
    }
}

#if DEBUG_PANEL
#Preview("开启个性化推荐") {
    PersonalizationInviteView(invite: PersonalizationInvite(environment: .preview())) {}
        .themedBackground()
}
#endif
