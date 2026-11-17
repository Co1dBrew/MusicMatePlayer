import MusicMateCore
import SwiftUI

/// 设置 > 收听日志 > 查看记录（PRD FR-REC-01）：最近 365 天的收听记录，按本地日历日分组、新的在前，最多显示最近 500 条。
/// 每行：歌名、艺人 · 听了多久、开始时刻、结束方式。歌名经当前数据仓库尽力解析，解析不到显示“无法识别的歌曲”。
/// 只读（不提供单条删除）。不带 NavigationStack，由收听日志设置页推入；状态在 `ListeningLogListModel`。
struct ListeningLogListView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.theme) private var theme

    @State private var model: ListeningLogListModel?

    var body: some View {
        List {
            if let model, model.phase == .loaded {
                ForEach(model.content.sections) { section in
                    Section {
                        ForEach(section.rows) { row in
                            ListeningLogRowView(row: row)
                                .themedListRowBackground()
                        }
                    } header: {
                        dayHeader(section)
                    } footer: {
                        if section.id == model.content.sections.last?.id, let note = model.content.truncationNote {
                            Text(note)
                                .themedFont(.footnote)
                                .foregroundStyle(theme.colors.textSecondary)
                        }
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .themedBackground()
        .overlay { stateView }
        .navigationTitle(Text("收听记录"))
        .task {
            if model == nil {
                model = ListeningLogListModel(recorder: environment.listening, repository: environment.repository)
            }
            await model?.load()
        }
        .refreshable { await model?.load() }
    }

    /// 按天分组的标题；当天有带天气的记录时，右侧是主要天气情境的图标（PRD FR-WX-10），朗读为“日期，主要天气：雨天”。
    private func dayHeader(_ section: ListeningLogDaySection) -> some View {
        HStack(spacing: 6) {
            Text(section.title)
            if let scene = section.weatherScene {
                Image(systemName: scene.symbolName)
                    .foregroundStyle(theme.colors.textSecondary)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(section.headerAccessibilityLabel))
        .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder
    private var stateView: some View {
        switch model?.phase ?? .loading {
        case .loading:
            ProgressView {
                Text("正在读取记录…")
                    .themedFont(.footnote)
                    .foregroundStyle(theme.colors.textSecondary)
            }
        case .empty:
            VStack(spacing: 8) {
                Image(systemName: "list.bullet.rectangle")
                    .themedFont(.title2)
                    .foregroundStyle(theme.colors.textSecondary)
                    .accessibilityHidden(true)
                Text(ListeningLogText.emptyListTitle)
                    .themedFont(.headline)
                    .foregroundStyle(theme.colors.textPrimary)
                Text(ListeningLogText.emptyListDetail)
                    .themedFont(.footnote)
                    .foregroundStyle(theme.colors.textSecondary)
            }
            .multilineTextAlignment(.center)
            .padding()
            .accessibilityElement(children: .combine)
        case .loaded:
            EmptyView()
        }
    }
}

/// 一条收听记录。
private struct ListeningLogRowView: View {
    let row: ListeningLogRow
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(row.title)
                    .themedFont(.body)
                    .foregroundStyle(row.recognition == .recognized ? theme.colors.textPrimary : theme.colors.textSecondary)
                    .lineLimit(2)
                Text(row.detailText)
                    .themedFont(.footnote)
                    .foregroundStyle(theme.colors.textSecondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 4) {
                Text(row.timeText)
                    .themedFont(.subheadline)
                    .monospacedDigit()
                    .foregroundStyle(theme.colors.textSecondary)
                endReasonTag
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(row.accessibilityLabel))
    }

    private var endReasonTag: some View {
        let tint = row.endReason == .completed ? theme.colors.accent : theme.colors.textSecondary
        return Text(row.endReasonText)
            .themedFont(.caption, weight: .semibold)
            .foregroundStyle(tint)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(tint.opacity(0.14), in: Capsule())
    }
}
