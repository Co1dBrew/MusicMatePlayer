import Foundation

// FR-SYNC-01：iCloud 同步里的“记录”。
//
// 每个同步对象（一个歌单、一条规则、一个月的收听日志、设置……）是一条记录，内容是 Core 可合并状态
// （`SyncPlaylistState`、`SyncSettingsState`、`SyncAppendOnlySet` 等）经 `SyncCoding` 编码的字节。
// 记录从不整条删除：删除写成状态里的墓碑，照常同步（只有“删除 iCloud 中的数据”会删掉整个云端数据）。

/// 同步记录的类型，也是 CloudKit 的记录类型名（`rawValue`，上线后不能改）。
nonisolated enum SyncRecordType: String, Sendable, Hashable, Codable, CaseIterable, Comparable {
    /// MusicMate 歌单（含快速收藏歌单的选择、条目与顺序）。
    case playlist
    /// 智能歌单规则。
    case smartRule
    /// 智能歌单同步到 Apple Music 的记录（防止两台设备重复写入）。
    case playlistSync
    /// 一个月的收听日志（名字如 `listening-2026-11`）。
    case listeningBucket
    /// 搜索记录。
    case searchHistory
    /// 识曲记录。
    case recognitionHistory
    /// 设置（个性化、天气、外观等，按字段 LWW）。
    case settings
    /// “猜你喜欢”的跨会话记忆（FR-REC-05）。
    case memory

    static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

/// 同步记录的标识：类型 + 稳定的名字（如 `playlist-<uuid>`、`listening-2026-11`、`settings`）。
///
/// 每台设备对同一个对象算出的名字必须相同；名字在所有类型之间也要唯一（CloudKit 的记录 ID 只有名字，不含类型），
/// 所以名字带上类型前缀。
nonisolated struct SyncRecordID: Sendable, Hashable, Codable, Comparable {
    var type: SyncRecordType
    var name: String

    static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.type != rhs.type ? lhs.type < rhs.type : lhs.name < rhs.name
    }
}

/// 一条同步记录：标识 + 内容（可合并状态的 `SyncCoding` 编码）。
///
/// CloudKit 的系统字段（变更标签等，用来发现冲突）由传输自己保存，不在这里。
nonisolated struct SyncRecord: Sendable, Hashable {
    var id: SyncRecordID
    var payload: Data
}
