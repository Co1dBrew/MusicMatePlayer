import AVFAudio
import Foundation
import MusicMateCore
import Observation
import ShazamKit

// MARK: - 结果与抽象

/// 听歌识曲识别出的歌曲。
nonisolated struct RecognizedSong: Hashable, Sendable {
    var title: String
    var artistName: String
    var artworkURL: URL?
    /// 识别结果带的流派名（ShazamKit `SHMediaItem.genres`）；没有为空。写进识曲记录（`RecognitionHistoryEntry.genreNames`）。
    var genreNames: [String]
    /// 可播放、可收藏的曲目（识别结果带 Apple Music 曲库 ID 或 ISRC 时才有）。
    var track: TrackItem?

    init(
        title: String,
        artistName: String,
        artworkURL: URL? = nil,
        catalogID: String? = nil,
        isrc: String? = nil,
        genreNames: [String] = []
    ) {
        self.title = title
        self.artistName = artistName
        self.artworkURL = artworkURL
        self.genreNames = genreNames
        track = TrackRef(catalogId: catalogID, isrc: isrc).map { ref in
            TrackItem(
                id: "recognized:" + ref.preferredKey,
                ref: ref,
                title: title,
                artistName: artistName,
                artwork: artworkURL.map { .url($0) },
                genreNames: genreNames,
                source: .catalog
            )
        }
    }

    /// 假数据识别器用：歌名、艺人与流派取自曲目。
    init(track: TrackItem) {
        title = track.title
        artistName = track.artistName
        artworkURL = nil
        genreNames = track.genreNames
        self.track = track
    }
}

nonisolated enum MusicRecognitionError: Error, Hashable, Sendable {
    /// 用户没有允许使用麦克风。
    case microphoneDenied
    /// 识别失败（网络、服务不可用等）；关联值只含错误码。
    case failed(String)
}

/// 一次识别的最小抽象（实时实现 `ShazamMusicRecognizer`，单测与假数据注入假的）。
@MainActor
protocol MusicRecognizing: AnyObject {
    /// 听一段周围的声音并识别；没有匹配返回 nil。被 `cancel()` 打断时抛 `CancellationError`。
    func recognize() async throws -> RecognizedSong?
    func cancel()
}

// MARK: - 服务

/// 听歌识曲的状态（悬浮按钮与识别面板读它）。
///
/// - 只在用户点按后才开始听；一次识别结束（匹配、没有匹配、失败、取消）即停止使用麦克风。
/// - 声音由 ShazamKit 在设备上转成识别特征再去匹配，本 App 不保存、不上传录音。
/// - 识别成功时把结果交给 `onMatched`（App 里写进本机识曲记录，“记录搜索与识曲记录”关闭时不写）。
/// - 用的是麦克风，识别的是周围环境里的音乐（不是本 App 自己正在播放的队列）。
@MainActor
@Observable
final class MusicRecognitionService {
    nonisolated enum Phase: Hashable, Sendable {
        case idle
        case listening
        case matched(RecognizedSong)
        case noMatch
        case microphoneDenied
        case failed
    }

    private(set) var phase: Phase = .idle

    @ObservationIgnored private var recognizer: any MusicRecognizing
    @ObservationIgnored private let log: AppLog
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private let onMatched: (@MainActor (RecognizedSong) -> Void)?

    init(recognizer: any MusicRecognizing, log: AppLog, onMatched: (@MainActor (RecognizedSong) -> Void)? = nil) {
        self.recognizer = recognizer
        self.log = log
        self.onMatched = onMatched
    }

    /// 开始一次识别（正在听时不重复开始）。
    func start() {
        guard phase != .listening else { return }
        generation += 1
        let generation = generation
        phase = .listening
        log.info(.music, "recognition started")
        let recognizer = recognizer
        task = Task { [weak self] in
            let outcome: Phase
            do {
                outcome = try await recognizer.recognize().map(Phase.matched) ?? .noMatch
            } catch MusicRecognitionError.microphoneDenied {
                outcome = .microphoneDenied
            } catch is CancellationError {
                return
            } catch {
                self?.log.error(.music, "recognition failed: \(AppLog.code(of: error))")
                outcome = .failed
            }
            guard let self, generation == self.generation else { return }
            self.phase = outcome
            self.log.info(.music, "recognition finished: \(Self.logName(outcome))")
            if case .matched(let song) = outcome { self.onMatched?(song) }
        }
    }

    /// 停止正在进行的识别并回到空闲（关闭面板时调用）。
    func reset() {
        generation += 1
        if phase == .listening { recognizer.cancel() }
        task?.cancel()
        task = nil
        phase = .idle
    }

    /// 等进行中的识别结束（单测用）。
    func waitUntilFinished() async {
        await task?.value
    }

    #if DEBUG_PANEL
    /// 调试面板切换假数据 / 真实数据时换识别器（先停掉进行中的识别）。
    func replaceRecognizer(_ recognizer: any MusicRecognizing) {
        reset()
        self.recognizer = recognizer
    }
    #endif

    private nonisolated static func logName(_ phase: Phase) -> String {
        switch phase {
        case .idle: "idle"
        case .listening: "listening"
        case .matched: "matched"
        case .noMatch: "noMatch"
        case .microphoneDenied: "microphoneDenied"
        case .failed: "failed"
        }
    }
}

// MARK: - ShazamKit 实现

/// 用 ShazamKit 的 `SHManagedSession` 识别：会话自己开麦克风、生成特征并匹配 Shazam 曲库。
/// 需要在开发者后台给 App ID 开启 ShazamKit 服务，以及 `NSMicrophoneUsageDescription`。真机行为待验证。
@MainActor
final class ShazamMusicRecognizer: MusicRecognizing {
    private var session: SHManagedSession?

    func recognize() async throws -> RecognizedSong? {
        guard await AVAudioApplication.requestRecordPermission() else {
            throw MusicRecognitionError.microphoneDenied
        }
        try Task.checkCancellation()
        let session = SHManagedSession()
        self.session = session
        defer {
            session.cancel()
            if self.session === session { self.session = nil }
        }
        let result = await session.result()
        try Task.checkCancellation()
        switch result {
        case .match(let match):
            guard let item = match.mediaItems.first else { return nil }
            return RecognizedSong(
                title: item.title ?? String(localized: "未知歌曲"),
                artistName: item.artist ?? "",
                artworkURL: item.artworkURL,
                catalogID: item.appleMusicID,
                isrc: item.isrc,
                genreNames: item.genres
            )
        case .noMatch:
            return nil
        case .error(let error, _):
            throw MusicRecognitionError.failed(AppLog.code(of: error))
        }
    }

    func cancel() {
        session?.cancel()
    }
}

#if DEBUG_PANEL
/// 假数据用的识别器：等一小会儿后给出指定的歌（不使用麦克风）。
@MainActor
final class MockMusicRecognizer: MusicRecognizing {
    private let delay: Duration
    private let song: @MainActor () async -> RecognizedSong?

    init(delay: Duration = .seconds(2), song: @escaping @MainActor () async -> RecognizedSong?) {
        self.delay = delay
        self.song = song
    }

    func recognize() async throws -> RecognizedSong? {
        try await Task.sleep(for: delay)
        return await song()
    }

    func cancel() {}
}
#endif
