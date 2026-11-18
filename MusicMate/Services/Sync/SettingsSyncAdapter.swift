import Foundation
import MusicMateCore

/// 设置里同步的一个字段（FR-SYNC-01，字段表见 `SettingsSyncFields.swift`）：键名、读本机值、写回本机、变更通知来源。
///
/// - `key`：云端记录里的字段名，上线后不能改。
/// - `read`：本机当前值。
/// - `write`：把别的设备的值写回本机，走与用户在设置里操作相同的代码路径（副作用照做），但不弹说明框、权限框、购买页；
///   写不进去（本机没有那个主题、歌单还没到）时什么也不改。
/// - `source`：本机值可能变了时的通知来源；几个字段共用一个来源时只装一次。
/// - `retriesPendingWrite`：写不进去的值在来源下次通知时重试（快速收藏歌单：歌单可能比设置晚到）。默认不重试，保持本机原值。
struct SettingsSyncField {
    let key: String
    let source: SettingsSyncSource
    let read: @MainActor () -> SyncValue
    let write: @MainActor (SyncValue) -> Void
    var retriesPendingWrite = false
}

/// 字段的变更通知来源：`install` 把 `notify` 装到 store 的回调上（store 的值可能变了时调用，含写回引起的）。按 `id` 去重。
struct SettingsSyncSource {
    let id: String
    let install: @MainActor (_ notify: @escaping @MainActor () -> Void) -> Void
}

/// 设置同步的本机快照（排除备份，不上传）：每个字段上次写回或上次看到的本机值（差分用），以及写不进去、等来源通知时重试的值。
nonisolated struct SettingsSyncSnapshot: Sendable, Equatable, Codable {
    var seen: [String: SyncValue] = [:]
    var pending: [String: SyncValue] = [:]
}

extension StoreKey {
    /// 设置同步的本机快照（`SettingsSyncSnapshot`）。
    nonisolated static let settingsSyncSnapshot = StoreKey(rawValue: "settingsSyncSnapshot")
}

/// 设置接入 iCloud 同步（FR-SYNC-01）：一条记录 `settings`，状态是 Core 的 `SyncSettingsState`（按字段 LWW），
/// 同步哪些字段由字段表决定。
///
/// - 差分（本机 → 状态）：每个字段与快照里“上次写回或上次看到的本机值”比，不同才算本机修改（`set(值, at: now)`）。
///   不与状态里的值比：写不进去的值（本机没有那个主题）保持本机原值时，不能把本机的旧值当成新修改推上去盖掉别处的选择；
///   之后用户在本机真的改了才推。状态里还没有的字段（以后加的字段、旧版本设备建的记录）按 `Date.distantPast` 补上本机值。
/// - 首次开启（`prefersCloudOnFirstSync`）：协调器拉取成功后才建初始状态——云端已有就原样采用、写回本机；
///   没有才用本机当前值（`Date.distantPast`）。
/// - 写回（状态 → 本机）：与本机值不同的字段经 `write` 写回；写回期间来源的通知不处理，写完把本机值记进快照，不回声。
///   写不进去、允许重试的值记下，来源再通知时重试（歌单到了）；本机在那之前自己改了就作废。
/// - 日志只记数量。
@MainActor
final class SettingsSyncAdapter: SyncAdapter {
    typealias State = SyncSettingsState

    static let recordID = SyncRecordID(type: .settings, name: "settings")

    var onChange: (@MainActor (_ ids: Set<SyncRecordID>?) -> Void)?
    var recordType: SyncRecordType { .settings }
    var prefersCloudOnFirstSync: Bool { true }

    let fields: [SettingsSyncField]
    private(set) var snapshot: SettingsSyncSnapshot

    private let store: JSONFileStore
    private let log: AppLog
    /// 正在写回：这期间来源的通知不处理（写完统一记下本机值）。
    private var isWriting = false

    init(fields: [SettingsSyncField], store: JSONFileStore, log: AppLog) {
        assert(Set(fields.map(\.key)).count == fields.count, "设置同步的字段键名重复")
        self.fields = fields
        self.store = store
        self.log = log
        snapshot = store.load(SettingsSyncSnapshot.self, forKey: .settingsSyncSnapshot) ?? SettingsSyncSnapshot()
        var installed = Set<String>()
        for field in fields where installed.insert(field.source.id).inserted {
            field.source.install { [weak self] in
                self?.sourceDidChange()
            }
        }
    }

    // MARK: SyncAdapter

    func currentRecordIDs() -> Set<SyncRecordID> {
        [Self.recordID]
    }

    /// 云端还没有设置记录时（协调器拉取成功后才问）：本机当前值按 `Date.distantPast` 写入，并记进快照。
    func initialPayloads(origin: String) -> [SyncRecordID: State] {
        var state = State()
        var next = SettingsSyncSnapshot()
        for field in fields {
            let value = field.read()
            state.set(value, for: field.key, at: .distantPast, origin: origin)
            next.seen[field.key] = value
        }
        save(next)
        return [Self.recordID: state]
    }

    func updatedPayload(previous: State?, for id: SyncRecordID, now: Date, origin: String) -> State? {
        // 没跟踪过：等协调器拉取后建初始状态。
        guard id == Self.recordID, var state = previous else { return previous }
        var next = snapshot
        for field in fields {
            let local = field.read()
            if state[field.key] == nil {
                state.set(local, for: field.key, at: .distantPast, origin: origin)
                next.seen[field.key] = local
            } else if let seen = next.seen[field.key] {
                guard local != seen else { continue }
                state.set(local, for: field.key, at: now, origin: origin)
                next.seen[field.key] = local
                next.pending[field.key] = nil
            } else {
                // 没记下过本机值（快照丢了）：只记下，不当成本机修改，免得拿本机的旧值盖掉别的设备的设置。
                next.seen[field.key] = local
            }
        }
        save(next)
        return state
    }

    func merge(_ local: State, _ remote: State) -> State {
        local.merged(with: remote)
    }

    func apply(_ state: State, for id: SyncRecordID) {
        guard id == Self.recordID else { return }
        var next = snapshot
        var written = 0
        var kept = 0
        for field in fields {
            guard let value = state[field.key] else { continue }
            var local = field.read()
            if local != value {
                local = write(field, value)
                if local == value { written += 1 } else { kept += 1 }
            }
            next.seen[field.key] = local
            next.pending[field.key] = local != value && field.retriesPendingWrite ? value : nil
        }
        save(next)
        if written + kept > 0 {
            log.debug(.sync, "settings applied: written=\(written) kept=\(kept) pending=\(next.pending.count)")
        }
    }

    // MARK: 内部

    private func sourceDidChange() {
        guard !isWriting else { return }
        retryPendingWrites()
        onChange?([Self.recordID])
    }

    /// 写不进去、允许重试的值：来源通知时再试（如快速收藏的歌单到了）。本机在那之前自己改过的作废（差分会把本机的修改推上去）。
    private func retryPendingWrites() {
        guard !snapshot.pending.isEmpty else { return }
        var next = snapshot
        next.pending = [:]
        for field in fields {
            guard let value = snapshot.pending[field.key], field.read() == snapshot.seen[field.key] else { continue }
            let local = write(field, value)
            next.seen[field.key] = local
            if local != value {
                next.pending[field.key] = value
            } else {
                log.debug(.sync, "settings pending write applied")
            }
        }
        save(next)
    }

    /// 写回一个字段，返回写完后的本机值。
    private func write(_ field: SettingsSyncField, _ value: SyncValue) -> SyncValue {
        isWriting = true
        field.write(value)
        isWriting = false
        return field.read()
    }

    private func save(_ next: SettingsSyncSnapshot) {
        guard next != snapshot else { return }
        snapshot = next
        do {
            try store.save(next, forKey: .settingsSyncSnapshot, excludedFromBackup: true)
        } catch {
            log.error(.sync, "settings snapshot save failed: \(AppLog.code(of: error))")
        }
    }
}
