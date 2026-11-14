#if DEBUG_PANEL
import Foundation
import MusicMateCore

// MARK: - 结果模型

/// API 能力矩阵探测的步骤（按运行顺序）。
nonisolated enum PlaylistCapabilityStep: String, CaseIterable, Codable, Hashable, Sendable {
    case createPlaylist
    case appendItem
    case editItems
    case reorderItems
    case editDetails

    var title: String {
        switch self {
        case .createPlaylist: "createPlaylist 创建（带 1 首歌）"
        case .appendItem: "add(_:to:) 追加"
        case .editItems: "edit(_:items:) 替换还是追加"
        case .reorderItems: "edit(_:items:) 反序重排"
        case .editDetails: "edit 改名 / 描述"
        }
    }
}

/// 一步的结果。
nonisolated enum PlaylistCapabilityOutcome: String, Codable, Hashable, Sendable {
    case supported
    case unsupported
    case failed
    case skipped

    var title: String {
        switch self {
        case .supported: "支持"
        case .unsupported: "不支持"
        case .failed: "失败"
        case .skipped: "未运行"
        }
    }
}

/// 结果表的一行：操作 / 结果 / 说明（失败时附错误）。
nonisolated struct PlaylistCapabilityResult: Codable, Hashable, Sendable, Identifiable {
    var step: PlaylistCapabilityStep
    var outcome: PlaylistCapabilityOutcome
    var note: String
    var error: String?

    var id: PlaylistCapabilityStep { step }
}

/// `edit(_:items:)` 对歌单原有条目的处理方式。
nonisolated enum PlaylistEditItemsBehavior: String, Codable, Hashable, Sendable {
    case replaces
    case appends
    case unknown

    var title: String {
        switch self {
        case .replaces: "替换"
        case .appends: "追加"
        case .unknown: "无法判断"
        }
    }
}

/// 反序 items 再 edit 后读回的情况。
nonisolated enum PlaylistReorderBehavior: Hashable, Sendable {
    /// 读回顺序与传入一致：能重排。
    case followsOrder
    /// 传入的条目接在原有条目后面：不能重排。
    case appended
    /// 条目一致，但顺序没按传入。
    case orderIgnored
    /// 读回对不上，或修改前已是这个顺序，无从判断。
    case inconclusive
}

/// 1.1 智能歌单同步走哪个分支（FR-LIB-03）。
nonisolated enum PlaylistSyncRecommendation: String, Codable, Hashable, Sendable {
    /// 分支 A：`edit(_:items:)` 整体替换歌单内容。
    case branchA
    /// 分支 B：只能往歌单里追加。
    case branchB
    case undetermined

    var title: String {
        switch self {
        case .branchA: "推荐同步分支 A（替换）"
        case .branchB: "推荐同步分支 B（追加）"
        case .undetermined: "无法判定"
        }
    }
}

/// 一次探测的报告（存在 JSONFileStore，可导出）。
nonisolated struct PlaylistCapabilityReport: Codable, Hashable, Sendable {
    var date: Date
    /// 运行环境（版本、构建配置、系统、真机 / 模拟器）。
    var context: String
    /// 测试歌单现在的名称（改名成功后是新名称）；nil = 没有创建。
    var playlistName: String?
    var results: [PlaylistCapabilityResult]
    var editItemsBehavior: PlaylistEditItemsBehavior?
    var recommendation: PlaylistSyncRecommendation
    /// 没能跑完时的总原因（模拟器、未授权、资料库没有歌曲、创建失败等）。
    var failureReason: String?

    func result(for step: PlaylistCapabilityStep) -> PlaylistCapabilityResult? {
        results.first { $0.step == step }
    }

    /// 本地时间 `yyyy-MM-dd HH:mm:ss`（歌单名称与报告共用）。
    static func timestamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter.string(from: date)
    }

    var exportText: String {
        var lines = [
            "MusicMate 歌单写入能力矩阵（M0 / FR-LIB-03）",
            "时间：\(Self.timestamp(date))",
            "环境：\(context)",
        ]
        if let playlistName {
            lines.append("测试歌单：\(playlistName)（App 无法删除，请在“音乐”App 里手动删除）")
        }
        if let failureReason {
            lines.append("未完成原因：\(failureReason)")
        }
        lines.append("edit(_:items:) 语义：\(editItemsBehavior?.title ?? "未测出")")
        lines.append("结论：\(recommendation.title)")
        lines.append("")
        lines.append("| 操作 | 结果 | 说明 |")
        lines.append("| --- | --- | --- |")
        for result in results {
            var note = result.note
            if let error = result.error { note += "；错误：\(error)" }
            lines.append("| \(result.step.title) | \(result.outcome.title) | \(note) |")
        }
        return lines.joined(separator: "\n")
    }
}

extension StoreKey {
    /// 调试面板最近一次 API 能力矩阵报告（只在 DEBUG_PANEL 构建里读写）。
    nonisolated static let playlistCapabilityReport = StoreKey(rawValue: "debugPlaylistCapabilityReport")
}

// MARK: - 判定（纯函数）

nonisolated enum PlaylistCapabilityVerdict {
    /// `add(_:to:)` 后读回：恰好多了追加的这一首 → 追加成功。
    static func appendWorked(before: [String], added: String, after: [String]) -> Bool {
        after.count == before.count + 1 && after.sorted() == (before + [added]).sorted()
    }

    /// `edit(_:items:)` 后读回：只剩传入的条目 → 替换；原有条目加上传入的条目 → 追加。
    /// 修改前为空或没传条目时两者无法区分。不看顺序（顺序由重排一步判断）。
    static func editBehavior(before: [String], sent: [String], after: [String]) -> PlaylistEditItemsBehavior {
        guard !before.isEmpty, !sent.isEmpty else { return .unknown }
        if after.sorted() == sent.sorted() { return .replaces }
        if after.sorted() == (before + sent).sorted() { return .appends }
        return .unknown
    }

    /// 反序 items 再 edit 后读回：顺序与传入一致 → 能重排。
    static func reorderBehavior(before: [String], sent: [String], after: [String]) -> PlaylistReorderBehavior {
        guard sent.count > 1, before != sent else { return .inconclusive }
        if after == sent { return .followsOrder }
        if after == before + sent { return .appended }
        if after.sorted() == sent.sorted() { return .orderIgnored }
        return .inconclusive
    }

    /// 同步分支：创建失败 → 无法判定；edit 替换 → A；edit 追加 → B；
    /// edit 失败或无法判断时，`add(_:to:)` 能追加 → B，否则无法判定。
    static func recommend(
        createSucceeded: Bool,
        appendSupported: Bool,
        editItems: PlaylistEditItemsBehavior?
    ) -> PlaylistSyncRecommendation {
        guard createSucceeded else { return .undetermined }
        switch editItems {
        case .replaces?: return .branchA
        case .appends?: return .branchB
        case .unknown?, nil: return appendSupported ? .branchB : .undetermined
        }
    }
}

// MARK: - 资料库写入客户端（可注入）

nonisolated struct PlaylistProbeSong: Hashable, Sendable {
    var id: String
}

nonisolated struct PlaylistProbeHandle: Hashable, Sendable {
    var id: String
}

/// 从资料库读回的歌单：条目按歌单顺序，用探测歌曲的 ID 表示。
nonisolated struct PlaylistProbeContents: Hashable, Sendable {
    var name: String
    var description: String?
    var itemIDs: [String]
}

/// 探测用的资料库写入接口。实时实现 `LivePlaylistCapabilityClient` 直接调 MusicLibrary，单测注入假实现。
@MainActor
protocol PlaylistCapabilityClient: AnyObject {
    /// 不能运行的原因（模拟器、未授权）；nil = 可以运行。
    func unavailableReason() -> String?
    func librarySongs(limit: Int) async throws -> [PlaylistProbeSong]
    func createPlaylist(name: String, description: String, items: [PlaylistProbeSong]) async throws -> PlaylistProbeHandle
    func add(_ song: PlaylistProbeSong, to playlist: PlaylistProbeHandle) async throws
    func edit(_ playlist: PlaylistProbeHandle, items: [PlaylistProbeSong]) async throws
    func edit(_ playlist: PlaylistProbeHandle, name: String, description: String) async throws
    /// 重新从资料库读一次歌单（名称、描述、条目），不只信写入接口的返回值。
    func readBack(_ playlist: PlaylistProbeHandle) async throws -> PlaylistProbeContents
}

// MARK: - 探测流程

/// API 能力矩阵（PRD 14 节 M0、FR-LIB-03）：在资料库里建一个测试歌单，依次测创建、追加、
/// `edit(_:items:)` 是替换还是追加、能否重排、改名 / 描述，得出 1.1 同步走分支 A 还是 B。
/// 每次写入后都读回歌单再判断；某步失败不影响后面的独立步骤（创建失败则后面都不运行）。
struct PlaylistCapabilityProbe {
    static let namePrefix = "MusicMate 能力探测"
    static let initialDescription = "MusicMate 调试面板创建的测试歌单，可以删除。"
    /// 取资料库前几首歌：第 1 首建歌单，第 2 首追加，第 3 首测 edit（不够时复用第 1 首）。
    static let songLimit = 3

    let client: any PlaylistCapabilityClient

    static func playlistName(at date: Date) -> String {
        "\(namePrefix) \(PlaylistCapabilityReport.timestamp(date))"
    }

    func run(at date: Date = Date(), context: String) async -> PlaylistCapabilityReport {
        var report = PlaylistCapabilityReport(
            date: date,
            context: context,
            playlistName: nil,
            results: [],
            editItemsBehavior: nil,
            recommendation: .undetermined,
            failureReason: nil
        )
        let allSteps = PlaylistCapabilityStep.allCases

        if let reason = client.unavailableReason() {
            report.failureReason = reason
            report.results = Self.skipped(allSteps, note: reason)
            return report
        }

        let songs: [PlaylistProbeSong]
        do {
            songs = try await client.librarySongs(limit: Self.songLimit)
        } catch {
            report.failureReason = "读取资料库歌曲失败：\(Self.describe(error))"
            report.results = Self.skipped(allSteps, note: "没能读取资料库歌曲")
            return report
        }
        guard let first = songs.first else {
            report.failureReason = "资料库里没有歌曲，无法创建带歌曲的测试歌单。"
            report.results = Self.skipped(allSteps, note: "资料库里没有歌曲")
            return report
        }
        let second = songs.count > 1 ? songs[1] : first
        let editSong = songs.count > 2 ? songs[2] : first

        // 1. 创建（带 1 首资料库歌曲）
        let name = Self.playlistName(at: date)
        let playlist: PlaylistProbeHandle
        do {
            playlist = try await client.createPlaylist(name: name, description: Self.initialDescription, items: [first])
        } catch {
            let message = Self.describe(error)
            report.results.append(PlaylistCapabilityResult(step: .createPlaylist, outcome: .failed, note: "没有创建歌单，后续步骤不运行", error: message))
            report.results += Self.skipped(Array(allSteps.dropFirst()), note: "创建失败")
            report.failureReason = "创建歌单失败：\(message)"
            return report
        }
        report.playlistName = name
        var current: [String]
        do {
            current = try await client.readBack(playlist).itemIDs
            let note = current == [first.id] ? "已创建，读回 1 首" : "已创建，读回 \(current.count) 首（预期 1 首）"
            report.results.append(PlaylistCapabilityResult(step: .createPlaylist, outcome: .supported, note: note))
        } catch {
            current = []
            report.results.append(PlaylistCapabilityResult(step: .createPlaylist, outcome: .supported, note: "已创建，但读回失败", error: Self.describe(error)))
        }

        // 2. add(_:to:) 追加
        var appendSupported = false
        switch await perform(playlist, { try await client.add(second, to: playlist) }) {
        case let .readBack(contents):
            appendSupported = PlaylistCapabilityVerdict.appendWorked(before: current, added: second.id, after: contents.itemIDs)
            let note = appendSupported
                ? "读回 \(contents.itemIDs.count) 首，多了追加的 1 首"
                : "调用成功，但读回 \(contents.itemIDs.count) 首，没有多出追加的 1 首"
            report.results.append(PlaylistCapabilityResult(step: .appendItem, outcome: appendSupported ? .supported : .unsupported, note: note))
            current = contents.itemIDs
        case let .failed(note, error):
            report.results.append(PlaylistCapabilityResult(step: .appendItem, outcome: .failed, note: note, error: error))
            current = await latestItems(playlist, fallback: current)
        }

        // 3. edit(_:items:)：替换还是追加
        switch await perform(playlist, { try await client.edit(playlist, items: [editSong]) }) {
        case let .readBack(contents):
            let behavior = PlaylistCapabilityVerdict.editBehavior(before: current, sent: [editSong.id], after: contents.itemIDs)
            report.editItemsBehavior = behavior
            report.results.append(PlaylistCapabilityResult(
                step: .editItems,
                outcome: behavior == .unknown ? .unsupported : .supported,
                note: Self.editNote(behavior, before: current.count, after: contents.itemIDs.count)
            ))
            current = contents.itemIDs
        case let .failed(note, error):
            report.results.append(PlaylistCapabilityResult(step: .editItems, outcome: .failed, note: note, error: error))
            current = await latestItems(playlist, fallback: current)
        }

        // 4. 反序 items 再 edit：能否重排（与创建、追加时的顺序相反）
        if songs.count < 2 {
            report.results.append(PlaylistCapabilityResult(step: .reorderItems, outcome: .skipped, note: "资料库歌曲不足 2 首，无法测试重排"))
        } else {
            let reversed = [songs[1], songs[0]]
            switch await perform(playlist, { try await client.edit(playlist, items: reversed) }) {
            case let .readBack(contents):
                let behavior = PlaylistCapabilityVerdict.reorderBehavior(before: current, sent: reversed.map(\.id), after: contents.itemIDs)
                report.results.append(PlaylistCapabilityResult(
                    step: .reorderItems,
                    outcome: behavior == .followsOrder ? .supported : .unsupported,
                    note: Self.reorderNote(behavior, count: contents.itemIDs.count)
                ))
            case let .failed(note, error):
                report.results.append(PlaylistCapabilityResult(step: .reorderItems, outcome: .failed, note: note, error: error))
            }
        }

        // 5. edit 改名 / 描述
        let newName = name + "（已改名）"
        let newDescription = "MusicMate 能力探测：描述已修改"
        switch await perform(playlist, { try await client.edit(playlist, name: newName, description: newDescription) }) {
        case let .readBack(contents):
            let renamed = contents.name == newName
            let described = contents.description == newDescription
            if renamed { report.playlistName = newName }
            let note = switch (renamed, described) {
            case (true, true): "名称与描述都已更新"
            case (true, false): "名称已更新，描述读回不一致"
            case (false, true): "描述已更新，名称读回不一致"
            case (false, false): "调用成功，但名称与描述都没变"
            }
            report.results.append(PlaylistCapabilityResult(step: .editDetails, outcome: renamed || described ? .supported : .unsupported, note: note))
        case let .failed(note, error):
            report.results.append(PlaylistCapabilityResult(step: .editDetails, outcome: .failed, note: note, error: error))
        }

        report.recommendation = PlaylistCapabilityVerdict.recommend(
            createSucceeded: true,
            appendSupported: appendSupported,
            editItems: report.editItemsBehavior
        )
        return report
    }

    // MARK: 内部

    private enum WriteOutcome {
        case readBack(PlaylistProbeContents)
        case failed(note: String, error: String)
    }

    /// 写入后读回；写入失败与读回失败分开说明。
    private func perform(_ playlist: PlaylistProbeHandle, _ write: () async throws -> Void) async -> WriteOutcome {
        do {
            try await write()
        } catch {
            return .failed(note: "调用失败", error: Self.describe(error))
        }
        do {
            return .readBack(try await client.readBack(playlist))
        } catch {
            return .failed(note: "调用成功，但读回歌单失败", error: Self.describe(error))
        }
    }

    private func latestItems(_ playlist: PlaylistProbeHandle, fallback: [String]) async -> [String] {
        (try? await client.readBack(playlist).itemIDs) ?? fallback
    }

    static func skipped(_ steps: [PlaylistCapabilityStep], note: String) -> [PlaylistCapabilityResult] {
        steps.map { PlaylistCapabilityResult(step: $0, outcome: .skipped, note: note) }
    }

    private static func editNote(_ behavior: PlaylistEditItemsBehavior, before: Int, after: Int) -> String {
        switch behavior {
        case .replaces: "替换：原有 \(before) 首，读回 \(after) 首，只剩传入的条目"
        case .appends: "追加：原有 \(before) 首，读回 \(after) 首，传入的条目接在后面"
        case .unknown: "读回 \(after) 首（原有 \(before) 首），与替换、追加都对不上"
        }
    }

    private static func reorderNote(_ behavior: PlaylistReorderBehavior, count: Int) -> String {
        switch behavior {
        case .followsOrder: "读回顺序与传入的反序一致"
        case .appended: "传入的条目被追加到末尾（读回 \(count) 首），不能重排"
        case .orderIgnored: "条目一致，但顺序没有按传入"
        case .inconclusive: "读回 \(count) 首，与传入对不上，无法判断"
        }
    }

    /// 错误说明：类型与取值（如 `MusicKit.MusicLibrary.Error.permissionDenied`）加系统描述。
    nonisolated static func describe(_ error: any Error) -> String {
        let value = String(describing: error)
        let typeName = String(reflecting: type(of: error))
        let code = value.count <= 80 ? "\(typeName).\(value)" : AppLog.code(of: error)
        return "\(code)（\(error.localizedDescription)）"
    }
}
#endif
