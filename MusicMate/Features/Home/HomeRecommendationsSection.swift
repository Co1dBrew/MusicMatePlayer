import MusicMateCore
import SwiftUI

/// 首页“为你推荐”区块显示什么（纯数据，可单测）：Apple Music 推荐里第一个有条目的货架，只取前 `maxItems` 项。
/// - 返回空、货架都没有条目 → `.empty`：说明可能与地区、账号或推荐还在生成有关，不说成“你没有偏好”（同整页原则）。
/// - 失败 → `.failed`（原因 + 重试）；下拉刷新时 `RecommendationsModel` 保留已显示的货架，这里照常显示它。
nonisolated enum HomeRecommendationsContent: Equatable {
    case loading
    /// 第一个有条目的货架，条目已截到 `maxItems` 项。
    case shelf(RecommendationShelf)
    case empty
    case failed(String)

    /// 首页最多显示几项（其余在“查看全部”的整页里）。
    static let maxItems = 10

    init(phase: RecommendationPhase<[RecommendationShelf]>, maxItems: Int = Self.maxItems) {
        switch phase {
        case .idle, .loading:
            self = .loading
        case .empty:
            self = .empty
        case .failed(let reason):
            self = .failed(reason)
        case .loaded(let shelves):
            guard var first = shelves.first(where: { !$0.items.isEmpty }) else {
                self = .empty
                return
            }
            first.items = Array(first.items.prefix(max(1, maxItems)))
            self = .shelf(first)
        }
    }

    /// 空态说明（紧凑版）：只说 Apple Music 暂时没给，以及可能的原因。
    static var emptyMessage: String {
        String(localized: "Apple Music 暂时没有给出推荐，可能与所在地区、账号状态有关，也可能推荐还在生成中，稍后再来看看。")
    }

    /// 货架标题行：Apple Music 给了标题且不是“为你推荐”（区块标题已经是它）时显示。
    static func shelfCaption(for shelf: RecommendationShelf) -> String? {
        guard let title = shelf.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty,
              title != String(localized: "为你推荐") else { return nil }
        return title
    }
}

/// 首页“为你推荐”区块下方的本地推荐入口行（纯数据，可单测）：只在收听日志已开启且可用时显示。
/// 首页不催促开启（邀请只在整页出现），也不为它读取资料库快照——是否有卡片由整页计算。
nonisolated enum HomeLocalRecommendationsEntry {
    static func isVisible(isListeningLogEnabled: Bool, isListeningLogAvailable: Bool) -> Bool {
        isListeningLogEnabled && isListeningLogAvailable
    }

    static var title: String {
        String(localized: "根据你在本 App 的收听生成的推荐")
    }
}

/// 首页“为你推荐”区块：标题 +“查看全部”（推入整页，始终可用，没有权限时由整页自己说明），
/// 内容单独包 `MusicAccessGate(.catalog, .embedded)`。状态用 `RecommendationsModel`，只加载 Apple Music 推荐
/// （`loadAppleIfNeeded()` / 首页下拉刷新 `refreshApple()` / 失败重试 `retryApple()`），取第一个有条目的货架横向展示。
/// 收听日志已开启时，下方再加一行本地推荐入口（`HomeLocalRecommendationsEntry`，推入同一个整页）。
/// 进入首页不发播放命令；只有点电台卡片才开播（`StationCard`，错误由 AppFeedbackHost 弹出）。
struct HomeRecommendationsSection: View {
    let model: RecommendationsModel
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
                .padding(.horizontal)
            MusicAccessGate(requirement: .catalog, style: .embedded) {
                content
                    .task(id: ObjectIdentifier(environment.repository)) {
                        model.setRepository(environment.repository)
                        await model.loadAppleIfNeeded()
                    }
            }
            if HomeLocalRecommendationsEntry.isVisible(
                isListeningLogEnabled: environment.listening.isEnabled,
                isListeningLogAvailable: environment.listening.isAvailable
            ) {
                localEntry
                    .padding(.horizontal)
            }
        }
    }

    /// 本地推荐入口：来源标签“根据本地规则”+ 一句说明，推入“为你推荐”整页（本地部分在 Apple Music 推荐之后）。
    private var localEntry: some View {
        NavigationLink {
            RecommendationsView()
        } label: {
            HStack(spacing: 8) {
                RecommendationSourceBadge(source: .localRules)
                Text(verbatim: HomeLocalRecommendationsEntry.title)
                    .themedFont(.footnote)
                    .foregroundStyle(theme.colors.textSecondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .themedFont(.footnote, weight: .semibold)
                    .foregroundStyle(theme.colors.textSecondary)
                    .accessibilityHidden(true)
            }
            .frame(minHeight: ThemeMetrics.minimumHitSize)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("\(RecommendationSource.localRules.label)：\(HomeLocalRecommendationsEntry.title)"))
        .accessibilityHint(Text("打开“为你推荐”页"))
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            ShelfSectionHeader(title: "为你推荐")
            NavigationLink {
                RecommendationsView()
            } label: {
                Text("查看全部")
                    .themedFont(.subheadline, weight: .semibold)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(theme.colors.accent)
            .accessibilityLabel(Text("查看全部推荐"))
            .accessibilityHint(Text("打开“为你推荐”页"))
        }
    }

    @ViewBuilder
    private var content: some View {
        switch HomeRecommendationsContent(phase: model.applePhase) {
        case .loading:
            ProgressView()
                .frame(maxWidth: .infinity, minHeight: 120)
                .accessibilityLabel(Text("正在加载推荐"))
        case .empty:
            ShelfMessageView(systemImage: "sparkles", title: "暂时没有推荐", message: HomeRecommendationsContent.emptyMessage)
                .padding(.horizontal)
        case let .failed(reason):
            ShelfMessageView(systemImage: "exclamationmark.triangle", title: "推荐没有加载出来", message: reason) {
                Task { await model.retryApple() }
            }
            .padding(.horizontal)
        case let .shelf(shelf):
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    RecommendationSourceBadge(source: .appleMusic)
                    if let caption = HomeRecommendationsContent.shelfCaption(for: shelf) {
                        Text(verbatim: caption)
                            .themedFont(.footnote)
                            .foregroundStyle(theme.colors.textSecondary)
                            .lineLimit(1)
                    }
                }
                .padding(.horizontal)
                RecommendationCarousel {
                    ForEach(shelf.items) { item in
                        RecommendedItemCard(item: item)
                    }
                }
            }
        }
    }
}
