import Foundation
import MusicMateCore
import Observation

/// 收听日志设置页的状态（`ListeningLogSettingsView`，可单测）：开关、一次性邀请、记录条数与清除。
/// 开关与读取 / 清除都经 `ListeningRecorder`（`env.listening`），邀请经 `ListeningLogInvite`。
@MainActor
@Observable
final class ListeningLogSettingsModel {
    /// 保留期限内的记录条数；nil = 还没统计完。
    private(set) var eventCount: Int?
    /// 正在清除。
    private(set) var isClearing = false
    /// 最近一次清除失败的错误码；再次清除成功时清空。
    private(set) var clearFailureCode: String?

    @ObservationIgnored private let recorder: ListeningRecorder
    @ObservationIgnored private let invite: ListeningLogInvite

    init(recorder: ListeningRecorder, store: JSONFileStore, log: AppLog) {
        self.recorder = recorder
        invite = ListeningLogInvite(recorder: recorder, store: store, log: log)
    }

    /// “记录收听日志”开关的状态。
    var isEnabled: Bool { recorder.isEnabled }
    /// 日志目录是否可用；不可用时开关禁用并说明“收听日志暂不可用”。
    var isAvailable: Bool { recorder.isAvailable }
    /// 页顶是否显示邀请卡（见 `ListeningLogInvite.isVisible`）。
    var showsInvite: Bool { invite.isVisible }
    /// 有记录时才能“查看记录”与“清除全部收听记录”。
    var hasRecords: Bool { (eventCount ?? 0) > 0 }
    /// “共 N 条记录” / “还没有记录” / 统计中。
    var countText: String { ListeningLogText.count(eventCount) }

    /// 拨开关：经 recorder 写偏好（关闭只停止记录，不删已有记录），同时记为已邀请（只邀请一次）。日志不可用时忽略。
    func setEnabled(_ enabled: Bool) {
        guard isAvailable else { return }
        recorder.setEnabled(enabled)
        invite.markHandled()
    }

    /// 邀请卡“开启”。
    func acceptInvite() {
        invite.accept()
    }

    /// 邀请卡“暂不”。
    func declineInvite() {
        invite.decline()
    }

    /// 重新统计条数（进入页面、清除之后）。
    func refreshCount() async {
        eventCount = await recorder.eventCount()
    }

    /// 清除全部收听记录（用户确认后调用；同时丢弃进行中的会话，开关不变），完成后刷新条数。
    /// 失败时 `clearFailureCode` 给出错误码。返回是否成功。
    @discardableResult
    func clearAll() async -> Bool {
        guard !isClearing else { return false }
        isClearing = true
        let succeeded: Bool
        do {
            try await recorder.clearAll()
            clearFailureCode = nil
            succeeded = true
        } catch {
            clearFailureCode = recorder.lastErrorCode ?? AppLog.code(of: error)
            succeeded = false
        }
        await refreshCount()
        isClearing = false
        return succeeded
    }
}

/// 收听日志页面的一条说明。
nonisolated struct ListeningLogFact: Identifiable, Hashable, Sendable {
    let id: String
    let systemImage: String
    let title: String
    let detail: String
}

/// 收听日志相关的界面文案（与隐私政策第 7 节、隐私说明页“收听日志”一致）。
nonisolated enum ListeningLogText {
    /// 设置页“收听日志”行尾的状态。
    static func status(isEnabled: Bool) -> String {
        isEnabled ? String(localized: "已开启") : String(localized: "已关闭")
    }

    /// 记录条数；nil = 还没统计完。
    static func count(_ count: Int?) -> String {
        guard let count else { return String(localized: "正在统计…") }
        return count == 0 ? String(localized: "还没有记录") : String(localized: "共 \(count) 条记录")
    }

    static func clearFailure(code: String) -> String {
        String(localized: "清除失败（错误码：\(code)），请稍后再试。")
    }

    /// 说明区：记录什么、存本机（开启 iCloud 同步时同步）、用途、保留期限、关闭与清除。期限与上限对应 `ListeningLogStore` 的默认值（单测核对）。
    static let facts: [ListeningLogFact] = [
        ListeningLogFact(
            id: "content",
            systemImage: "music.note.list",
            title: String(localized: "记录哪些内容"),
            detail: String(localized: "只记录在本 App 内播放的歌曲，不包括其他 App 或其他设备上的收听，播放不足 2 秒的也不记录。每条记录包括：歌曲的资料库或 Apple Music 曲库 ID 与 ISRC、开始播放的时间、实际收听的时长，以及结束方式（播完、跳过、切歌或中断），不保存歌名等文字。")
        ),
        ListeningLogFact(
            id: "local",
            systemImage: "lock.shield",
            title: String(localized: "保存在本机"),
            detail: String(localized: "收听日志不会进入 iCloud 或电脑备份，不会上传给开发者，也不会用于广告；只有打开“设置 > iCloud 同步”后，才会同步到你自己的 iCloud，在登录同一 Apple 账户的设备之间同步。导出的诊断日志不含收听日志。")
        ),
        ListeningLogFact(
            id: "purpose",
            systemImage: "sparkles",
            title: String(localized: "用途"),
            detail: String(localized: "用于在本机按规则生成推荐并说明推荐理由（“为你推荐”中“根据本地规则”的内容）。")
        ),
        ListeningLogFact(
            id: "retention",
            systemImage: "calendar",
            title: String(localized: "保留期限"),
            detail: String(localized: "只保留最近 365 天、最多 5 万条记录，超出时自动删除最早的记录。")
        ),
        ListeningLogFact(
            id: "control",
            systemImage: "hand.raised",
            title: String(localized: "关闭与清除"),
            detail: String(localized: "关闭“记录收听日志”只会停止记录，已有记录仍保留在本机，直到你轻点“清除全部收听记录”并确认。删除本 App 会删除本机的全部收听记录；开着 iCloud 同步时，清除对所有设备生效，iCloud 中的数据可在“设置 > iCloud 同步”里删除。")
        ),
    ]
}
