import Foundation
import Testing
@testable import MusicMate

struct PlayerErrorTests {
    private static let allErrors: [PlayerError] = [
        .notAuthorized, .subscriptionRequired, .notPlayable, .network, .queueEmpty, .unknown("X#1"),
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
}
