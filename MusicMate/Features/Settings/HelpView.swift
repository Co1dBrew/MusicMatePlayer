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
            answer: String(localized: "打开“设置 > 外观 > 主题”，轻点一套主题查看预览，再轻点“应用”。想回到原来的样子，轻点“恢复默认主题”。外观模式（跟随系统 / 浅色 / 深色）在主题页或“设置 > 外观 > 外观模式”里切换。")
        ),
        HelpTopic(
            id: "import",
            question: String(localized: "怎样导入主题包？"),
            answer: String(localized: "主题包是 .mtheme 文件。在“设置 > 外观 > 主题”里轻点“导入主题包”选择文件，或在“文件”、隔空投送等 App 里用 MusicMate 打开它。导入完全离线，需要 Pro；导入的主题可以随时删除。")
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
            id: "recognition",
            question: String(localized: "听歌识曲为什么需要麦克风？识别不出来怎么办？"),
            answer: String(localized: "识曲要“听到”周围的音乐，所以需要麦克风；只在你轻点识曲按钮时使用，一次识别结束即停止。声音在设备上转成识别特征，由系统的 ShazamKit 交给 Shazam 匹配，MusicMate 不保存、不上传录音。识别不出来时，检查网络、靠近声源、避开说话声，让音乐多放几秒再试；提示没有麦克风权限时，在系统“设置 > 隐私与安全性 > 麦克风”里打开 MusicMate，识别面板里也有前往系统设置的入口。")
        ),
        HelpTopic(
            id: "picks",
            question: String(localized: "“猜你喜欢”和“每日推荐”是怎么来的？"),
            answer: String(localized: "两者都在本机计算，参考你的收藏和歌单、资料库里的播放次数和最近加入的内容，以及（开启时的）收听日志和搜索、识曲记录。轻点首页或“为你推荐”页的“猜你喜欢”会直接连续播放：下一首在播放中按你的喜好现场挑选（订阅 Apple Music 时也会从曲库补充），很快跳过的艺人这次会少推。每日推荐每首都附一句推荐理由，每天生成一次、约 30 首（只含能直接播放的歌），当天再打开还是这一份，第二天换新；一部分来自资料库，其余用你偏好的艺人和搜索词等去 Apple Music 曲库找歌（未订阅或没有网络时只从资料库挑）。想让推荐更准，在“设置 > 收听日志与隐私 > 收听日志”打开“记录收听日志”和“记录搜索与识曲记录”，多听、多收藏或把歌加入歌单。“推荐参考天气”打开时（在“设置 > 天气与通知”，可以随时关闭），取得天气后两者还会参考当前天气稍微调整；每次点开“猜你喜欢”，开头的歌都会尽量和前几次不同。")
        ),
        HelpTopic(
            id: "weatherLocation",
            question: String(localized: "怎样设置天气的城市，或改用当前位置？"),
            answer: String(localized: "在“设置 > 天气与通知 > 位置”里选择城市；想让天气跟着你所在的地方变，选“使用当前位置”，并按提示允许 MusicMate 在使用 App 期间使用位置。还没设置位置时，首页天气卡片上也有“选择城市”和“使用当前位置”。手选城市不需要定位权限；使用当前位置时只取粗略位置，每次取天气时定位一次，不在后台定位，没有定位权限时改用手选城市。之前拒绝过的话，到系统“设置 > 隐私与安全性 > 定位服务”里为 MusicMate 选择“使用 App 期间”。位置会经 Apple 的 WeatherKit 发给 Apple 天气服务以取得天气，详见“设置 > 关于 > 隐私说明”。")
        ),
        HelpTopic(
            id: "weatherCard",
            question: String(localized: "为什么首页没有天气卡片？"),
            answer: String(localized: "暂时取不到天气时（例如没有网络，或 Apple 天气服务暂时不可用），首页不显示天气卡片，取到天气后会自动出现；检查网络后回到首页稍等再看。还没设置位置时，卡片上不显示天气，只有“选择城市”和“使用当前位置”，选一个即可。选了“使用当前位置”却没有定位权限时会改用手选城市；还没选过城市的话，请先选一个，或在系统设置中允许 MusicMate 使用位置。")
        ),
        HelpTopic(
            id: "weatherReminderTiming",
            question: String(localized: "天气提醒为什么没有准时？"),
            answer: String(localized: "提醒在设备上按天气预报提前排好，靠系统的后台刷新和每次打开 App 时更新；后台刷新的时机由系统决定，预报也会变，所以提醒可能提前、推迟或不准确。另外，每天最多发你设定的条数（1 到 3 条，默认 2 条），免打扰时段（默认 22:00 到次日 8:00）内不发（早晨问候按你选的时间发），同一类 6 小时内不重复。想更及时，在系统“设置 > 通用 > 后台 App 刷新”里允许 MusicMate（低电量模式下系统会暂停后台刷新），并经常打开 App；完全收不到时，检查系统“设置 > 通知 > MusicMate”是否允许通知。MusicMate 不转发气象预警，天气提醒不能代替官方预警。")
        ),
        HelpTopic(
            id: "weatherOff",
            question: String(localized: "怎样关闭天气提醒或天气背景效果？"),
            answer: String(localized: "天气提醒在“设置 > 天气与通知”里逐类关闭，也可以在系统“设置 > 通知 > MusicMate”里关闭全部通知。天气背景效果在“设置 > 外观 > 天气背景效果”里关闭（默认是关的）。不想让推荐参考天气，在“设置 > 天气与通知”关闭“推荐参考天气”，推荐就和不参考天气时一样。")
        ),
        HelpTopic(
            id: "weatherWidget",
            question: String(localized: "怎样添加天气小组件？"),
            answer: String(localized: "主屏幕：在空白处长按，轻点左上角的“编辑”，选“添加小组件”，搜索 MusicMate，选择“天气与音乐”，有小、中两种尺寸。锁定屏幕：长按锁定屏幕，轻点“自定”，选择锁定屏幕后轻点小组件区域添加，有圆形、矩形两种。小组件自己不联网、不定位，显示的是 MusicMate 最近一次取得的天气，所以要先在“设置 > 天气与通知 > 位置”里设好位置；App 取得新的天气后，小组件会跟着更新。")
        ),
        HelpTopic(
            id: "widgetTemperature",
            question: String(localized: "为什么小尺寸和锁定屏幕的小组件不显示温度？"),
            answer: String(localized: "MusicMate 显示天气数据的地方都要附上 Apple 天气标识和法律说明链接。小尺寸和锁定屏幕的小组件放不下这些，所以只显示天气情境（如“雨天”），不显示温度等数值；中尺寸小组件显示温度，并附 Apple 天气标识和“法律说明”。想看温度，可以改用中尺寸小组件，或打开首页的天气卡片。")
        ),
        HelpTopic(
            id: "weatherSiri",
            question: String(localized: "怎样用 Siri、快捷指令或控制中心播放适合天气的歌？"),
            answer: String(localized: "Siri：说出带 App 名的完整短语，例如“用 MusicMate 播放适合现在天气的歌”“用 MusicMate 播放雨天的歌”，或者问“MusicMate 现在的天气适合听什么”；只说“播放适合现在天气的歌”时，Siri 不知道要交给 MusicMate。这些短语是中文的，需要把 Siri 的语言设为中文。快捷指令：在“快捷指令”App 里搜索 MusicMate，能找到“播放适合现在天气的歌”“播放某个情境”“现在的天气适合听什么”三个操作（不论用什么语言都能找到），可以放进自己的快捷指令或自动化。控制中心：打开控制中心，轻点左上角的“+”，选“添加控制”，搜索 MusicMate，添加“播放适合天气的歌”；轻点它会打开 MusicMate，按此刻的天气情境开始连续播放。还没有设置天气位置时，会提示你先在 MusicMate 里选择城市（首页天气卡片上就能选）。")
        ),
        HelpTopic(
            id: "weatherLiveActivity",
            question: String(localized: "情境播放时能在锁屏显示天气吗？"),
            answer: String(localized: "可以。在“设置 > 天气与通知”打开“情境播放时显示实时活动”（默认关闭），之后开始天气情境的连续播放（例如首页天气卡片上的“播放 · 雨天”），锁定屏幕和灵动岛就会显示情境名、温度和正在播放的歌，并附 Apple 天气标识和“法律说明”；灵动岛收起时只显示情境，不显示温度。“猜你喜欢”等其他播放不会显示。情境播放结束或关掉开关时自动消失；在锁定屏幕上划掉后，这一段情境播放里不再出现。看不到时，请在系统设置里允许 MusicMate 显示实时活动（“天气与通知”页也会提示）。歌名会出现在锁定屏幕上，与系统的“正在播放”相同；实时活动不上传任何数据。")
        ),
        HelpTopic(
            id: "weatherSceneCards",
            question: String(localized: "“雨天常听”这类卡片什么时候出现？"),
            answer: String(localized: "它在“为你推荐”页的“根据你的收听”里，标着“根据本地规则”，只用这台设备上的收听日志计算。打开“记录收听日志”后，当时有天气数据的每条记录会附上天气情境；某种天气下听得多、而且大多听完的歌和艺人攒够了，才会出现对应的卡片（如“雨天常听”），记录不够时不显示。开始记录天气之前的旧记录没有天气，不计在内。")
        ),
        HelpTopic(
            id: "dailyMixWeather",
            question: String(localized: "每日推荐页顶的天气说明是什么？"),
            answer: String(localized: "生成当天的每日推荐时，MusicMate 会参考当天的逐小时预报，定出今天的主要天气情境（如雨天），在页顶用一行字说明今天的天气和推荐的侧重，旁边附 Apple 天气标识。每日推荐每天只生成一次，之后天气变了也不会重新生成。还没有设置天气位置或取不到预报时，不显示这行说明。")
        ),
        HelpTopic(
            id: "weatherRecap",
            question: String(localized: "天气回顾是什么？为什么显示还差几天？"),
            answer: String(localized: "在首页点天气卡片的空白处进入“天气与音乐”页，轻点“天气回顾”，可以看到本月各种天气情境下有收听的天数和播放次数、最常听的歌与艺人，以及“最热的那天你在听……”这类亮点（最热、最冷按收听时的冷热程度比较）。回顾根据收听日志统计：需要打开“记录收听日志”，并在“设置 > 天气与通知 > 位置”里设好位置，收听记录才会附上天气。本月至少有 5 天的收听记录带天气才会出现回顾，不够时显示还差几天。开始记录天气之前的旧记录没有天气，不计在内。天气回顾只在这台设备上统计，不上传，也不做分享图。")
        ),
        HelpTopic(
            id: "smartRuleWeather",
            question: String(localized: "智能歌单的“收听时天气”条件怎么用？什么是“未知”？"),
            answer: String(localized: "智能歌单属于 Pro。在智能歌单的编辑页添加条件“收听时天气”，选一种天气情境和次数，例如“在雨天播放过不少于 3 次”，就能挑出你常在这种天气下听的歌。次数按收听日志统计：最近 365 天里，每条收听记录算一次，跳过的也算。开始记录天气之前的旧记录，以及当时没有天气数据的记录，不知道是什么天气：一首歌要算上这些记录才可能够次数时，会单独列为“未知”，注明“收听记录缺少天气”，不当作 0 次，也不算命中。这个条件需要打开“记录收听日志”，没开时不会命中任何歌，编辑页会提示你打开。同步到 Apple Music 时，和其他条件一样写入的是当时的结果，之后的收听不会自动改动已同步的歌单。")
        ),
        HelpTopic(
            id: "history",
            question: String(localized: "怎样查看或清除收听日志、搜索记录和识曲记录？"),
            answer: String(localized: "在“设置 > 收听日志与隐私 > 收听日志”：轻点“查看记录”按天查看收听日志；轻点“清除全部收听记录”“清除搜索记录”或“清除识曲记录”并确认即可删除，搜索页“最近搜索”旁的“清除”也能删除搜索记录。清除时会一并删除由这些记录生成的每日推荐，下次打开时重新生成。关闭记录开关只会停止记录，已有记录会保留。这些记录保存在本机，不随 iCloud 或电脑备份，删除 App 会一并删除本机的记录；打开“iCloud 同步”时它们还会同步到你自己的 iCloud，这时清除会在所有设备上生效，iCloud 中的数据可在“设置 > iCloud 同步”里删除。")
        ),
        HelpTopic(
            id: "iCloudSync",
            question: String(localized: "怎样在设备之间同步歌单和收听记录？"),
            answer: String(localized: "在每台设备的“设置 > iCloud 同步”里打开“iCloud 同步”（默认关闭），这些设备要登录同一个 Apple 账户并登录 iCloud。会同步的有：MusicMate 歌单（含快速收藏歌单的选择）、智能歌单规则及同步到 Apple Music 的记录、收听日志（含天气）、搜索与识曲记录、设置（个性化开关、天气位置与提醒、外观），以及“猜你喜欢”的记忆；后打开同步的设备会改用 iCloud 里已有的设置。不会同步的有：播放队列与进度、每日推荐（每台设备各自生成）、导入的主题包（只同步当前主题的名字，另一台没有这个主题时保持原主题）；Pro 购买请用“恢复购买”通过 App Store 恢复。两台设备上同一首歌对不上时，歌单里的这一条会保留，显示“不可播放”。没有登录 iCloud、iCloud 空间不足或受限时，开关不可用，页面会说明原因。")
        ),
        HelpTopic(
            id: "iCloudSyncOff",
            question: String(localized: "关闭 iCloud 同步会删除数据吗？"),
            answer: String(localized: "不会。关闭只停止同步，这台设备上的数据和 iCloud 中已有的数据都保留，之后再打开会接着同步。想删除 iCloud 里的数据，在“设置 > iCloud 同步”轻点“删除 iCloud 中的数据”：它会删除 MusicMate 存在 iCloud 里的全部数据，所有设备都会关闭同步，每台设备上的数据不受影响。另外，开着同步时清除收听日志、搜索记录或识曲记录，会在所有设备上一起清除。")
        ),
        HelpTopic(
            id: "iCloudSyncPrivacy",
            question: String(localized: "开发者能看到我同步的数据吗？"),
            answer: String(localized: "看不到。同步的数据存在你自己的 iCloud 私有数据库里（Apple 的 CloudKit），只有登录你的 Apple 账户的设备上的 MusicMate 能读取；开发者无法读取，MusicMate 也没有自己的服务器。这些数据占用你的 iCloud 空间。导出的诊断日志只记录同步的错误码和数量，不含同步的内容。")
        ),
        HelpTopic(
            id: "diagnostics",
            question: String(localized: "遇到问题怎么办？"),
            answer: String(localized: "在“设置 > 帮助 > 诊断信息”导出诊断日志，附在反馈里。诊断日志不含资料库内容和听歌记录。")
        ),
    ]
}
