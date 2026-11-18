import Foundation

/// 一种同步记录与本机 store 之间的桥（FR-SYNC-01）。每种记录类型一个适配器，在 `SyncCoordinator.register(_:)` 时登记。
///
/// 协调器为每条记录在本机另存一份可合并状态（`SyncMetadataStore`），用它做差分：
/// - store 只需通知“变了”（`onChange`）；协调器拿上一份状态调 `updatedPayload`，适配器与 store 当前数据比较，
///   用 Core 的操作补上增删改（删除写墓碑），返回新状态。
/// - 收到远端记录：协调器 `merge(本机, 远端)` → 存元数据 → `apply` 写回 store。写回会再触发 `onChange`，
///   这时 `updatedPayload` 必须返回与合并结果相同的状态（不产生新的修改，也就不再推送）。
///   store 存不下的部分（如本机对应不上的曲目）不能被当成本机删除，适配器要自己保留。
@MainActor
protocol SyncAdapter: AnyObject {
    /// 这种记录的可合并状态（Core 类型）。
    associatedtype State: Codable & Sendable & Equatable

    /// 负责的记录类型。
    var recordType: SyncRecordType { get }

    /// 首次开启同步时云端已有同一条记录怎么办。`false`（默认）：本机已有的数据（`initialPayloads`）开启时就建初始状态，
    /// 与云端合并（歌单、规则、记录）。`true`：以云端为准（设置：新设备上的值不能盖掉别的设备已有的设置，结果也不能取决于
    /// 设备标识的大小）——开启后第一次拉取成功、知道云端有没有之后才建初始状态：云端已有的原样采用并写回，云端没有的才用
    /// `initialPayloads`；在那之前这种记录不跟踪本机改动。
    var prefersCloudOnFirstSync: Bool { get }

    /// 本机数据变了时由适配器调用（协调器登记时设置）。参数是变了的记录；`nil` 表示说不清哪几条，全部重新比较。
    /// 写回（`apply`）引起的通知照常发。
    var onChange: (@MainActor (_ ids: Set<SyncRecordID>?) -> Void)? { get set }

    /// store 里现有对象对应的记录（不含已删除的）。
    func currentRecordIDs() -> Set<SyncRecordID>

    /// 开启同步时为本机已有、还没跟踪过的数据建初始状态：已有数据用它自己的时间（如创建、修改时间），
    /// 设置类用 `Date.distantPast`，免得新设备上的默认值盖过别的设备上改过的设置。
    func initialPayloads(origin: String) -> [SyncRecordID: State]

    /// 本机数据可能变了：拿上一份状态（没跟踪过为 `nil`）与 store 当前数据比较，修改时间用 `now`、设备标识用 `origin`，
    /// 返回新状态；没有变化时返回 `previous`。store 里没有、也没跟踪过时返回 `nil`。
    func updatedPayload(previous: State?, for id: SyncRecordID, now: Date, origin: String) -> State?

    /// 合并本机与远端的状态（Core 的 `merged(with:)`：交换律、结合律、幂等）。
    func merge(_ local: State, _ remote: State) -> State

    /// 把合并后的状态写回 store（含墓碑：已删除的从 store 里删掉）。
    func apply(_ state: State, for id: SyncRecordID)
}

extension SyncAdapter {
    var prefersCloudOnFirstSync: Bool { false }
}
