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
            detail: String(localized: "这些数据只在这台设备上处理，播放队列、偏好设置等也保存在本机；只有你打开“iCloud 同步”后，歌单、记录和部分设置才会另存一份到你自己的 iCloud（见“iCloud 同步”）。本 App 没有服务器，不会把你的资料库内容和听歌记录上传给我们，也不会出售或提供给任何人。搜索与播放由系统的 MusicKit 向 Apple Music 发出请求，适用 Apple 的隐私政策。")
        ),
        PrivacyStatementItem(
            id: "ads",
            title: String(localized: "没有广告与第三方统计"),
            detail: String(localized: "本 App 不含广告，没有接入任何第三方统计、广告或追踪 SDK，也不会跨 App 或网站追踪你。")
        ),
        PrivacyStatementItem(
            id: "diagnostics",
            title: String(localized: "诊断日志"),
            detail: String(localized: "只有在你于“设置 > 帮助 > 诊断信息”中轻点“导出诊断日志”时才会生成，导出后由你决定发给谁。日志只记录 App 的运行情况（事件类型、状态与错误码），不含资料库内容、听歌记录和位置（坐标与城市名）。")
        ),
        PrivacyStatementItem(
            id: "listeningLog",
            title: String(localized: "收听日志"),
            detail: String(localized: "默认关闭；首次启动时会询问你是否开启，只有你同意或打开“记录收听日志”后才会记录。它只记录在本 App 内播放的歌曲（播放不足 2 秒的不记）：歌曲的资料库或 Apple Music 曲库 ID 与 ISRC、开始播放的时间、实际收听的时长和结束方式（播完、跳过、切歌或中断），不保存歌名等文字。有天气数据时，每条记录还附带当时的天气情境（如雨天）、白天或夜晚、冷热程度，不记录位置坐标或城市名。收听日志保存在本机，不进入 iCloud 或电脑备份，不会上传给我们或用于广告（只有你打开“iCloud 同步”后，才会连同天气字段同步到你自己的 iCloud，见“iCloud 同步”），只保留最近 365 天、最多 5 万条，用于“为你推荐”中“根据本地规则”的推荐，以及“猜你喜欢”和“每日推荐”；导出的诊断日志不含收听日志。天气回顾和智能歌单的“收听时天气”条件也只在本机读取收听日志来统计；智能歌单同步到 Apple Music 时，写入的只是命中的歌曲，不包括收听记录。你可以随时在“设置 > 收听日志与隐私 > 收听日志”中关闭或清除；开着 iCloud 同步时，清除对所有设备生效。")
        ),
        PrivacyStatementItem(
            id: "searchAndRecognitionHistory",
            title: String(localized: "搜索与识曲记录"),
            detail: String(localized: "默认关闭；首次启动时会询问你是否开启，也可以在“设置 > 收听日志与隐私 > 收听日志”中打开“记录搜索与识曲记录”。开启后，本 App 会在这台设备上记录你的搜索词、从搜索结果打开的内容和听歌识曲的结果（歌名、艺人、流派与曲库 ID），用于“猜你喜欢”和“每日推荐”。这些记录保存在本机，不进入 iCloud 或电脑备份，不会上传给我们或出售（只有你打开“iCloud 同步”后，才会同步到你自己的 iCloud）；关闭后不再记录，已有记录可以随时在同一页面清除，开着 iCloud 同步时清除对所有设备生效。")
        ),
        PrivacyStatementItem(
            id: "recommendations",
            title: String(localized: "推荐与通知"),
            detail: String(localized: "“猜你喜欢”和“每日推荐”在本机计算，只在 App 里显示；推荐本身不发通知、不申请通知权限，通知只有你自己打开的天气提醒（见“天气提醒”）。两者会用你偏好的艺人名、相似艺人和最近的搜索词向 Apple Music 曲库查询歌曲，“猜你喜欢”连续播放时还会用你偏好的流派名和这次播放过的歌的艺人名；“推荐参考天气”打开时（可在“设置 > 天气与通知”里关闭），还会参考当前天气稍微调整，并多用一个天气搜索词，如“雨天”（都经 Apple 的 MusicKit，与你自己搜索相同）。收听日志、搜索记录和识曲记录本身不会发给 Apple Music 或我们（打开“iCloud 同步”时只同步到你自己的 iCloud）。为了每次点开都不一样，“猜你喜欢”会在本机记下最近几次开头的歌和已经放过的歌（最多 200 首），不论是否开启收听日志都会记；这份记录不进入 iCloud 或电脑备份（打开“iCloud 同步”时会同步到你自己的 iCloud），清除收听日志时一并清除。")
        ),
        PrivacyStatementItem(
            id: "weatherAndLocation",
            title: String(localized: "天气与位置"),
            detail: String(localized: "首页天气、推荐参考天气和天气提醒要用到位置。在“设置 > 天气与通知 > 位置”里可以手选城市（默认，不需要定位权限），也可以使用当前位置：只申请“使用 App 期间”的定位权限、只取粗略位置，每次取天气时定位一次，不在后台持续定位；不允许定位时改用手选城市。为了取得天气，城市的坐标或粗略位置会经 Apple 的 WeatherKit 发给 Apple 天气服务，适用 Apple 的隐私政策；收听数据不会随之发送，位置也不用于追踪。本 App 没有服务器，我们接触不到你的位置。位置保存在本机：手选的城市，以及最近一次在 App 里取得的粗略位置（供后台更新天气提醒，不进入 iCloud 或电脑备份，改位置时删除）；天气结果也只缓存在本机，不进入备份。打开“iCloud 同步”时，天气位置的设置会同步到你自己的 iCloud（见“iCloud 同步”）。App 里显示天气的地方都附有 Apple 天气标识和法律说明链接。")
        ),
        PrivacyStatementItem(
            id: "weatherReminders",
            title: String(localized: "天气提醒"),
            detail: String(localized: "天气提醒是本地通知，降水、天气变化、日落和早晨问候四类默认全部关闭。打开任一类时，App 会先说明会发哪些提醒、每天最多几条，你确认后才请求系统通知权限。提醒在这台设备上按天气预报提前排好，借助系统后台刷新和每次打开 App 时更新，可能提前、推迟或不准确；每天最多 2 条（可改为 1 到 3 条），默认 22:00 到次日 8:00 不发（早晨问候按你选的时间发），同一类 6 小时内不重复。本 App 不做服务器推送，也不转发气象预警。你可以随时在“设置 > 天气与通知”里关闭，或在系统设置里关闭本 App 的通知。")
        ),
        PrivacyStatementItem(
            id: "widgetsAndSiri",
            title: String(localized: "小组件、控制中心与 Siri"),
            detail: String(localized: "主屏幕和锁定屏幕上的“天气与音乐”小组件、控制中心的“播放适合天气的歌”按钮，以及 Siri 和“快捷指令”里的天气操作，用的天气与 App 内相同（见“天气与位置”）。为了让小组件显示天气，本 App 会把一份天气摘要（天气情境、天气类别、温度、白天或夜晚，以及 Apple 天气法律说明的链接）连同缩小的天气插图和 Apple 天气标识图，写进本 App 与小组件共用的存储空间，只保存在这台设备上，不含位置坐标或城市名；小组件只读取这些文件，自己不联网、不定位。中尺寸小组件显示温度，并附 Apple 天气标识和“法律说明”；小尺寸和锁定屏幕小组件只显示天气情境。你对 Siri 说的话由系统处理，本 App 只收到你选的操作和情境，日志里只记录操作名称和结果代码。在“设置 > 天气与通知”打开“情境播放时显示实时活动”（默认关闭）后，天气情境连续播放时锁定屏幕和灵动岛会显示情境名、温度和正在播放的歌，因此歌名会出现在锁定屏幕上（与系统的“正在播放”相同）；实时活动不上传任何数据。你可以随时移除小组件和控制中心按钮。")
        ),
        PrivacyStatementItem(
            id: "naturalSelection",
            title: String(localized: "自然语言选曲"),
            detail: String(localized: "你输入的描述由设备上的 Apple 端上模型处理，不会上传，本 App 也不会保存或记录这段文字；只在支持的设备上显示该功能。描述里提到天气时（如“现在的天气”“下雨天”），本 App 会把当前的天气情境、冷热程度和白天或夜晚一并交给这个端上模型作为参考，同样只在设备上处理；说到“现在的天气”而还没有设置天气位置时，会提示你先去设置。")
        ),
        PrivacyStatementItem(
            id: "recognition",
            title: String(localized: "听歌识曲与麦克风"),
            detail: String(localized: "只有在你轻点“听歌识曲”按钮时才会使用麦克风，一次识别结束即停止。声音在设备上转成识别特征，由系统的 ShazamKit 交给 Apple 的 Shazam 服务匹配，适用 Apple 的隐私政策；本 App 不保存、不上传录音。识别出的歌只在你开启“搜索与识曲记录”后才记在本机（见“搜索与识曲记录”）。你可以随时在系统设置里关闭本 App 的麦克风权限。")
        ),
        PrivacyStatementItem(
            id: "localPlaylists",
            title: String(localized: "MusicMate 歌单与快速收藏"),
            detail: String(localized: "带“仅 MusicMate”角标的歌单和快速收藏保存在本机，不会上传给我们，也不会写入你的 Apple Music 资料库（打开“iCloud 同步”后会同步到你自己的 iCloud，见“iCloud 同步”）；只有你在歌单里选择“导入到 Apple Music…”并确认后，才会把里面的歌写进资料库的歌单。")
        ),
        PrivacyStatementItem(
            id: "themes",
            title: String(localized: "导入的主题"),
            detail: String(localized: "你导入的主题包只保存在本机，不会上传，也不通过 iCloud 同步（打开“iCloud 同步”时只同步当前主题的名字）；可以随时在主题页删除。")
        ),
        PrivacyStatementItem(
            id: "iCloudSync",
            title: String(localized: "iCloud 同步"),
            detail: String(localized: "默认关闭；在“设置 > iCloud 同步”里打开，打开前会先说明。打开后，本 App 用 Apple 的 CloudKit 把以下数据存进你自己的 iCloud 私有数据库，在登录同一 Apple 账户的设备之间同步：MusicMate 歌单（含快速收藏歌单的选择）、智能歌单规则及同步到 Apple Music 的记录、收听日志（含天气）、搜索与识曲记录、设置（个性化开关、天气位置与提醒、外观），以及“猜你喜欢”的记忆。播放队列与进度、每日推荐（每台设备各自生成）、导入的主题包（只同步当前主题的名字）不同步，Pro 购买通过 App Store 恢复。这些数据占用你的 iCloud 空间，开发者无法读取，本 App 也没有自己的服务器；其他设备上的改动由 Apple 的静默推送告知本 App，不会显示通知；诊断日志只记录同步的错误码和数量，不含同步的内容。关闭只停止同步，本机数据和 iCloud 中已有的数据都保留；在同一页面轻点“删除 iCloud 中的数据”，会删除 MusicMate 存在 iCloud 里的全部数据，所有设备随之关闭同步，本机数据不受影响。开着同步时清除收听日志、搜索记录或识曲记录，会在所有设备上生效。")
        ),
        PrivacyStatementItem(
            id: "purchase",
            title: String(localized: "购买"),
            detail: String(localized: "Pro 的购买与恢复由 App Store 处理，本 App 拿不到你的付款信息。")
        ),
    ]
}
