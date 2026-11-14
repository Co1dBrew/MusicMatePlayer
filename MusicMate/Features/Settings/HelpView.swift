import SwiftUI

/// 设置 > 帮助 > 使用帮助：简短的常见问题（完整说明见 docs/themes/user-guide.md）。不带 NavigationStack。
struct HelpView: View {
    @Environment(\.theme) private var theme

    var body: some View {
        List {
            ForEach(HelpTopic.all) { topic in
                VStack(alignment: .leading, spacing: 6) {
                    Text(topic.question)
                        .themedFont(.headline)
                        .foregroundStyle(theme.colors.textPrimary)
                    Text(topic.answer)
                        .themedFont(.subheadline)
                        .foregroundStyle(theme.colors.textSecondary)
                }
                .padding(.vertical, 4)
                .accessibilityElement(children: .combine)
                .themedListRowBackground()
            }
        }
        .scrollContentBackground(.hidden)
        .themedBackground()
        .navigationTitle(Text("使用帮助"))
    }
}

/// 一条常见问题。
nonisolated struct HelpTopic: Identifiable, Hashable, Sendable {
    let id: String
    let question: String
    let answer: String

    static let all: [HelpTopic] = [
        HelpTopic(
            id: "switch",
            question: String(localized: "怎样切换主题？"),
            answer: String(localized: "打开“主题”标签，轻点一套主题查看预览，再轻点“应用”。想回到原来的样子，轻点“恢复默认主题”。外观模式（跟随系统 / 浅色 / 深色）在主题页或“设置 > 外观”里切换。")
        ),
        HelpTopic(
            id: "import",
            question: String(localized: "怎样导入主题包？"),
            answer: String(localized: "主题包是 .mtheme 文件。在主题页轻点“导入主题包”选择文件，或在“文件”、隔空投送等 App 里用 MusicMate 打开它。导入完全离线，需要 Pro；导入的主题可以随时删除。")
        ),
        HelpTopic(
            id: "contrast",
            question: String(localized: "提示“对比度不足，已改用默认值”是什么意思？"),
            answer: String(localized: "主题里某个颜色和背景太接近、不容易看清时，App 会自动换成清晰可读的默认颜色，主题的其余部分照常生效。主题详情的“可读性提示”会列出被替换的颜色。")
        ),
        HelpTopic(
            id: "icon",
            question: String(localized: "App 图标会跟着主题变吗？"),
            answer: String(localized: "在“设置 > 外观 > App 图标”打开“图标跟随主题”后，应用主题时如果主题建议了 App 内置的图标就会自动换上，否则保持当前图标。每次更换系统都可能弹出提示。")
        ),
        HelpTopic(
            id: "pro",
            question: String(localized: "Pro 包含什么？"),
            answer: String(localized: "Pro 是一次购买、永久解锁：导入主题包、Pro 主题“黑胶”“纸本”“霓虹”，以及备用 App 图标 Noir、Vinyl、Neon。换了设备或重装后，在“设置 > Pro”轻点“恢复购买”。")
        ),
        HelpTopic(
            id: "free",
            question: String(localized: "播放要付费吗？"),
            answer: String(localized: "不用。播放、搜索和资料库浏览永久免费、没有广告，不受 Pro 影响。收听曲库里的歌曲需要 Apple Music 订阅。")
        ),
        HelpTopic(
            id: "diagnostics",
            question: String(localized: "遇到问题怎么办？"),
            answer: String(localized: "在“设置 > 帮助 > 诊断信息”导出诊断日志，附在反馈里。诊断日志不含资料库内容和听歌记录。")
        ),
    ]
}
