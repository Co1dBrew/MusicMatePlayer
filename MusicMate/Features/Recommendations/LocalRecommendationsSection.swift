import MusicMateCore
import SwiftUI

/// “为你推荐”整页的“根据本地规则”部分（N2，PRD FR-REC-01 / 02 / 03），放在 Apple Music 推荐、相似艺人、电台之后。
/// 状态全在 `LocalRecommendationsModel`；这里只按 `status` 展示：
/// - 日志未开启：邀请卡（一次性，“开启”后自动开始记录并说明要积累一段时间）或一句说明 + 收听日志设置入口；日志不可用：一句说明。
/// - 读取资料库（进度、取消）/ 计算中 / 读取失败（重试）/ 已取消（重新读取）。
/// - 数据不足、资料库为空、没有合格卡片：Core 的原因，不编造卡片。
/// - 有卡片：每张卡 = 来源标签“根据本地规则”+ 标题 + 推荐原因 + 一行统计 + 前几首预览 + 播放 / 随机播放，点标题区进详情。
struct LocalRecommendationsSection: View {
    let model: LocalRecommendationsModel
    /// 分区标题（“猜你喜欢”页底部用“按主题”）。
    var title: LocalizedStringKey = "根据你的收听"
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.theme) private var theme

    var body: some View {
        let status = model.status
        if status != .waiting {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    ShelfSectionHeader(title: title)
                    Text("只用这台设备上的收听日志和资料库数据计算，不会上传。")
                        .themedFont(.footnote)
                        .foregroundStyle(theme.colors.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                content(status)
            }
            .padding(.horizontal)
        }
    }

    @ViewBuilder
    private func content(_ status: LocalRecommendationsModel.Status) -> some View {
        switch status {
        case .waiting:
            EmptyView()
        case .invite:
            ListeningLogInviteCard(
                message: LocalizedStringKey(LocalRecommendationsText.inviteMessage),
                onEnable: { Task { await model.acceptInvite(from: environment.repository) } },
                onDecline: { model.declineInvite() }
            )
        case .logDisabled:
            LocalRecommendationsNote(systemImage: "clock.arrow.circlepath", title: String(localized: "收听日志未开启"), message: LocalRecommendationsText.disabledNote) {
                NavigationLink {
                    ListeningLogSettingsView()
                        .extendsToDockedPlayer()
                } label: {
                    Label("收听日志设置", systemImage: "gearshape")
                        .themedFont(.subheadline, weight: .semibold)
                        .frame(minHeight: ThemeMetrics.minimumHitSize)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(theme.colors.accent)
                .accessibilityHint(Text("打开收听日志设置页"))
            }
        case .logUnavailable:
            LocalRecommendationsNote(systemImage: "exclamationmark.triangle", title: String(localized: "收听日志暂不可用"), message: LocalRecommendationsText.unavailableNote)
        case let .loadingLibrary(count):
            LocalRecommendationsProgressRow(text: String(localized: "正在读取资料库… 已读取 \(count) 首")) {
                Button("取消") { model.cancel() }
                    .buttonStyle(.borderless)
                    .frame(minWidth: ThemeMetrics.minimumHitSize, minHeight: ThemeMetrics.minimumHitSize)
                    .accessibilityLabel(Text("取消读取资料库"))
            }
        case .computing:
            LocalRecommendationsProgressRow(text: String(localized: "正在根据本地规则计算…")) { EmptyView() }
        case let .failed(error):
            LocalRecommendationsNote(
                systemImage: "exclamationmark.triangle",
                title: String(localized: "资料库没有读取出来"),
                message: error.errorDescription ?? String(localized: "读取资料库失败。")
            ) {
                retryButton(String(localized: "重试"))
            }
        case .cancelled:
            LocalRecommendationsNote(
                systemImage: "pause.circle",
                title: String(localized: "已取消读取资料库"),
                message: String(localized: "根据本地规则的推荐需要先读取资料库。")
            ) {
                retryButton(String(localized: "重新读取"))
            }
        case let .unavailable(reason):
            LocalRecommendationsNote(
                systemImage: reason.systemImage,
                title: LocalRecommendationsText.title(for: reason),
                message: LocalRecommendationsText.message(for: reason)
            )
        case let .cards(cards):
            ForEach(cards) { card in
                LocalRecommendationCardView(card: card)
            }
        }
    }

    private func retryButton(_ title: String) -> some View {
        Button {
            Task { await model.retry(from: environment.repository) }
        } label: {
            Label(title, systemImage: "arrow.clockwise")
        }
        .buttonStyle(.themedPrimary)
    }
}

private extension LocalRecommendationUnavailableReason {
    var systemImage: String {
        switch self {
        case .insufficientEvents: "clock.arrow.circlepath"
        case .emptyLibrary: "music.note.list"
        case .noQualifiedCard: "sparkles"
        case .listeningLogDisabled: "clock.arrow.circlepath"
        }
    }
}

// MARK: - 说明与进度

/// 紧凑说明卡（左对齐）：图标 + 标题 + 说明，可带一个操作。
private struct LocalRecommendationsNote<Action: View>: View {
    let systemImage: String
    let title: String
    let message: String
    @ViewBuilder let action: Action
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: systemImage)
                .themedFont(.headline)
                .foregroundStyle(theme.colors.textSecondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: title)
                    .themedFont(.subheadline, weight: .semibold)
                    .foregroundStyle(theme.colors.textPrimary)
                Text(verbatim: message)
                    .themedFont(.footnote)
                    .foregroundStyle(theme.colors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                action
            }
            Spacer(minLength: 0)
        }
        .themedCard()
    }
}

private extension LocalRecommendationsNote where Action == EmptyView {
    init(systemImage: String, title: String, message: String) {
        self.init(systemImage: systemImage, title: title, message: message) { EmptyView() }
    }
}

private struct LocalRecommendationsProgressRow<Action: View>: View {
    let text: String
    @ViewBuilder let action: Action
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: 12) {
            ProgressView()
            Text(verbatim: text)
                .themedFont(.subheadline)
                .foregroundStyle(theme.colors.textSecondary)
            Spacer(minLength: 0)
            action
        }
        .frame(minHeight: ThemeMetrics.minimumHitSize)
        .themedCard()
    }
}

// MARK: - 卡片

/// 一张本地推荐卡片：来源标签 + 标题 + 推荐原因 + 一行统计（点按进详情）、前几首预览（点按从这首开始播放这张卡片）、
/// 播放 / 随机播放。
private struct LocalRecommendationCardView: View {
    let card: LocalRecommendationDisplayCard
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            NavigationLink {
                LocalRecommendationDetailView(card: card)
                    .extendsToDockedPlayer()
            } label: {
                HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .leading, spacing: 6) {
                        RecommendationSourceBadge(source: .localRules)
                        Text(verbatim: card.title)
                            .themedFont(.headline)
                            .foregroundStyle(theme.colors.textPrimary)
                        Text(verbatim: card.reason)
                            .themedFont(.subheadline)
                            .foregroundStyle(theme.colors.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(verbatim: LocalRecommendationsText.statsLine(card.stats))
                            .themedFont(.caption, weight: .medium)
                            .foregroundStyle(theme.colors.textSecondary)
                    }
                    .multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .themedFont(.footnote, weight: .semibold)
                        .foregroundStyle(theme.colors.textSecondary)
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(Text("查看这张卡片的全部 \(card.items.count) 首歌"))

            VStack(spacing: 0) {
                ForEach(card.previewItems.indices, id: \.self) { index in
                    TrackRow(tracks: card.items, index: index, detail: .artist)
                }
            }
            if card.items.count > card.previewItems.count {
                NavigationLink {
                    LocalRecommendationDetailView(card: card)
                        .extendsToDockedPlayer()
                } label: {
                    Text("查看全部 \(card.items.count) 首")
                        .themedFont(.subheadline, weight: .semibold)
                        .frame(minHeight: ThemeMetrics.minimumHitSize)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(theme.colors.accent)
            }
            LocalRecommendationPlayButtons(items: card.items)
        }
        .themedCard()
    }
}

private struct LocalRecommendationPlayButtons: View {
    let items: [TrackItem]
    @Environment(PlayerCoordinator.self) private var player
    @Environment(AppRouter.self) private var router

    var body: some View {
        HStack(spacing: 12) {
            Button {
                play(shuffled: false)
            } label: {
                Label("播放", systemImage: "play.fill").frame(maxWidth: .infinity)
            }
            Button {
                play(shuffled: true)
            } label: {
                Label("随机播放", systemImage: "shuffle").frame(maxWidth: .infinity)
            }
        }
        .buttonStyle(.themedPrimary)
        .disabled(items.isEmpty)
    }

    private func play(shuffled: Bool) {
        let items = items, player = player, router = router
        Task { await TrackListPlayback.play(items, shuffled: shuffled, player: player, router: router) }
    }
}

// MARK: - 详情

/// 本地推荐卡片的详情：推荐原因与统计、播放 / 随机播放、全部曲目（`TrackRow`：点按从这首开始播放）。
/// 快照里找不到的曲目不列出，页脚说明条数。
struct LocalRecommendationDetailView: View {
    let card: LocalRecommendationDisplayCard
    @Environment(\.theme) private var theme

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    RecommendationSourceBadge(source: .localRules)
                    Text(verbatim: card.reason)
                        .themedFont(.subheadline)
                        .foregroundStyle(theme.colors.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(verbatim: LocalRecommendationsText.statsLine(card.stats))
                        .themedFont(.caption, weight: .medium)
                        .foregroundStyle(theme.colors.textSecondary)
                }
                .padding(.vertical, 4)
                LocalRecommendationPlayButtons(items: card.items)
            }
            .themedListRowBackground()
            Section {
                ForEach(card.items.indices, id: \.self) { index in
                    TrackRow(tracks: card.items, index: index)
                }
            } header: {
                Text("歌曲（\(card.items.count) 首）")
            } footer: {
                if card.droppedCount > 0 {
                    Text("另有 \(card.droppedCount) 首在资料库里找不到，未列出。")
                }
            }
            .themedListRowBackground()
        }
        .scrollContentBackground(.hidden)
        .themedBackground()
        .navigationTitle(Text(verbatim: card.title))
        .navigationBarTitleDisplayMode(.inline)
    }
}
