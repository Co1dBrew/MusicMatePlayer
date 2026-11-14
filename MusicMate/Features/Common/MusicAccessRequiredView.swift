import SwiftUI
import UIKit

/// 页面需要的音乐权限。
enum MusicAccessRequirement: Hashable {
    /// 资料库内容：只要授权（没有订阅也能浏览，已购买或已同步的歌曲也能播放）。
    case library
    /// Apple Music 曲库内容（搜索、推荐）：要授权；没有订阅时内容照常显示，顶部说明播放需要订阅。
    case catalog
}

/// 权限空态的状态（由授权与订阅状态映射，纯函数，单测覆盖）。
enum MusicAccessStatus: Hashable {
    /// 可以显示内容。
    case ready
    /// 还没请求过授权：说明 +“授权访问”（弹系统授权框）。
    case notDetermined
    /// 用户拒绝，或在系统设置里撤回了授权：说明 +“去设置”。
    case denied
    /// 受“屏幕使用时间”或设备管理限制：说明 +“去设置”。
    case restricted
    /// 已授权、没有 Apple Music 订阅（只对曲库内容）：内容照常显示，顶部说明；Apple 允许该账户订阅时给出“了解 Apple Music”。
    case subscriptionRequired(canSubscribe: Bool)

    static func resolve(
        authorization: MusicAuthService.Authorization,
        subscription: MusicAuthService.Subscription,
        requirement: MusicAccessRequirement
    ) -> MusicAccessStatus {
        switch authorization {
        case .notDetermined: return .notDetermined
        case .denied: return .denied
        case .restricted: return .restricted
        case .authorized: break
        }
        // 订阅状态未知（刚启动）或读取失败时不打扰；真正播放时由 PlayerCoordinator 再判断。
        guard requirement == .catalog, case let .notSubscribed(canBecomeSubscriber) = subscription else { return .ready }
        return .subscriptionRequired(canSubscribe: canBecomeSubscriber)
    }

    /// 是否整页换成空态（没有授权时）。订阅说明不挡内容。
    var blocksContent: Bool {
        switch self {
        case .notDetermined, .denied, .restricted: true
        case .ready, .subscriptionRequired: false
        }
    }
}

/// 需要音乐权限的内容外壳：没有授权时换成 `MusicAccessRequiredView`；`.catalog` 内容在没有订阅时顶部显示说明条。
/// `style` 为 `.page`（默认）时空态占满整页；`.embedded` 用于页面里的一个区块（首页“最近播放”），空态只是一张紧凑卡片。
/// 状态来自 `MusicAuthService`（启动与回到前台时刷新），在系统设置里撤回权限、回到 App 后立即切到空态。
///
///     MusicAccessGate(requirement: .library) { LibraryContent() }
///         .navigationTitle(Text("资料库"))
struct MusicAccessGate<Content: View>: View {
    private let requirement: MusicAccessRequirement
    private let style: MusicAccessRequiredView.Style
    private let content: Content

    @Environment(MusicAuthService.self) private var auth

    init(
        requirement: MusicAccessRequirement,
        style: MusicAccessRequiredView.Style = .page,
        @ViewBuilder content: () -> Content
    ) {
        self.requirement = requirement
        self.style = style
        self.content = content()
    }

    var body: some View {
        let status = MusicAccessStatus.resolve(
            authorization: auth.authorization,
            subscription: auth.subscription,
            requirement: requirement
        )
        if status.blocksContent {
            MusicAccessRequiredView(status: status, style: style)
        } else {
            content
                .safeAreaInset(edge: .top, spacing: 0) {
                    if case let .subscriptionRequired(canSubscribe) = status {
                        SubscriptionRequiredBanner(canSubscribe: canSubscribe)
                    }
                }
        }
    }
}

/// 没有音乐权限时的空态：说明原因，并给出能解决问题的操作（授权访问 / 去设置）。
struct MusicAccessRequiredView: View {
    /// 排版样式。
    enum Style {
        /// 整页（搜索、资料库）：占满页面、画主题背景，内容居中。
        case page
        /// 嵌在页面的一个区块里（首页“最近播放”）：所在页面已有背景与滚动，这里不画背景、不撑满，用紧凑的卡片排版。
        case embedded
    }

    let status: MusicAccessStatus
    let style: Style

    @Environment(MusicAuthService.self) private var auth
    @Environment(\.openURL) private var openURL
    @Environment(\.theme) private var theme
    @State private var isRequesting = false

    init(status: MusicAccessStatus, style: Style = .page) {
        self.status = status
        self.style = style
    }

    var body: some View {
        switch style {
        case .page:
            ViewThatFits(in: .vertical) {
                panel
                ScrollView { panel }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .themedBackground()
        case .embedded:
            compactPanel
        }
    }

    /// 嵌入样式：图标在左，标题、说明与按钮左对齐；水平边距与所在区块的标题对齐。
    private var compactPanel: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: systemImage)
                .themedFont(.title3, weight: .semibold)
                .foregroundStyle(theme.colors.textSecondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                Text(title)
                    .themedFont(.headline)
                    .foregroundStyle(theme.colors.textPrimary)
                    .accessibilityAddTraits(.isHeader)
                Text(message)
                    .themedFont(.subheadline)
                    .foregroundStyle(theme.colors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                action
                    .padding(.top, 4)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .themedCard()
        .padding(.horizontal)
    }

    private var panel: some View {
        VStack(spacing: 14) {
            Image(systemName: systemImage)
                .themedFont(.largeTitle, weight: .semibold)
                .foregroundStyle(theme.colors.textSecondary)
                .accessibilityHidden(true)
            Text(title)
                .themedFont(.title3, weight: .semibold)
                .foregroundStyle(theme.colors.textPrimary)
                .accessibilityAddTraits(.isHeader)
            Text(message)
                .themedFont(.body)
                .foregroundStyle(theme.colors.textSecondary)
            action
                .padding(.top, 6)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: 440)
        .padding(24)
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private var action: some View {
        switch status {
        case .notDetermined:
            Button {
                Task {
                    isRequesting = true
                    await auth.request()
                    isRequesting = false
                }
            } label: {
                Text("授权访问")
                    .frame(minWidth: 160)
            }
            .buttonStyle(.themedPrimary)
            .disabled(isRequesting)
        case .denied, .restricted:
            Button {
                openURL.openAppSettings()
            } label: {
                Text("去设置")
                    .frame(minWidth: 160)
            }
            .buttonStyle(.themedPrimary)
        case .ready, .subscriptionRequired:
            EmptyView()
        }
    }

    private var systemImage: String {
        switch status {
        case .denied: "hand.raised"
        case .restricted: "lock"
        case .notDetermined, .ready, .subscriptionRequired: "music.note.list"
        }
    }

    private var title: LocalizedStringKey {
        switch status {
        case .denied: "没有 Apple Music 访问权限"
        case .restricted: "Apple Music 访问受到限制"
        case .notDetermined, .ready, .subscriptionRequired: "需要访问 Apple Music"
        }
    }

    private var message: LocalizedStringKey {
        switch status {
        case .denied:
            "访问权限已被拒绝或撤回。请在“设置”中找到 MusicMate，打开“媒体与 Apple Music”。"
        case .restricted:
            "这台设备的“屏幕使用时间”或设备管理设置限制了媒体与 Apple Music 的访问。请在“设置”中检查相关限制，或联系设备管理者。"
        case .notDetermined, .ready, .subscriptionRequired:
            "搜索、播放和浏览资料库需要访问 Apple Music 与你的媒体资料库。资料库内容只在本机处理，不会上传。"
        }
    }
}

/// 已授权、没有 Apple Music 订阅时，曲库页面顶部的说明条。
struct SubscriptionRequiredBanner: View {
    let canSubscribe: Bool

    @Environment(AppRouter.self) private var router
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "music.note")
                .themedFont(.headline, weight: .semibold)
                .foregroundStyle(theme.colors.accent)
                .accessibilityHidden(true)
            Text(message)
                .themedFont(.footnote)
                .foregroundStyle(theme.colors.textPrimary)
                .frame(maxWidth: .infinity, alignment: .leading)
            if canSubscribe {
                Button {
                    router.presentSubscriptionOffer(message: .join)
                } label: {
                    Text("了解 Apple Music")
                        .themedFont(.footnote, weight: .semibold)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .background(theme.colors.surfaceSecondary)
    }

    private var message: LocalizedStringKey {
        canSubscribe
            ? "播放 Apple Music 曲库中的歌曲需要订阅。资料库里已购买或已同步的歌曲仍可播放。"
            : "当前账户无法播放 Apple Music 曲库中的歌曲。资料库里已购买或已同步的歌曲仍可播放。"
    }
}

extension OpenURLAction {
    /// 打开本 App 在系统“设置”中的页面（Apple Music 权限被拒绝、受限或撤回时）。
    func openAppSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        self(url)
    }
}
