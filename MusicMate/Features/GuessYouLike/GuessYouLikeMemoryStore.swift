import Foundation
import MusicMateCore

/// “猜你喜欢”的跨会话记忆在本机的存取（PRD FR-REC-05 第 4 条）：Core `PersonalStreamMemory`（最近 5 次会话的第一首、
/// 最近 3 次会话交出过的歌）存在 `StoreKey.guessYouLikeMemory`（`JSONFileStore`）。
///
/// - 读：每次开始“猜你喜欢”会话时（`GuessYouLikeStreamProvider` 建会话前）读一次；没有、读不出或文件损坏（由 `JSONFileStore`
///   隔离）都按空记忆处理。
/// - 写：每交出一首，提供者把本次实际交出的歌并入建会话时读到的记忆后整份保存。功能状态（与每日推荐的缓存同类）：写入时排除备份，
///   不受“记录收听日志”“记录搜索与识曲记录”开关影响。
/// - 清：清除收听日志成功后由 `ListeningRecorder.clearAll()` 调 `discard(in:log:)`；清除搜索 / 识曲记录不清它。
/// - 日志只记错误码。
struct GuessYouLikeMemoryStore {
    let store: JSONFileStore
    let log: AppLog?

    /// 存着的记忆；没有或读不出时为空记忆。
    func load() -> PersonalStreamMemory {
        store.load(PersonalStreamMemory.self, forKey: .guessYouLikeMemory) ?? PersonalStreamMemory()
    }

    /// 记忆文件是否存在（提供者据此发现会话中途记忆被清除）。
    var isStored: Bool { store.exists(forKey: .guessYouLikeMemory) }

    /// 整份保存（排除备份）；失败只记错误码，返回 false。
    @discardableResult
    func save(_ memory: PersonalStreamMemory) -> Bool {
        do {
            try store.save(memory, forKey: .guessYouLikeMemory, excludedFromBackup: true)
            return true
        } catch {
            log?.error(.store, "guessYouLikeMemory save failed: \(AppLog.code(of: error))")
            return false
        }
    }

    /// 删除记忆（清除收听日志时调用）。删除失败只记日志，不影响清除记录本身的结果。
    static func discard(in store: JSONFileStore, log: AppLog) {
        do {
            try store.remove(forKey: .guessYouLikeMemory)
        } catch {
            log.error(.store, "guessYouLikeMemory discard failed: \(AppLog.code(of: error))")
        }
    }
}

extension StoreKey {
    /// “猜你喜欢”的跨会话记忆（`PersonalStreamMemory`，见 `GuessYouLikeMemoryStore`）。
    nonisolated static let guessYouLikeMemory = StoreKey(rawValue: "guessYouLikeMemory")
}
