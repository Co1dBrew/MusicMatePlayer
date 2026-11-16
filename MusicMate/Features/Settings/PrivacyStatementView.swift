import SwiftUI

/// 设置 > 关于 > 隐私说明：用平实的中文说明本 App 用到哪些数据、怎样处理。静态页面，不带 NavigationStack。
/// 页尾：`AppLinks.current.privacyPolicy`（Shared.xcconfig 的 `PRIVACY_POLICY_URL`）非空时是“查看完整隐私政策”链接，
/// 空时显示“正式隐私政策的网址待提供”。上架前填上，并与 App Store Connect 里填写的隐私政策网址一致。
struct PrivacyStatementView: View {
    @Environment(\.theme) private var theme

    var body: some View {
        List {
            Section {
                ForEach(PrivacyStatementItem.all) { item in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(item.title)
                            .themedFont(.headline)
                            .foregroundStyle(theme.colors.textPrimary)
                        Text(item.detail)
                            .themedFont(.subheadline)
                            .foregroundStyle(theme.colors.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.vertical, 4)
                    .accessibilityElement(children: .combine)
                    .themedListRowBackground()
                }
            } header: {
                Text("本 App 是在本机运行的音乐播放器。下面说明它会用到哪些数据，以及这些数据怎样处理。")
                    .themedFont(.subheadline)
                    .foregroundStyle(theme.colors.textSecondary)
                    .textCase(nil)
            } footer: {
                if let url = AppLinks.current.privacyPolicy {
                    Link(destination: url) {
                        Text("查看完整隐私政策")
                            .themedFont(.footnote, weight: .semibold)
                    }
                    .foregroundStyle(theme.colors.accent)
                    .accessibilityHint(Text("在浏览器中打开"))
                } else {
                    Text("正式隐私政策的网址待提供。")
                        .themedFont(.footnote)
                        .foregroundStyle(theme.colors.textSecondary)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .themedBackground()
        .navigationTitle(Text("隐私说明"))
    }
}

/// 隐私说明的一条。
nonisolated struct PrivacyStatementItem: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let detail: String

    static let all: [PrivacyStatementItem] = [
        PrivacyStatementItem(
            id: "access",
            title: String(localized: "会用到哪些数据"),
            detail: String(localized: "在你授权后，本 App 读取 Apple Music 曲库与你的媒体资料库（歌曲、专辑、艺人、歌单）以及播放信息（当前播放、播放队列、最近播放），只用于搜索、播放、浏览和整理资料库，以及“为你推荐”和自然语言选曲。")
        ),
        PrivacyStatementItem(
            id: "local",
            title: String(localized: "全部在本机处理"),
            detail: String(localized: "这些数据只在这台设备上处理，播放队列、偏好设置等也只保存在本机。本 App 不会上传你的资料库内容和听歌记录，也不会出售或提供给任何人。搜索与播放由系统的 MusicKit 向 Apple Music 发出请求，适用 Apple 的隐私政策。")
        ),
        PrivacyStatementItem(
            id: "ads",
            title: String(localized: "没有广告与第三方统计"),
            detail: String(localized: "本 App 不含广告，没有接入任何第三方统计、广告或追踪 SDK，也不会跨 App 或网站追踪你。")
        ),
        PrivacyStatementItem(
            id: "diagnostics",
            title: String(localized: "诊断日志"),
            detail: String(localized: "只有在你于“设置 > 帮助 > 诊断信息”中轻点“导出诊断日志”时才会生成，导出后由你决定发给谁。日志只记录 App 的运行情况（事件类型、状态与错误码），不含资料库内容和听歌记录。")
        ),
        PrivacyStatementItem(
            id: "listeningLog",
            title: String(localized: "收听日志"),
            detail: String(localized: "默认关闭；首次启动时会询问你是否开启，只有你同意或打开“记录收听日志”后才会记录。它只记录在本 App 内播放的歌曲（播放不足 2 秒的不记）：歌曲的资料库或 Apple Music 曲库 ID 与 ISRC、开始播放的时间、实际收听的时长和结束方式（播完、跳过、切歌或中断），不保存歌名等文字。收听日志只保存在本机，不进入 iCloud 或电脑备份，不会上传、同步或用于广告，只保留最近 365 天、最多 5 万条，用于“为你推荐”中“根据本地规则”的推荐，以及“猜你喜欢”和“每日推荐”；导出的诊断日志不含收听日志。你可以随时在“设置 > 收听日志与隐私 > 收听日志”中关闭或清除。")
        ),
        PrivacyStatementItem(
            id: "searchAndRecognitionHistory",
            title: String(localized: "搜索与识曲记录"),
            detail: String(localized: "默认关闭；首次启动时会询问你是否开启，也可以在“设置 > 收听日志与隐私 > 收听日志”中打开“记录搜索与识曲记录”。开启后，本 App 会在这台设备上记录你的搜索词、从搜索结果打开的内容和听歌识曲的结果（歌名、艺人、流派与曲库 ID），用于“猜你喜欢”和“每日推荐”。这些记录只保存在本机，不进入 iCloud 或电脑备份，不会上传或出售；关闭后不再记录，已有记录可以随时在同一页面清除。")
        ),
        PrivacyStatementItem(
            id: "recommendations",
            title: String(localized: "推荐与通知"),
            detail: String(localized: "“猜你喜欢”和“每日推荐”只在 App 里显示；MusicMate 不发送通知，也不申请通知权限。两者会用你偏好的艺人名、相似艺人和最近的搜索词向 Apple Music 曲库查询歌曲，“猜你喜欢”连续播放时还会用你偏好的流派名和这次播放过的歌的艺人名（都经 Apple 的 MusicKit，与你自己搜索相同）；收听日志、搜索记录和识曲记录本身不会离开这台设备。")
        ),
        PrivacyStatementItem(
            id: "naturalSelection",
            title: String(localized: "自然语言选曲"),
            detail: String(localized: "你输入的描述由设备上的 Apple 端上模型处理，不会上传，本 App 也不会保存或记录这段文字；只在支持的设备上显示该功能。")
        ),
        PrivacyStatementItem(
            id: "recognition",
            title: String(localized: "听歌识曲与麦克风"),
            detail: String(localized: "只有在你轻点“听歌识曲”按钮时才会使用麦克风，一次识别结束即停止。声音在设备上转成识别特征，由系统的 ShazamKit 交给 Apple 的 Shazam 服务匹配，适用 Apple 的隐私政策；本 App 不保存、不上传录音。识别出的歌只在你开启“搜索与识曲记录”后才记在本机（见“搜索与识曲记录”）。你可以随时在系统设置里关闭本 App 的麦克风权限。")
        ),
        PrivacyStatementItem(
            id: "localPlaylists",
            title: String(localized: "MusicMate 歌单与快速收藏"),
            detail: String(localized: "带“仅 MusicMate”角标的歌单和快速收藏只保存在本机，不会上传，也不会写入你的 Apple Music 资料库；只有你在歌单里选择“导入到 Apple Music…”并确认后，才会把里面的歌写进资料库的歌单。")
        ),
        PrivacyStatementItem(
            id: "themes",
            title: String(localized: "导入的主题"),
            detail: String(localized: "你导入的主题包只保存在本机，不会上传；可以随时在主题页删除。")
        ),
        PrivacyStatementItem(
            id: "purchase",
            title: String(localized: "购买"),
            detail: String(localized: "Pro 的购买与恢复由 App Store 处理，本 App 拿不到你的付款信息。")
        ),
    ]
}
