import Foundation
import MusicMateCore

/// “猜你喜欢”与天气情境连续播放的跨会话记忆（`GuessYouLikeMemoryStore`）接入 iCloud 同步（FR-SYNC-01）：每个作用域一条记录
/// （`memory-guessYouLike`、`memory-scene-<情境 rawValue>`），状态是 `SyncWholeValue<PersonalStreamMemory>`（整条以最后写入为准）。
///
/// - 变更来源：记忆 store 存下、清除后发的通知（`GuessYouLikeMemoryStore.didChangeNotification`，按存放目录过滤）。
///   每交出一首存一次，推送由协调器去抖。
/// - 差分（本机 → 状态）：本机有记忆且与状态不同 → `set(记忆, at: now)`；状态是墓碑时即复活（清除之后新会话的写入）。
///   本机没有：只有清除过（`discard` 的通知）才写墓碑；文件因别的原因不见了（损坏被隔离）不当成删除，免得清掉别的设备的记忆。
///   别的设备传来的收听日志清除（`ListeningRecorder.applySyncedClear`）带清除时间：早于它写入的记忆按那个时间写墓碑；
///   状态里是更晚写入的（那边清除之后的新会话，可能刚写回本机又被这次清除删掉）就再写回本机，不写墓碑，免得盖掉那次复活。
///   读不出的文件（设备尚未解锁）不比较。
/// - 首次开启照常合并（不以云端为准）：记忆没有修改时间，本机已有的按 `Date.distantPast` 建初始状态，云端有过写入的版本总是胜出；
///   以云端为准时协调器不跟踪还没有状态的记录，开启后才第一次写入的作用域（新的天气情境）要等下一次拉取才建、还按
///   `distantPast` 输给旧墓碑。
/// - 写回（状态 → 本机）：记忆 → 整份保存；墓碑 → 删除这个作用域的文件。写回期间的通知不处理，不回声。
/// - 日志只记错误码。
@MainActor
final class GuessYouLikeMemorySyncAdapter: SyncAdapter {
    typealias State = SyncWholeValue<PersonalStreamMemory>
    typealias Scope = GuessYouLikeMemoryStore.Scope

    private static let namePrefix = "memory-"

    static func recordID(_ scope: Scope) -> SyncRecordID {
        let name = switch scope {
        case .guessYouLike: "guessYouLike"
        case let .scene(scene): "scene-" + scene.rawValue
        }
        return SyncRecordID(type: .memory, name: namePrefix + name)
    }

    static func scope(of id: SyncRecordID) -> Scope? {
        guard id.type == .memory else { return nil }
        return Scope.all.first { recordID($0) == id }
    }

    var onChange: (@MainActor (_ ids: Set<SyncRecordID>?) -> Void)?
    var recordType: SyncRecordType { .memory }

    private let store: JSONFileStore
    private let log: AppLog
    /// 本次通知清除了的作用域（只在处理清除通知期间有值：协调器在 `onChange` 里同步差分）。
    private var discards: [Scope: Discard] = [:]
    /// 正在写回：这期间 store 的通知不处理。
    private var isWriting = false
    /// 通知的观察者（适配器随 App 存在，不移除；按存放目录过滤，单测里几台模拟设备互不影响）。
    private var observer: (any NSObjectProtocol)?

    /// 一次清除：`before` 为别的设备传来的清除时间，本机清除为 nil（按差分时的时间写墓碑）。
    private struct Discard {
        var before: Date?
    }

    init(store: JSONFileStore, log: AppLog) {
        self.store = store
        self.log = log
        let directory = store.directory
        observer = NotificationCenter.default.addObserver(
            forName: GuessYouLikeMemoryStore.didChangeNotification, object: nil, queue: nil
        ) { [weak self] notification in
            let info = notification.userInfo ?? [:]
            guard let self, info[GuessYouLikeMemoryStore.directoryKey] as? URL == directory else { return }
            let savedKey = info[GuessYouLikeMemoryStore.savedScopeKey] as? String
            let discarded = info[GuessYouLikeMemoryStore.discardedKey] as? Bool ?? false
            let before = info[GuessYouLikeMemoryStore.discardedBeforeKey] as? Date
            deliverOnMainActor {
                self.memoryDidChange(savedKey: savedKey, discarded: discarded, before: before)
            }
        }
    }

    // MARK: SyncAdapter

    func currentRecordIDs() -> Set<SyncRecordID> {
        Set(Scope.all.filter { store.exists(forKey: $0.storeKey) }.map(Self.recordID))
    }

    func initialPayloads(origin: String) -> [SyncRecordID: State] {
        var states: [SyncRecordID: State] = [:]
        for scope in Scope.all {
            guard let memory = store.load(PersonalStreamMemory.self, forKey: scope.storeKey) else { continue }
            states[Self.recordID(scope)] = State(memory, modifiedAt: .distantPast, origin: origin)
        }
        return states
    }

    func updatedPayload(previous: State?, for id: SyncRecordID, now: Date, origin: String) -> State? {
        guard let scope = Self.scope(of: id) else { return previous }
        if store.exists(forKey: scope.storeKey) {
            guard let local = store.load(PersonalStreamMemory.self, forKey: scope.storeKey) else { return previous }
            guard var state = previous else { return State(local, modifiedAt: now, origin: origin) }
            // 与状态相同时 `set` 什么也不改。
            state.set(local, at: now, origin: origin)
            return state
        }
        guard var state = previous, let memory = state.value, let discard = discards[scope] else { return previous }
        if let before = discard.before, state.modifiedAt >= before {
            write(memory, to: scope)
            return state
        }
        state.delete(at: discard.before ?? now, origin: origin)
        return state
    }

    func merge(_ local: State, _ remote: State) -> State {
        local.merged(with: remote)
    }

    func apply(_ state: State, for id: SyncRecordID) {
        guard let scope = Self.scope(of: id) else { return }
        if let memory = state.value {
            guard store.load(PersonalStreamMemory.self, forKey: scope.storeKey) != memory else { return }
            write(memory, to: scope)
        } else if store.exists(forKey: scope.storeKey) {
            do {
                try store.remove(forKey: scope.storeKey)
            } catch {
                log.error(.sync, "memory remove failed: \(AppLog.code(of: error))")
            }
        }
    }

    // MARK: 内部

    private func memoryDidChange(savedKey: String?, discarded: Bool, before: Date?) {
        guard !isWriting else { return }
        if discarded {
            for scope in Scope.all { discards[scope] = Discard(before: before) }
            onChange?(Set(Scope.all.map(Self.recordID)))
            discards = [:]
        } else if let scope = Scope.all.first(where: { $0.storeKey.rawValue == savedKey }) {
            onChange?([Self.recordID(scope)])
        }
    }

    private func write(_ memory: PersonalStreamMemory, to scope: Scope) {
        isWriting = true
        defer { isWriting = false }
        GuessYouLikeMemoryStore(store: store, log: log, scope: scope).save(memory)
    }
}
