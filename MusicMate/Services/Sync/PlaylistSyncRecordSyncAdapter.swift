import CryptoKit
import Foundation
import MusicMateCore

/// “同步到 Apple Music 的记录”（Core `PlaylistSyncRecordStore`）接入 iCloud 同步（FR-SYNC-01）：每个（规则, 目标歌单）一条记录
/// `playlistSync-<规则 UUID>-<目标歌单 ID>`，状态是 `SyncWholeValue<PlaylistSyncRecord>`，让别的设备知道这条规则已经写进了哪个歌单。
///
/// - 记录名：目标歌单 ID 只保留 ASCII 字母、数字与 `.-_~`，其余按 UTF-8 百分号编码（CloudKit 记录名只能是 ASCII、不超过
///   255 个字符）；编码后过长时改用 ID 的 SHA-256。记录名不用来还原歌单 ID：删除写回时在本机记录里找记录名相同的那条。
/// - 时间用 `lastSyncAt`：两台设备写同一条记录时，较晚的一次同步胜出（与谁先推送无关）。
/// - 差分（本机 → 状态）：本机记录与状态不同 → `set(记录, at: lastSyncAt)`；本机没了（删除规则连带、目标歌单已不存在）→
///   `delete(at: now)`。状态是墓碑、本机记录不晚于删除：删除没写回成功，删除胜出；晚于删除（删除之后又同步过）则复活。
///   读不了记录文件时不比较。
/// - 写回（状态 → 本机）：记录 → `save`（按键替换）；墓碑 → 本机删除。写回的记录与状态一致，不回声。
/// - 本机是否把别的设备的记录当作写入目标由 `SmartPlaylistSyncService` 决定：目前只认本机登记为本 App 创建的歌单。
@MainActor
final class PlaylistSyncRecordSyncAdapter: SyncAdapter {
    typealias State = SyncWholeValue<PlaylistSyncRecord>

    private static let namePrefix = "playlistSync-"
    /// 记录名的长度上限（CloudKit 是 255，留出余量）。
    private static let maxNameLength = 200
    private static let nameCharacters = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789.-_~"
    )

    static func recordID(ruleID: UUID, destinationPlaylistID: String) -> SyncRecordID {
        let prefix = namePrefix + ruleID.uuidString + "-"
        if let encoded = destinationPlaylistID.addingPercentEncoding(withAllowedCharacters: nameCharacters),
           prefix.utf8.count + encoded.utf8.count <= maxNameLength {
            return SyncRecordID(type: .playlistSync, name: prefix + encoded)
        }
        let digest = SHA256.hash(data: Data(destinationPlaylistID.utf8)).map { String(format: "%02x", $0) }.joined()
        return SyncRecordID(type: .playlistSync, name: prefix + "sha256-" + digest)
    }

    static func recordID(for record: PlaylistSyncRecord) -> SyncRecordID {
        recordID(ruleID: record.ruleID, destinationPlaylistID: record.destinationPlaylistID)
    }

    static func ruleID(of id: SyncRecordID) -> UUID? {
        guard id.type == .playlistSync, id.name.hasPrefix(namePrefix) else { return nil }
        return UUID(uuidString: String(id.name.dropFirst(namePrefix.count).prefix(36)))
    }

    let store: PlaylistSyncRecordStore
    var onChange: (@MainActor (_ ids: Set<SyncRecordID>?) -> Void)?
    var recordType: SyncRecordType { .playlistSync }

    init(store: PlaylistSyncRecordStore) {
        self.store = store
        store.onChange = { [weak self] keys in
            guard let self else { return }
            deliverOnMainActor {
                self.onChange?(Set(keys.map {
                    PlaylistSyncRecordSyncAdapter.recordID(ruleID: $0.ruleID, destinationPlaylistID: $0.destinationPlaylistID)
                }))
            }
        }
    }

    // MARK: SyncAdapter

    func currentRecordIDs() -> Set<SyncRecordID> {
        Set(store.all().map { Self.recordID(for: $0) })
    }

    func initialPayloads(origin: String) -> [SyncRecordID: State] {
        var states: [SyncRecordID: State] = [:]
        for record in store.all() {
            states[Self.recordID(for: record)] = State(record, modifiedAt: record.lastSyncAt, origin: origin)
        }
        return states
    }

    func updatedPayload(previous: State?, for id: SyncRecordID, now: Date, origin: String) -> State? {
        guard let ruleID = Self.ruleID(of: id), let records = store.allIfReadable() else { return previous }
        let local = records.first { $0.ruleID == ruleID && Self.recordID(for: $0) == id }
        guard var state = previous else {
            return local.map { State($0, modifiedAt: $0.lastSyncAt, origin: origin) }
        }
        if let local {
            if state.isDeleted, local.lastSyncAt <= state.modifiedAt { return state }
            // 与状态相同时 `set` 什么也不改。
            state.set(local, at: local.lastSyncAt, origin: origin)
        } else if !state.isDeleted {
            state.delete(at: now, origin: origin)
        }
        return state
    }

    func merge(_ local: State, _ remote: State) -> State {
        local.merged(with: remote)
    }

    func apply(_ state: State, for id: SyncRecordID) {
        if let record = state.value {
            guard Self.recordID(for: record) == id else { return }
            try? store.save(record)
        } else if let ruleID = Self.ruleID(of: id) {
            for record in store.records(forRule: ruleID) where Self.recordID(for: record) == id {
                _ = try? store.remove(ruleID: record.ruleID, destinationPlaylistID: record.destinationPlaylistID)
            }
        }
    }
}
