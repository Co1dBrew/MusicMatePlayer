import Foundation
import Testing
@testable import MusicMateCore

struct ProEntitlementTests {
    @Test func noneIsNotProAndNeverVerified() {
        let none = ProEntitlement.none
        #expect(!none.isPro)
        #expect(none.lastVerifiedAt == nil)
    }

    @Test func codableRoundTripWithVerificationDate() throws {
        // 2027-01-15T08:00:00Z；ISO 8601 只存到秒
        let entitlement = ProEntitlement(isPro: true, lastVerifiedAt: Date(timeIntervalSince1970: 1_800_000_000))
        let data = try JSONFileStore.makeEncoder().encode(entitlement)
        #expect(String(decoding: data, as: UTF8.self) == #"{"isPro":true,"lastVerifiedAt":"2027-01-15T08:00:00Z"}"#)
        #expect(try JSONFileStore.makeDecoder().decode(ProEntitlement.self, from: data) == entitlement)
    }

    @Test func neverVerifiedOmitsDate() throws {
        let data = try JSONFileStore.makeEncoder().encode(ProEntitlement.none)
        #expect(String(decoding: data, as: UTF8.self) == #"{"isPro":false}"#)
        #expect(try JSONFileStore.makeDecoder().decode(ProEntitlement.self, from: data) == ProEntitlement.none)
    }
}
