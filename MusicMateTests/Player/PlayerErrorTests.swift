import Foundation
import Testing
@testable import MusicMate

struct PlayerErrorTests {
    private static let allErrors: [PlayerError] = [
        .notAuthorized, .subscriptionRequired, .notPlayable, .network, .queueEmpty, .unknown("X#1"),
        .streamQueueNotEditable("猜你喜欢"), .streamExhausted,
    ]

    @Test func recoveryActions() {
        #expect(PlayerError.notAuthorized.recoveryAction == .openSettings)
        #expect(PlayerError.subscriptionRequired.recoveryAction == .showSubscriptionOffer)
        #expect(PlayerError.network.recoveryAction == .retry)
        #expect(PlayerError.unknown("X#1").recoveryAction == .retry)
        #expect(PlayerError.notPlayable.recoveryAction == PlayerError.RecoveryAction.none)
        #expect(PlayerError.queueEmpty.recoveryAction == PlayerError.RecoveryAction.none)
    }

    @Test(arguments: allErrors)
    func everyErrorHasCopy(_ error: PlayerError) {
        #expect(error.errorDescription?.isEmpty == false)
        #expect(error.recoverySuggestion?.isEmpty == false)
        #expect((error as any Error).localizedDescription == error.errorDescription)
        #expect(!error.logCode.isEmpty)
    }

    @Test func unknownCarriesOnlyTheCode() {
        let error = PlayerError.unknown("MPErrorDomain#0")
        #expect(error.errorDescription?.contains("MPErrorDomain#0") == true)
        #expect(error.logCode == "unknown(MPErrorDomain#0)")
    }

    @Test func mapsDataErrors() {
        #expect(PlayerError.from(.notAuthorized) == .notAuthorized)
        #expect(PlayerError.from(.network) == .network)
        #expect(PlayerError.from(.unavailable) == .network)
        #expect(PlayerError.from(.notFound) == .notPlayable)
        #expect(PlayerError.from(.cancelled) == nil)
        #expect(PlayerError.from(.unknown("api.500.x")) == .unknown("api.500.x"))
    }

    @Test func queueEditErrorsHaveCopy() {
        #expect(QueueEditError.entryNotFound.errorDescription?.isEmpty == false)
        #expect(QueueEditError.cannotRemoveCurrentEntry.errorDescription?.isEmpty == false)
    }

    // MARK: 提示框文案（电台 vs 歌曲）

    @Test func stationSubscriptionCopyDiffersFromSongCopy() {
        let station = StationItem(id: "ra.test", name: "测试电台")
        let song = PlayerError.subscriptionRequired.message(station: nil)
        #expect(song.title == PlayerError.subscriptionRequired.errorDescription)
        #expect(song.title == "播放这首歌需要 Apple Music 订阅")
        #expect(song.suggestion == PlayerError.subscriptionRequired.recoverySuggestion)

        let radio = PlayerError.subscriptionRequired.message(station: station)
        #expect(radio.title == "播放电台需要 Apple Music 订阅")
        #expect(radio.suggestion?.contains("电台") == true)
        #expect(radio.title != song.title)
        // 恢复操作不变：都给订阅页
        #expect(radio.recoveryAction == .showSubscriptionOffer)
        #expect(song.recoveryAction == .showSubscriptionOffer)
        // 原错误的文案本身不变
        #expect(PlayerError.subscriptionRequired.errorDescription == "播放这首歌需要 Apple Music 订阅")
    }

    @Test(arguments: allErrors.filter { $0 != .subscriptionRequired } + [.stationQueueNotEditable])
    func otherStationErrorsKeepTheirCopy(_ error: PlayerError) {
        let message = error.message(station: StationItem(id: "ra.test", name: "测试电台"))
        #expect(message.title == error.errorDescription)
        #expect(message.suggestion == error.recoverySuggestion)
        #expect(message.recoveryAction == error.recoveryAction)
        #expect(message == PlayerErrorMessage(error: error))
    }
}
