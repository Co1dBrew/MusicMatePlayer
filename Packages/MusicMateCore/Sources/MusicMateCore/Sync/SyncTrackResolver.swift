import Foundation

/// 同步过来的曲目在本机的对应结果（PRD R16）。
public enum SyncTrackResolution: Sendable, Hashable {
    /// 对上了本机的这首歌（用它播放）。
    case matched(TrackRef)
    /// 对不上：条目照样保留，标为“暂不可播放”。
    case unmatched
}

/// 曲目对应（PRD FR-SYNC-01“曲目对应”、R16）：两台设备上同一首歌的资料库 ID 可能不同，
/// 依次按曲库 ID、ISRC 找本机的同一首歌。资料库 ID 只在本机有意义，不参与对应。
///
/// 本机有多首歌对上同一个 ID 时取 `local` 里先出现的一首。对很多首歌查询时建一次实例反复用。
public struct SyncTrackResolver: Sendable {
    private let byCatalogID: [String: TrackRef]
    private let byISRC: [String: TrackRef]

    public init(local: some Sequence<TrackRef>) {
        var byCatalogID: [String: TrackRef] = [:]
        var byISRC: [String: TrackRef] = [:]
        for ref in local {
            if let catalogId = ref.catalogId, byCatalogID[catalogId] == nil {
                byCatalogID[catalogId] = ref
            }
            if let isrc = ref.isrc, byISRC[isrc] == nil {
                byISRC[isrc] = ref
            }
        }
        self.byCatalogID = byCatalogID
        self.byISRC = byISRC
    }

    public func resolve(_ remote: TrackRef) -> SyncTrackResolution {
        if let catalogId = remote.catalogId, let local = byCatalogID[catalogId] {
            return .matched(local)
        }
        if let isrc = remote.isrc, let local = byISRC[isrc] {
            return .matched(local)
        }
        return .unmatched
    }

    public static func resolve(_ remote: TrackRef, in local: [TrackRef]) -> SyncTrackResolution {
        SyncTrackResolver(local: local).resolve(remote)
    }
}
