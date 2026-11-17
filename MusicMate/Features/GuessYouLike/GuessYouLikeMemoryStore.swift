import Foundation
import MusicMateCore

/// “猜你喜欢”与天气情境连续播放的跨会话记忆在本机的存取（PRD FR-REC-05 第 4 条；FR-WX-04 沿用）：Core `PersonalStreamMemory`
/// （最近 5 次会话的第一首、最近 3 次会话交出过的歌）按作用域（`Scope`）各存一份（`JSONFileStore`），互不影响：
/// “猜你喜欢”存在 `StoreKey.guessYouLikeMemory`，每个天气情境存在 `StoreKey.sceneStreamMemory(_:)`。
///
/// - 读：每次开始会话时（`GuessYouLikeStreamProvider` 建会话前）读一次本作用域的；没有、读不出或文件损坏（由 `JSONFileStore`
///   隔离）都按空记忆处理。
/// - 写：每交出一首，提供者把本次实际交出的歌并入建会话时读到的记忆后整份保存。功能状态（与每日推荐的缓存同类）：写入时排除备份，
///   不受“记录收听日志”“记录搜索与识曲记录”开关影响。
/// - 清：清除收听日志成功后由 `ListeningRecorder.clearAll()` 调 `discard(in:log:)`，删除全部作用域；清除搜索 / 识曲记录不清它。
/// - 日志只记错误码。
struct GuessYouLikeMemoryStore {
    /// 记忆的作用域：“猜你喜欢”一份，每个天气情境各一份。
    nonisolated enum Scope: Hashable, Sendable {
        case guessYouLike
        case scene(WeatherScene)

        /// nil 为“猜你喜欢”，否则为该情境。
        init(scene: WeatherScene?) {
            self = scene.map(Scope.scene) ?? .guessYouLike
        }

        /// 全部作用域（清除时逐个删除）。
        static var all: [Scope] { [.guessYouLike] + WeatherScene.allCases.map(Scope.scene) }

        /// 存放的键：“猜你喜欢”沿用 1.4 之前的 `guessYouLikeMemory`（已有的记忆照用）。
        var storeKey: StoreKey {
            switch self {
            case .guessYouLike: .guessYouLikeMemory
            case let .scene(scene): .sceneStreamMemory(scene)
            }
        }
    }

    let store: JSONFileStore
    let log: AppLog?
    let scope: Scope

    init(store: JSONFileStore, log: AppLog?, scope: Scope = .guessYouLike) {
        self.store = store
        self.log = log
        self.scope = scope
    }

    /// 存着的记忆；没有或读不出时为空记忆。
    func load() -> PersonalStreamMemory {
        store.load(PersonalStreamMemory.self, forKey: scope.storeKey) ?? PersonalStreamMemory()
    }

    /// 记忆文件是否存在（提供者据此发现会话中途记忆被清除）。
    var isStored: Bool { store.exists(forKey: scope.storeKey) }

    /// 整份保存（排除备份）；失败只记错误码，返回 false。
    @discardableResult
    func save(_ memory: PersonalStreamMemory) -> Bool {
        do {
            try store.save(memory, forKey: scope.storeKey, excludedFromBackup: true)
            return true
        } catch {
            log?.error(.store, "guessYouLikeMemory save failed: \(AppLog.code(of: error))")
            return false
        }
    }

    /// 删除全部作用域的记忆（清除收听日志时调用；没有文件的不算失败）。删除失败只记日志，不影响清除记录本身的结果。
    static func discard(in store: JSONFileStore, log: AppLog) {
        for scope in Scope.all {
            do {
                try store.remove(forKey: scope.storeKey)
            } catch {
                log.error(.store, "guessYouLikeMemory discard failed: \(AppLog.code(of: error))")
            }
        }
    }
}

extension StoreKey {
    /// “猜你喜欢”的跨会话记忆（`PersonalStreamMemory`，见 `GuessYouLikeMemoryStore`）。
    nonisolated static let guessYouLikeMemory = StoreKey(rawValue: "guessYouLikeMemory")

    /// 天气情境连续播放的跨会话记忆，每个情境一份（`guessYouLikeMemory.scene.<rawValue>`）。
    nonisolated static func sceneStreamMemory(_ scene: WeatherScene) -> StoreKey {
        StoreKey(rawValue: "guessYouLikeMemory.scene.\(scene.rawValue)")
    }
}
