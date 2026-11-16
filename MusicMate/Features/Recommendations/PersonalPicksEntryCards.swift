import MusicMateCore
import SwiftUI

/// “为你推荐”页最上方的两张入口卡片：“猜你喜欢”（推入 `GuessYouLikeView`）与“每日推荐”（推入 `DailyRecommendationsView`）。
/// 宽度够时并排（等高），不够（窄屏配大字号）时上下排：`ViewThatFits` 按随 Dynamic Type 缩放的理想卡片宽度判断，不按机型。
///
/// “每日推荐”的副标题只读缓存（`DailyRecommendationsCache`，不为卡片生成）：已有今天的推荐时“今天 N 首 · 每天更新”，
/// 否则“每天更新 30 首”（`DailyRecommendationsPresentation.cardSubtitle`）。卡片出现时（含从每日推荐页返回）与系统日期变化时重读。
struct PersonalPicksEntryCards: View {
    @Environment(AppEnvironment.self) private var environment
    /// 缓存里今天那份推荐的首数；没有为 nil。
    @State private var dailyTodayCount: Int?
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
        PersonalPicksEntryCard(
            title: "猜你喜欢",
            subtitle: String(localized: "根据你的收听、收藏、歌单、搜索与识曲"),
            systemImage: "heart.text.square",
            hint: "打开“猜你喜欢”页"
        ) {
            GuessYouLikeView()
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

/// 一张入口卡片：图标、标题、副标题、箭头（`.themedCard()`），点按推入 `destination`。
struct PersonalPicksEntryCard<Destination: View>: View {
    let title: LocalizedStringKey
    /// 已本地化的副标题（每日推荐的随缓存变化）。
    let subtitle: String
    let systemImage: String
    let hint: LocalizedStringKey
    @ViewBuilder let destination: () -> Destination
    @Environment(\.theme) private var theme

    var body: some View {
        NavigationLink {
            destination()
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Image(systemName: systemImage)
                        .themedFont(.title3, weight: .semibold)
                        .foregroundStyle(theme.colors.accent)
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right")
                        .themedFont(.footnote, weight: .semibold)
                        .foregroundStyle(theme.colors.textSecondary)
                }
                .accessibilityHidden(true)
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
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityHint(Text(hint))
    }
}
