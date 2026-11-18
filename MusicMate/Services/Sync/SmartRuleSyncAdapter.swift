import Foundation
import MusicMateCore

/// 智能歌单规则（Core `SmartRuleStore`）接入 iCloud 同步（FR-SYNC-01）：每条规则一条记录 `rule-<UUID>`，状态是
/// `SyncWholeValue<SmartRule>`（整条规则以最后一次修改为准；删除写墓碑，可被更晚的修改复活）。
///
/// - 差分（本机 → 状态）：规则与状态里的不同 → `set(规则, at: now)`；本机没了 → `delete(at: now)`。
///   同步的内容不含 `lastEvaluatedAt`：每次打开规则都会记一次求值时间，算作修改会让两台设备拿旧内容来回覆盖对方真正的修改；
///   求值时间各设备各记各的（写回时保留本机的）。读不了规则文件（设备尚未解锁）时不比较，免得当成规则都被删了。
/// - 状态已是墓碑、本机却还有这条规则：规则 ID 不会重用，只可能是删除没写回成功；删除胜出，不当成本机的新修改。
/// - 写回（状态 → 本机）：规则 → `applySynced`（新增或整条替换）；墓碑 → 本机删除，并照本机删除规则的做法清掉它的同步记录
///   （`removeSyncRecords`，App 里是 `SmartPlaylistSyncService.removeSyncRecords(forRule:)`）。写回的内容与状态一致，
///   写回引起的通知差分不出变化，不回声。
@MainActor
final class SmartRuleSyncAdapter: SyncAdapter {
    typealias State = SyncWholeValue<SmartRule>

    private static let namePrefix = "rule-"

    static func recordID(_ ruleID: UUID) -> SyncRecordID {
        SyncRecordID(type: .smartRule, name: namePrefix + ruleID.uuidString)
    }

    static func ruleID(of id: SyncRecordID) -> UUID? {
        guard id.type == .smartRule, id.name.hasPrefix(namePrefix) else { return nil }
        return UUID(uuidString: String(id.name.dropFirst(namePrefix.count)))
    }

    /// 同步的内容：不含求值时间。
    static func syncedValue(of rule: SmartRule) -> SmartRule {
        var rule = rule
        rule.lastEvaluatedAt = nil
        return rule
    }

    let store: SmartRuleStore
    var onChange: (@MainActor (_ ids: Set<SyncRecordID>?) -> Void)?
    var recordType: SyncRecordType { .smartRule }

    private let removeSyncRecords: @MainActor (_ ruleID: UUID) -> Void

    init(store: SmartRuleStore, removeSyncRecords: @escaping @MainActor (_ ruleID: UUID) -> Void) {
        self.store = store
        self.removeSyncRecords = removeSyncRecords
        store.onChange = { [weak self] ruleIDs in
            guard let self else { return }
            deliverOnMainActor {
                self.onChange?(Set(ruleIDs.map { SmartRuleSyncAdapter.recordID($0) }))
            }
        }
    }

    // MARK: SyncAdapter

    func currentRecordIDs() -> Set<SyncRecordID> {
        Set(store.all().map { Self.recordID($0.id) })
    }

    /// 已有规则用创建时间（规则没有单独的修改时间）。
    func initialPayloads(origin: String) -> [SyncRecordID: State] {
        var states: [SyncRecordID: State] = [:]
        for rule in store.all() {
            states[Self.recordID(rule.id)] = State(Self.syncedValue(of: rule), modifiedAt: rule.createdAt, origin: origin)
        }
        return states
    }

    func updatedPayload(previous: State?, for id: SyncRecordID, now: Date, origin: String) -> State? {
        guard let ruleID = Self.ruleID(of: id), let rules = store.allIfReadable() else { return previous }
        let local = rules.first { $0.id == ruleID }.map { Self.syncedValue(of: $0) }
        guard var state = previous else {
            return local.map { State($0, modifiedAt: now, origin: origin) }
        }
        guard !state.isDeleted else { return state }
        if let local {
            // 与状态相同时 `set` 什么也不改。
            state.set(local, at: now, origin: origin)
        } else {
            state.delete(at: now, origin: origin)
        }
        return state
    }

    func merge(_ local: State, _ remote: State) -> State {
        local.merged(with: remote)
    }

    func apply(_ state: State, for id: SyncRecordID) {
        guard let ruleID = Self.ruleID(of: id) else { return }
        if let rule = state.value {
            guard rule.id == ruleID else { return }
            try? store.applySynced(rule)
        } else {
            _ = try? store.delete(id: ruleID)
            removeSyncRecords(ruleID)
        }
    }
}

/// Core store 的变更通知可能来自任意线程：在主线程上就地转发（与本机歌单 store 一样，写回引起的通知在 `apply` 返回前处理完），
/// 否则切到主线程。
nonisolated func deliverOnMainActor(_ body: @escaping @MainActor @Sendable () -> Void) {
    if Thread.isMainThread {
        MainActor.assumeIsolated { body() }
    } else {
        Task { @MainActor in body() }
    }
}
