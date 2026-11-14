import SwiftUI

/// Pro 购买页（PRD 1.4）：Pro 包含的功能、永久免费的范围、价格与购买、恢复购买、等待批准 / 失败 / 已购状态。
///
/// 自身不带 NavigationStack：可推入设置页的导航栈；从功能入口弹出请用 `ProLockedButton` 或 `.proPaywall(feature:)`
/// （以 sheet 显示，带“关闭”）。只读 `EntitlementStore`，不碰 StoreKit。
struct ProView: View {
    /// 从哪个功能入口进来（突出显示该功能）；nil 表示主动打开（如设置页）。
    var highlightedFeature: ProFeature?

    @Environment(EntitlementStore.self) private var entitlements
    @Environment(\.theme) private var theme

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                header
                featureList
                freeNote
                purchaseSection
            }
            .padding()
        }
        .themedBackground()
        .navigationTitle("MusicMate Pro")
        .navigationBarTitleDisplayMode(.inline)
        .task { await entitlements.loadProduct() }
    }

    // MARK: 内容

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            Image(systemName: "sparkles")
                .themedFont(.largeTitle)
                .foregroundStyle(theme.colors.accent)
                .accessibilityHidden(true)
            Text("MusicMate Pro")
                .themedFont(.largeTitle, weight: .bold)
                .foregroundStyle(theme.colors.textPrimary)
                .accessibilityAddTraits(.isHeader)
            Text("一次购买，永久解锁 App 自有的增值功能。不是订阅。")
                .themedFont(.body)
                .foregroundStyle(theme.colors.textSecondary)
            if let highlightedFeature, !entitlements.isUnlocked(highlightedFeature) {
                Label("“\(highlightedFeature.title)”需要 Pro", systemImage: "lock.fill")
                    .themedFont(.subheadline, weight: .semibold)
                    .foregroundStyle(theme.colors.accent)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var featureList: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Pro 包含")
                .themedFont(.headline)
                .foregroundStyle(theme.colors.textPrimary)
                .accessibilityAddTraits(.isHeader)
            ForEach(ProFeature.allCases) { feature in
                ProFeatureRow(feature: feature, isHighlighted: feature == highlightedFeature)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .themedCard()
    }

    private var freeNote: some View {
        Label {
            Text("播放、搜索、资料库浏览永久免费，无广告。另有 2 套内置主题免费使用。")
        } icon: {
            Image(systemName: "checkmark.seal.fill")
                .foregroundStyle(theme.colors.accent)
        }
        .themedFont(.subheadline)
        .foregroundStyle(theme.colors.textSecondary)
    }

    private var purchaseSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            if entitlements.isPro {
                purchasedStatus
            } else {
                buyButton
                purchaseStatus
                restoreButton
            }
            Text("购买后，在使用同一 Apple 账户的其他设备上点“恢复购买”即可解锁。")
                .themedFont(.footnote)
                .foregroundStyle(theme.colors.textSecondary)
        }
    }

    // MARK: 购买状态

    private var purchasedStatus: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("已解锁 Pro，感谢支持！", systemImage: "checkmark.circle.fill")
                .themedFont(.headline)
                .foregroundStyle(theme.colors.accent)
            if !entitlements.isDetermined {
                Text("正在与 App Store 核对购买记录…")
                    .themedFont(.footnote)
                    .foregroundStyle(theme.colors.textSecondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .themedCard()
    }

    private var buyButton: some View {
        Button {
            Task { await entitlements.purchase() }
        } label: {
            HStack(spacing: 8) {
                if entitlements.purchaseState == .purchasing {
                    ProgressView()
                        .tint(theme.colors.onAccent)
                }
                Text(buyTitle)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.themedPrimary)
        .disabled(entitlements.product == nil || entitlements.isRestoring || entitlements.purchaseState == .purchasing)
    }

    private var buyTitle: String {
        if entitlements.purchaseState == .purchasing { return String(localized: "正在购买…") }
        if let product = entitlements.product { return String(localized: "购买 Pro · \(product.displayPrice)") }
        if entitlements.isProductUnavailable { return String(localized: "暂时无法获取价格") }
        return String(localized: "正在获取价格…")
    }

    @ViewBuilder
    private var purchaseStatus: some View {
        if entitlements.product == nil, entitlements.isProductUnavailable {
            retryRow(String(localized: "无法从 App Store 获取 Pro 的价格。"), systemImage: "wifi.exclamationmark") {
                await entitlements.loadProduct()
            }
        }
        switch entitlements.purchaseState {
        case .pending:
            statusLabel(
                String(localized: "购买正在等待批准（例如家长的“询问购买”）。获批后会自动解锁，无需再次购买。"),
                systemImage: "hourglass"
            )
        case .failed(let message):
            retryRow(message, systemImage: "exclamationmark.triangle.fill") {
                await entitlements.purchase()
            }
        case .idle, .purchasing:
            EmptyView()
        }
        if let restoreMessage = entitlements.restoreMessage {
            statusLabel(restoreMessage, systemImage: "info.circle")
        }
    }

    private var restoreButton: some View {
        Button {
            Task { await entitlements.restore() }
        } label: {
            HStack(spacing: 8) {
                if entitlements.isRestoring {
                    ProgressView()
                }
                entitlements.isRestoring ? Text("正在恢复购买…") : Text("恢复购买")
            }
            .themedFont(.body, weight: .semibold)
            .frame(maxWidth: .infinity, minHeight: ThemeMetrics.minimumHitSize)
            .contentShape(Rectangle())
        }
        .foregroundStyle(theme.colors.accent)
        .disabled(entitlements.isRestoring || entitlements.purchaseState == .purchasing)
    }

    private func statusLabel(_ text: String, systemImage: String) -> some View {
        Label(text, systemImage: systemImage)
            .themedFont(.subheadline)
            .foregroundStyle(theme.colors.textSecondary)
    }

    private func retryRow(_ message: String, systemImage: String, action: @escaping @MainActor () async -> Void) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(message, systemImage: systemImage)
                .themedFont(.subheadline)
                .foregroundStyle(theme.colors.danger)
            Button {
                Task { await action() }
            } label: {
                Text("重试")
                    .themedFont(.subheadline, weight: .semibold)
                    .frame(minWidth: ThemeMetrics.minimumHitSize, minHeight: ThemeMetrics.minimumHitSize)
                    .contentShape(Rectangle())
            }
            .foregroundStyle(theme.colors.accent)
        }
    }
}

private struct ProFeatureRow: View {
    let feature: ProFeature
    let isHighlighted: Bool

    @Environment(\.theme) private var theme

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: feature.symbolName)
                .themedFont(.title3)
                .foregroundStyle(theme.colors.accent)
                .frame(minWidth: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(feature.title)
                    .themedFont(.body, weight: .semibold)
                    .foregroundStyle(isHighlighted ? theme.colors.accent : theme.colors.textPrimary)
                if let note = feature.availabilityNote {
                    Text(note)
                        .themedFont(.caption, weight: .semibold)
                        .foregroundStyle(theme.colors.textSecondary)
                }
                Text(feature.detail)
                    .themedFont(.subheadline)
                    .foregroundStyle(theme.colors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - 入口（主题中心、图标页等未解锁时弹出购买页）

extension View {
    /// `feature` 非 nil 时以 sheet 弹出 Pro 购买页（突出该功能，带“关闭”），关闭后置回 nil。
    /// 用于自己判断时机的入口，例如主题中心点了被锁定的主题：
    /// `if themes.isLocked(theme, isPro: entitlements.isPro) { paywallFeature = .premiumThemes }`。
    func proPaywall(feature: Binding<ProFeature?>) -> some View {
        sheet(item: feature) { feature in
            ProSheet(feature: feature)
        }
    }
}

/// 增值功能的入口按钮：已解锁时执行 `action`；未解锁时点按弹出 Pro 购买页（突出 `feature`），
/// 标签后默认加锁标（`showsLock: false` 时由调用方自己画锁定样式）。
///
///     ProLockedButton(.alternateIcons) { icons.setIcon(id) } label: { IconCell(...) }
struct ProLockedButton<Content: View>: View {
    private let feature: ProFeature
    private let showsLock: Bool
    private let action: () -> Void
    private let label: Content

    @Environment(EntitlementStore.self) private var entitlements
    @State private var paywallFeature: ProFeature?

    init(_ feature: ProFeature, showsLock: Bool = true, action: @escaping () -> Void, @ViewBuilder label: () -> Content) {
        self.feature = feature
        self.showsLock = showsLock
        self.action = action
        self.label = label()
    }

    var body: some View {
        let isUnlocked = entitlements.isUnlocked(feature)
        Button {
            if entitlements.isUnlocked(feature) {
                action()
            } else {
                paywallFeature = feature
            }
        } label: {
            HStack(spacing: 6) {
                label
                if showsLock, !isUnlocked {
                    Image(systemName: "lock.fill")
                        .imageScale(.small)
                        .accessibilityHidden(true)
                }
            }
        }
        .accessibilityHint(isUnlocked ? Text(verbatim: "") : Text("需要 Pro，轻点查看购买选项"))
        .proPaywall(feature: $paywallFeature)
    }
}

/// 以 sheet 弹出的购买页：自带导航栏与“关闭”。
private struct ProSheet: View {
    let feature: ProFeature

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ProView(highlightedFeature: feature)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("关闭") { dismiss() }
                    }
                }
        }
    }
}

#if DEBUG_PANEL
#Preview {
    let environment = AppEnvironment.preview()
    NavigationStack {
        ProView(highlightedFeature: .premiumThemes)
    }
    .themeRoot(environment.themes)
    .environment(environment.entitlements)
}
#endif
