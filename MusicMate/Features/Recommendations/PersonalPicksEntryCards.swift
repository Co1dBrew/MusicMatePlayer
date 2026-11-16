import MusicMateCore
import SwiftUI

/// 首页（“继续播放”之后、“最近播放”之前）与“为你推荐”页最上方共用的两张卡片：
/// “猜你喜欢”（点按直接开播无限个性化流 `AppEnvironment.startGuessYouLikeStream()`，开播中显示小进度、不重复开播；
/// 取不到歌时由播放器提示）与“每日推荐”（推入 `DailyRecommendationsView`）。
/// 宽度够时并排（等高），不够（窄屏配大字号）时上下排：`ViewThatFits` 按随 Dynamic Type 缩放的理想卡片宽度判断，不按机型。
///
/// “每日推荐”的副标题只读缓存（`DailyRecommendationsCache`，不为卡片生成）：已有今天的推荐时“今天 N 首 · 每天更新”，
/// 否则“每天更新 30 首”（`DailyRecommendationsPresentation.cardSubtitle`）。卡片出现时（含从每日推荐页返回）与系统日期变化时重读。
struct PersonalPicksEntryCards: View {
    @Environment(AppEnvironment.self) private var environment
    /// 缓存里今天那份推荐的首数；没有为 nil。
    @State private var dailyTodayCount: Int?
    /// “猜你喜欢”开播状态（开播中防连点）。
    @State private var guessStarter = GuessYouLikeStarter()
    /// 并排时每张卡的理想宽度（随字号放大；两张加间距放不下就上下排）。
    @ScaledMetric(relativeTo: .body) private var idealCardWidth: CGFloat = 150

    var body: some View {
        ViewThatFits(in: .horizontal) {
            // 等高：HStack 固定为最高那张的理想高度，两张卡再撑满它。
            HStack(alignment: .top, spacing: 12) {
                guessYouLikeCard
                    .frame(idealWidth: idealCardWidth, maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                dailyCard
                    .frame(idealWidth: idealCardWidth, maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
            .fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 12) {
                guessYouLikeCard
                dailyCard
            }
        }
        .padding(.horizontal)
        .onAppear(perform: readDailyTodayCount)
        .onSignificantTimeChange(perform: readDailyTodayCount)
    }

    private var guessYouLikeCard: some View {
        PersonalPicksPlayCard(
            title: "猜你喜欢",
            subtitle: PersonalPicksText.guessYouLikeSubtitle,
            systemImage: "heart.text.square",
            hint: "连续播放根据你的喜好挑选的歌曲",
            isStarting: guessStarter.isStarting
        ) {
            let environment = environment
            guessStarter.start { environment.startGuessYouLikeStream() }
        }
    }

    private var dailyCard: some View {
        PersonalPicksEntryCard(
            title: "每日推荐",
            subtitle: DailyRecommendationsPresentation.cardSubtitle(todayCount: dailyTodayCount),
            systemImage: "calendar",
            hint: "打开“每日推荐”页"
        ) {
            DailyRecommendationsView()
        }
    }

    /// 只读一次缓存文件（不生成、不发请求）。
    private func readDailyTodayCount() {
        let cache = environment.store.load(DailyRecommendationsCache.self, forKey: .dailyRecommendations)
        let day = DailyRecommendationsModel.dayKey(for: .now, currentCalendar: .autoupdatingCurrent)
        dailyTodayCount = DailyRecommendationsPresentation.todayCount(in: cache, day: day)
    }
}

nonisolated enum PersonalPicksText {
    static var guessYouLikeSubtitle: String { String(localized: "根据你的喜好连续播放") }
}

/// “猜你喜欢”卡片的开播状态：开播中再点不重复开播（开播入口由调用方传入，测试可注入）。
@Observable
final class GuessYouLikeStarter {
    /// 开播中（卡片显示小进度并禁用）。
    private(set) var isStarting = false

    /// 开播；开播中再点直接忽略、返回 nil。返回的 Task 在开播完成（`startStream` 返回的 Task 结束）后结束。
    @discardableResult
    func start(_ startStream: () -> Task<Void, Never>) -> Task<Void, Never>? {
        guard !isStarting else { return nil }
        isStarting = true
        let stream = startStream()
        return Task {
            await stream.value
            isStarting = false
        }
    }
}

/// 一张入口卡片：图标、标题、副标题、箭头（`.themedCard()`），点按推入 `destination`。
struct PersonalPicksEntryCard<Destination: View>: View {
    let title: LocalizedStringKey
    /// 已本地化的副标题（每日推荐的随缓存变化）。
    let subtitle: String
    let systemImage: String
    let hint: LocalizedStringKey
    @ViewBuilder let destination: () -> Destination

    var body: some View {
        NavigationLink {
            destination()
        } label: {
            PersonalPicksCardLabel(title: title, subtitle: subtitle, systemImage: systemImage, indicator: .chevron)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityHint(Text(hint))
    }
}

/// 点按直接执行 `action`（开播）的卡片：外观同 `PersonalPicksEntryCard`，右上角是播放图标；`isStarting` 时换成小进度并禁用。
struct PersonalPicksPlayCard: View {
    let title: LocalizedStringKey
    let subtitle: String
    let systemImage: String
    let hint: LocalizedStringKey
    var isStarting = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            PersonalPicksCardLabel(
                title: title, subtitle: subtitle, systemImage: systemImage, indicator: isStarting ? .progress : .play
            )
        }
        .buttonStyle(.plain)
        .disabled(isStarting)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint(Text(hint))
    }
}

/// 卡片的外观：左上图标、右上指示（箭头 / 播放 / 小进度）、标题、副标题。
private struct PersonalPicksCardLabel: View {
    enum Indicator {
        case chevron
        case play
        case progress
    }

    let title: LocalizedStringKey
    let subtitle: String
    let systemImage: String
    let indicator: Indicator
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: systemImage)
                    .themedFont(.title3, weight: .semibold)
                    .foregroundStyle(theme.colors.accent)
                    .accessibilityHidden(true)
                Spacer(minLength: 8)
                switch indicator {
                case .chevron:
                    Image(systemName: "chevron.right")
                        .themedFont(.footnote, weight: .semibold)
                        .foregroundStyle(theme.colors.textSecondary)
                        .accessibilityHidden(true)
                case .play:
                    Image(systemName: "play.fill")
                        .themedFont(.footnote, weight: .semibold)
                        .foregroundStyle(theme.colors.accent)
                        .accessibilityHidden(true)
                case .progress:
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel(Text("正在开始播放"))
                }
            }
            Text(title)
                .themedFont(.headline)
                .foregroundStyle(theme.colors.textPrimary)
            Text(verbatim: subtitle)
                .themedFont(.footnote)
                .foregroundStyle(theme.colors.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .themedCard()
        .contentShape(Rectangle())
    }
}
