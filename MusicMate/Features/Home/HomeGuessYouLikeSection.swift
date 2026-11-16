import MusicMateCore
import SwiftUI

/// 首页“猜你喜欢”区块显示什么（纯数据，可单测）：前 `maxItems`（8）首；加载中；没有推荐时一句说明；读取失败（重试）。
nonisolated enum HomeGuessYouLikeContent: Equatable {
    case loading
    /// 已截到 `maxItems` 首。
    case entries([GuessYouLikeEntry])
    /// 没有推荐（资料库为空、信号太少等）：一句说明。
    case message(String)
    case failed(String)

    /// 首页最多显示几首（其余在“查看全部”的详情页里）。
    static let maxItems = 8

    init(phase: GuessYouLikePhase, maxItems: Int = Self.maxItems) {
        switch phase {
        case .idle, .loading:
            self = .loading
        case let .loaded(entries):
            let shown = Array(entries.prefix(max(1, maxItems)))
            self = shown.isEmpty ? .message(GuessYouLikeModel.unresolvedMessage) : .entries(shown)
        case let .unavailable(message):
            self = .message(message)
        case let .failed(reason):
            self = .failed(reason)
        }
    }

    /// 格子的第二行：“艺人 · 理由”（一行，放不下截断）。
    static func detailLine(for entry: GuessYouLikeEntry) -> String {
        "\(entry.track.artistName) · \(entry.reason)"
    }
}

/// 首页“猜你喜欢”区块（“继续播放”之后、“最近播放”之前）：标题 +“查看全部”（推入 `GuessYouLikeView`，在权限门外、始终可用，
/// 没有权限时由详情页自己说明）；内容包 `MusicAccessGate(.library, .embedded)`：前 8 首横向翻看（与“最近播放”同一组件
/// `HomeTrackCarousel`，每列 2 首，第二行“艺人 · 理由”），点一首从它开始播放这 8 首；没有推荐时一行说明。
/// 模型由首页持有（`model`，第一次加载时创建），首页下拉刷新一起刷新；信号或开关变化（`changeToken`）时重算。
struct HomeGuessYouLikeSection: View {
    @Binding var model: GuessYouLikeModel?
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.theme) private var theme

    /// 每列几首（首页纵向空间有限，比“最近播放”的 4 首少）。
    private static let rowsPerColumn = 2

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
                .padding(.horizontal)
            MusicAccessGate(requirement: .library, style: .embedded) {
                content
                    .task(id: GuessYouLikeTrigger(environment: environment)) {
                        let model = model ?? GuessYouLikeModel(environment: environment)
                        if self.model == nil { self.model = model }
                        await model.loadIfNeeded(repository: ObjectIdentifier(environment.repository))
                    }
            }
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            ShelfSectionHeader(title: "猜你喜欢")
            NavigationLink {
                GuessYouLikeView()
            } label: {
                Text("查看全部")
                    .themedFont(.subheadline, weight: .semibold)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(theme.colors.accent)
            .accessibilityLabel(Text("查看全部猜你喜欢"))
            .accessibilityHint(Text("打开“猜你喜欢”页"))
        }
    }

    @ViewBuilder
    private var content: some View {
        switch HomeGuessYouLikeContent(phase: model?.phase ?? .idle) {
        case .loading:
            ProgressView()
                .frame(maxWidth: .infinity, minHeight: 100)
                .accessibilityLabel(Text("正在生成猜你喜欢"))
        case let .message(message):
            note(message)
                .padding(.horizontal)
        case let .failed(reason):
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                note(reason)
                Button("重试") {
                    guard let model else { return }
                    let repository = ObjectIdentifier(environment.repository)
                    Task { await model.refresh(repository: repository) }
                }
                .themedFont(.subheadline, weight: .semibold)
                .frame(minWidth: 44, minHeight: 44)
                .accessibilityHint(Text("重新生成猜你喜欢"))
            }
            .padding(.horizontal)
        case let .entries(entries):
            HomeTrackCarousel(
                tracks: entries.map(\.track),
                rowsPerColumn: Self.rowsPerColumn,
                detail: { .text(HomeGuessYouLikeContent.detailLine(for: entries[$0])) },
                accessibilityValue: { entries[$0].reason }
            )
        }
    }

    private func note(_ text: String) -> some View {
        Text(verbatim: text)
            .themedFont(.footnote)
            .foregroundStyle(theme.colors.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
