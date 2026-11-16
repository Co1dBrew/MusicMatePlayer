import Foundation
import MusicMateCore
import Testing
@testable import MusicMate

@MainActor
private final class FakeRecognizer: MusicRecognizing {
    var result: Result<RecognizedSong?, any Error> = .success(nil)
    var holds = false
    private(set) var cancelCount = 0
    private(set) var callCount = 0
    private var held: CheckedContinuation<Void, Never>?

    func recognize() async throws -> RecognizedSong? {
        callCount += 1
        if holds {
            await withCheckedContinuation { held = $0 }
            try Task.checkCancellation()
        }
        return try result.get()
    }

    func cancel() {
        cancelCount += 1
        held?.resume()
        held = nil
    }
}

@MainActor
struct MusicRecognitionServiceTests {
    private let recognizer = FakeRecognizer()

    private func makeService() -> MusicRecognitionService {
        MusicRecognitionService(recognizer: recognizer, log: AppLog())
    }

    @Test func reportsMatchNoMatchAndFailures() async {
        let service = makeService()
        let song = RecognizedSong(title: "银河来信", artistName: "林间信号", catalogID: "123")
        #expect(song.track?.ref.catalogId == "123")

        recognizer.result = .success(song)
        service.start()
        #expect(service.phase == .listening)
        await service.waitUntilFinished()
        #expect(service.phase == .matched(song))

        recognizer.result = .success(nil)
        service.start()
        await service.waitUntilFinished()
        #expect(service.phase == .noMatch)

        recognizer.result = .failure(MusicRecognitionError.microphoneDenied)
        service.start()
        await service.waitUntilFinished()
        #expect(service.phase == .microphoneDenied)

        recognizer.result = .failure(MusicRecognitionError.failed("x"))
        service.start()
        await service.waitUntilFinished()
        #expect(service.phase == .failed)
    }

    @Test func resetStopsListeningAndIgnoresTheLateResult() async {
        let service = makeService()
        recognizer.holds = true
        recognizer.result = .success(RecognizedSong(title: "A", artistName: "B", catalogID: "1"))
        service.start()
        service.start() // 正在听时不重复开始
        await Task.yield()
        #expect(recognizer.callCount == 1)

        service.reset()
        #expect(service.phase == .idle)
        #expect(recognizer.cancelCount == 1)
        await Task.yield()
        await Task.yield()
        #expect(service.phase == .idle)
    }

    @Test func songsWithoutIdentifiersCannotBePlayedOrSaved() {
        #expect(RecognizedSong(title: "A", artistName: "B").track == nil)
        #expect(RecognizedSong(title: "A", artistName: "B", isrc: "USAB12600001").track?.ref.isrc == "USAB12600001")
    }
}

// MARK: - 识曲记录

/// 可拨动的“记录搜索与识曲记录”开关。
@MainActor
private final class SignalsSwitch {
    var isOn = true
}

extension MusicRecognitionServiceTests {
    @Test func matchedResultIsWrittenToRecognitionHistory() async {
        let toggle = SignalsSwitch()
        let date = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let directory = URL.temporaryDirectory.appending(path: "MusicRecognitionServiceTests/\(UUID().uuidString)", directoryHint: .isDirectory)
        let history = RecognitionHistoryStore(store: JSONFileStore(directory: directory), log: AppLog(), now: { date }, isEnabled: { toggle.isOn })
        // 与 AppEnvironment 的接法相同：识别成功 → `RecognitionHistoryStore.record(_:)`。
        let service = MusicRecognitionService(recognizer: recognizer, log: AppLog(), onMatched: { history.record($0) })

        recognizer.result = .success(RecognizedSong(title: "银河来信", artistName: "林间信号", catalogID: "123", isrc: "USAB12600001"))
        service.start()
        await service.waitUntilFinished()
        #expect(history.entries == [RecognitionHistoryEntry(
            title: "银河来信", artistName: "林间信号", track: TrackRef(catalogId: "123", isrc: "USAB12600001"), date: date
        )])

        // 没有匹配、失败都不记；开关关闭时匹配了也不记。
        recognizer.result = .success(nil)
        service.start()
        await service.waitUntilFinished()
        recognizer.result = .failure(MusicRecognitionError.failed("test"))
        service.start()
        await service.waitUntilFinished()
        toggle.isOn = false
        recognizer.result = .success(RecognizedSong(title: "夜航", artistName: "林间信号"))
        service.start()
        await service.waitUntilFinished()
        #expect(service.phase == .matched(RecognizedSong(title: "夜航", artistName: "林间信号")))
        #expect(history.count == 1)
    }
}
