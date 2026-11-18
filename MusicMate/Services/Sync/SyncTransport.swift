import Foundation

// FR-SYNC-01：同步的传输层（CloudKit 私有数据库；单测与调试面板用内存里的 Mock）。
//
// 模型贴近 CKSyncEngine：传输持有“待发送的记录 ID”（`enqueue` ≈ `state.add(pendingRecordZoneChanges:)`），
// 发送时才向委托要当前内容（≈ `nextRecordZoneChangeBatch`）；拉到的记录、保存结果（含冲突时的服务器版本）、
// 账户变化、云端数据被删都经委托回调（≈ `handleEvent`）。冲突的发现（变更标签）与拉取进度由传输自己保存；
// 合并、存元数据、写回本机由协调器（`SyncCoordinator`）做。

/// 同步不可用的原因（设置页说明给用户；`rawValue` 用于日志）。
nonisolated enum SyncUnavailableReason: String, Sendable, Hashable, Codable, CaseIterable {
    /// 未登录 iCloud。
    case noAccount
    /// iCloud 空间不足。
    case quotaExceeded
    /// 受限（家长控制、设备管理）。
    case restricted
    /// iCloud 暂时不可用。
    case temporarilyUnavailable
    /// 网络不可用。
    case network
}

/// iCloud 账户状态。
nonisolated enum SyncAccountStatus: Sendable, Hashable {
    case available
    case unavailable(SyncUnavailableReason)
}

/// 传输的错误（拉取、发送、删除失败时抛出）。
nonisolated enum SyncTransportError: Error, Sendable, Hashable {
    /// 账户或服务不可用，原因可以说明给用户。待发送的记录留在传输里，稍后重试。
    case unavailable(SyncUnavailableReason)
    /// 其他错误（只记错误码，界面按“暂时不可用”显示）。
    case other(code: String)

    /// 把任意错误归到传输错误（非传输错误记成 `other`）。
    init(_ error: any Error) {
        if let error = error as? SyncTransportError {
            self = error
        } else {
            self = .other(code: AppLog.code(of: error))
        }
    }

    /// 显示给用户的原因。
    var reason: SyncUnavailableReason {
        switch self {
        case .unavailable(let reason): reason
        case .other: .temporarilyUnavailable
        }
    }

    /// 日志里的错误码（不含任何内容）。
    var logCode: String {
        switch self {
        case .unavailable(let reason): reason.rawValue
        case .other(let code): code
        }
    }
}

/// 传输回调给协调器的事件。
nonisolated enum SyncTransportEvent: Sendable {
    /// 拉到远端新增或修改的记录（本机自己刚保存的版本不会再送回来）。
    case fetched([SyncRecord])
    /// 一批发送完成：已保存的记录，及因服务器上已有更新版本而没保存的记录（附服务器版本）。
    /// 两者都已移出待发送；冲突的记录由协调器合并后按需重新加入。
    case sent(saved: [SyncRecordID], conflicts: [SyncRecord])
    /// 账户状态变了（退出登录、受限、恢复可用）。
    case accountChanged(SyncAccountStatus)
    /// 云端数据整个被删了（别的设备上“删除 iCloud 中的数据”，或用户在系统设置里删了）。
    case cloudDataDeleted
}

/// 传输的委托（协调器）。
@MainActor
protocol SyncTransportDelegate: AnyObject {
    /// 发送时取一条记录的当前内容；没有了返回 `nil`（传输把它移出待发送）。
    func syncTransport(payloadFor id: SyncRecordID) -> Data?
    /// 传输的事件。
    func syncTransport(didReceive event: SyncTransportEvent)
}

/// 同步传输。全部在主线程调用；`fetchChanges` / `sendChanges` 的结果经委托回调，失败抛出 `SyncTransportError`。
@MainActor
protocol SyncTransport: AnyObject {
    var delegate: (any SyncTransportDelegate)? { get set }
    /// 待发送的记录（去重）。由传输负责保存，App 重启后仍在（CKSyncEngine 的状态序列化）。
    var pendingRecordIDs: Set<SyncRecordID> { get }
    /// 查 iCloud 账户状态。
    func checkAccountStatus() async -> SyncAccountStatus
    /// 开始工作（开启同步、App 启动时已开启）。之后账户变化等经委托回调。
    func start()
    /// 停止：不再收发，清空待发送与拉取进度（再 `start` 时从头拉取）。
    func stop()
    /// 加入待发送。
    func enqueue(_ ids: some Sequence<SyncRecordID>)
    /// 移出待发送（拉到的远端版本已包含本机的改动时）。
    func dequeue(_ ids: some Sequence<SyncRecordID>)
    /// 拉取远端变更。
    func fetchChanges() async throws
    /// 发送一批待发送的记录。失败时记录留在待发送里。
    func sendChanges() async throws
    /// 删除云端的全部同步数据。
    func deleteAllData() async throws
}

/// 占位传输（接入 CloudKit 之前的正式包）：账户总是“暂时不可用”，开不了同步，什么也不收发。
final class UnavailableSyncTransport: SyncTransport {
    weak var delegate: (any SyncTransportDelegate)?

    var pendingRecordIDs: Set<SyncRecordID> { [] }

    func checkAccountStatus() async -> SyncAccountStatus {
        .unavailable(.temporarilyUnavailable)
    }

    func start() {}

    func stop() {}

    func enqueue(_ ids: some Sequence<SyncRecordID>) {}

    func dequeue(_ ids: some Sequence<SyncRecordID>) {}

    func fetchChanges() async throws {
        throw SyncTransportError.unavailable(.temporarilyUnavailable)
    }

    func sendChanges() async throws {
        throw SyncTransportError.unavailable(.temporarilyUnavailable)
    }

    func deleteAllData() async throws {
        throw SyncTransportError.unavailable(.temporarilyUnavailable)
    }
}
