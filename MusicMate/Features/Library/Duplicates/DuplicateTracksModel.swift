import Foundation
import MusicMateCore
import Observation

/// 重复歌曲页的检测结果：按"同一录音""可能重复"分区，组内是界面用的 `TrackItem`（保持 `DuplicateDetector` 给的顺序）。
nonisolated struct DuplicateTracksResult: Sendable, Equatable {
    nonisolated struct Group: Sendable, Equatable, Identifiable {
        /// `DuplicateGroup.id`（相同输入得到相同标识）。
        let id: String
        let kind: DuplicateKind
        /// 组内歌曲（至少 2 首）。
        let items: [TrackItem]
    }

    /// ISRC 相同（同一录音）的组。
    let sameRecording: [Group]
    /// 缺 ISRC、按标准化标题 + 艺人 + 时长匹配的组（需用户自行确认）。
    let possibleDuplicates: [Group]

    init(groups: [Group]) {
        sameRecording = groups.filter { $0.kind == .sameRecording }
        possibleDuplicates = groups.filter { $0.kind == .possibleDuplicate }
    }

    var groupCount: Int { sameRecording.count + possibleDuplicates.count }
    var trackCount: Int { (sameRecording + possibleDuplicates).reduce(0) { $0 + $1.items.count } }
    var isEmpty: Bool { groupCount == 0 }

    /// 页面上的显示顺序（先"同一录音"、再"可能重复"）：多选的"全选"与操作栏交出的曲目按它排序。
    var displayedItems: [TrackItem] { (sameRecording + possibleDuplicates).flatMap(\.items) }

    /// 检测快照里的重复（纯计算，最多 20 000 首；在主线程外调用，见 `DuplicateTracksComputation`）。
    static func detect(in snapshot: LibrarySnapshot, detector: DuplicateDetector = DuplicateDetector()) -> DuplicateTracksResult {
        let groups = detector.groups(in: snapshot.ruleTracks).compactMap { group -> Group? in
            let items = snapshot.items(for: group.tracks)
            return items.count > 1 ? Group(id: group.id, kind: group.kind, items: items) : nil
        }
        return DuplicateTracksResult(groups: groups)
    }
}

/// 主线程外检测（最多 20 000 首）。
nonisolated enum DuplicateTracksComputation {
    @concurrent
    static func detect(in snapshot: LibrarySnapshot, detector: DuplicateDetector) async -> DuplicateTracksResult {
        DuplicateTracksResult.detect(in: snapshot, detector: detector)
    }
}

/// 重复歌曲页（PRD FR-LIB-04 后半，不是 Pro）：读资料库快照（`LibrarySnapshotProvider`：分页拉取、进度可见、可取消、
/// 10 分钟缓存、"刷新"重拉）→ 主线程外跑 `DuplicateDetector` → 按"同一录音""可能重复"分区。
/// 结果只用于展示（"可能重复"），不删除、不修改资料库里的任何歌曲。
@Observable
final class DuplicateTracksModel {
    /// 页面状态。没有可显示的结果时才显示读取进度 / 失败；已有结果时刷新期间照常显示旧结果。
    nonisolated enum Status: Equatable, Sendable {
        /// 尚未读取资料库（或读取被取消且没有结果）。
        case idle
        /// 正在读取资料库，已读取 `loadedCount` 首。
        case loading(loadedCount: Int)
        /// 正在查找重复。
        case computing
        /// 读取资料库失败（可重试）。
        case failed(MusicDataError)
        /// 没有发现重复。
        case empty
        /// 有重复。
        case results
    }

    /// 最近一次检测结果；nil 表示还没有结果。
    private(set) var result: DuplicateTracksResult?
    /// 最近一次检测用的快照（读取时间、歌曲数、是否截断）。
    private(set) var library: LibrarySnapshot?
    private(set) var isComputing = false

    /// 共用的资料库快照（`env.librarySnapshot`）。
    let provider: LibrarySnapshotProvider
    @ObservationIgnored private let detector: DuplicateDetector
    @ObservationIgnored private var generation = 0
    /// 当前结果来自哪个数据仓库（换仓库时丢掉旧结果）。
    @ObservationIgnored private var resultSource: ObjectIdentifier?

    init(provider: LibrarySnapshotProvider, detector: DuplicateDetector = DuplicateDetector()) {
        self.provider = provider
        self.detector = detector
    }

    var status: Status {
        if let result { return result.isEmpty ? .empty : .results }
        if isComputing { return .computing }
        switch provider.phase {
        case let .loading(count): return .loading(loadedCount: count)
        case let .failed(error): return .failed(error)
        case .idle, .loaded: return .idle
        }
    }

    /// 已有结果时刷新失败的原因（界面在摘要里提示；没有结果时见 `status`）。
    var refreshFailure: MusicDataError? {
        result == nil ? nil : provider.failure
    }

    /// 打开页面：快照在有效期内直接用缓存，否则读取；读到后在主线程外检测。失败或取消时原因见 `status`。
    func load(from repository: any MusicRepository) async {
        let source = discardResult(ifNotFrom: repository)
        guard let snapshot = await provider.load(from: repository) else { return }
        await show(snapshot, source: source)
    }

    /// "刷新" / 失败后"重试"：重新读取资料库再检测。
    func refresh(from repository: any MusicRepository) async {
        let source = discardResult(ifNotFrom: repository)
        guard let snapshot = await provider.refresh(from: repository) else { return }
        await show(snapshot, source: source)
    }

    /// 取消进行中的读取（已有结果时保留）。
    func cancel() {
        provider.cancel()
    }

    /// 检测给定的快照（`load` / `refresh` 读到快照后调用；单测可直接传入假快照）。
    func show(_ snapshot: LibrarySnapshot) async {
        await show(snapshot, source: nil)
    }

    private func show(_ snapshot: LibrarySnapshot, source: ObjectIdentifier?) async {
        generation += 1
        let generation = generation
        isComputing = true
        let result = await DuplicateTracksComputation.detect(in: snapshot, detector: detector)
        // 期间又开始了新的检测：以新的为准。
        guard generation == self.generation else { return }
        library = snapshot
        self.result = result
        resultSource = source
        isComputing = false
    }

    private func discardResult(ifNotFrom repository: any MusicRepository) -> ObjectIdentifier {
        let source = ObjectIdentifier(repository)
        if let resultSource, resultSource != source {
            result = nil
            library = nil
            self.resultSource = nil
        }
        return source
    }
}

/// 重复歌曲页的文案（纯函数，可单测）。可空字段显示"未知"，不当作 0。
nonisolated enum DuplicateTracksText {
    static func summary(_ result: DuplicateTracksResult) -> String {
        String(localized: "找到 \(result.groupCount) 组可能重复的歌曲（共 \(result.trackCount) 首）")
    }

    static func sectionTitle(_ kind: DuplicateKind, groupCount: Int) -> String {
        switch kind {
        case .sameRecording: String(localized: "同一录音（\(groupCount) 组）")
        case .possibleDuplicate: String(localized: "可能重复（\(groupCount) 组）")
        }
    }

    static func sectionNote(_ kind: DuplicateKind) -> String {
        switch kind {
        case .sameRecording: String(localized: "ISRC 相同，通常是同一录音收在不同专辑里，如原专辑与精选集。")
        case .possibleDuplicate: String(localized: "标题、艺人相同且时长相近；没有 ISRC 可比对，请自行确认。")
        }
    }

    static var deletionNote: String {
        String(localized: "MusicMate 不会删除资料库里的歌曲。要删除重复项，请在“音乐”App 中操作。")
    }

    /// "3:05"；未知（nil、非正数）为"时长未知"。
    static func duration(_ seconds: TimeInterval?) -> String {
        guard let seconds, seconds.isFinite, seconds > 0 else { return String(localized: "时长未知") }
        return NowPlayingTimeFormatter.string(from: seconds)
    }

    /// 行尾三行：时长；播放次数（0 次"未播放过"）；加入时间。专辑在行的副标题里。
    static func attributeLines(for track: TrackItem, formatter: LibraryAttributeFormatter = LibraryAttributeFormatter()) -> [String] {
        [duration(track.duration), formatter.playCount(track.playCount), formatter.dateAdded(track.libraryAddedDate)]
    }

    /// VoiceOver 的补充说明（行的 accessibilityLabel 已含标题、艺人、专辑）。
    static func accessibilityDescription(for track: TrackItem, formatter: LibraryAttributeFormatter = LibraryAttributeFormatter()) -> String {
        let durationText = track.duration.map { $0.isFinite && $0 > 0 } == true
            ? String(localized: "时长 \(duration(track.duration))")
            : duration(track.duration)
        return [durationText, formatter.playCount(track.playCount), formatter.dateAdded(track.libraryAddedDate)]
            .joined(separator: String(localized: "，"))
    }
}
