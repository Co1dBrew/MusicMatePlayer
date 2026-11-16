import Foundation
import Testing
@testable import MusicMateCore

struct AppPreferencesTests {
    private func decode(_ json: String) throws -> AppPreferences {
        try JSONFileStore.makeDecoder().decode(AppPreferences.self, from: Data(json.utf8))
    }

    @Test func defaultValues() {
        let preferences = AppPreferences.default
        #expect(!preferences.hasCompletedOnboarding)
        #expect(!preferences.listeningLogEnabled)
        #expect(preferences.showsListeningLogInvite)
        #expect(AppPreferences() == AppPreferences.default)
    }

    // MARK: - 向前兼容解码

    @Test func emptyObjectDecodesToDefault() throws {
        #expect(try decode("{}") == AppPreferences.default)
    }

    @Test func missingFieldsFallBackToDefaults() throws {
        let preferences = try decode(#"{"hasCompletedOnboarding":true}"#)
        #expect(preferences == AppPreferences(hasCompletedOnboarding: true))
    }

    @Test func mismatchedTypesNullsAndExtraKeysFallBackToDefaults() throws {
        // showsListeningLogInvite 给的是字符串 "false"：类型不符，回退默认值 true
        let preferences = try decode(
            #"{"hasCompletedOnboarding":"yes","listeningLogEnabled":null,"showsListeningLogInvite":"false","futureField":1}"#
        )
        #expect(preferences == AppPreferences.default)
    }

    @Test func nonObjectFailsDecoding() {
        #expect(throws: DecodingError.self) {
            try decode("[]")
        }
    }

    // MARK: - 编码

    @Test func codableRoundTrip() throws {
        let preferences = AppPreferences(
            hasCompletedOnboarding: true,
            listeningLogEnabled: true,
            showsListeningLogInvite: false,
            recommendationSignalsEnabled: true,
            hasShownPersonalizationInvite: true
        )
        let data = try JSONFileStore.makeEncoder().encode(preferences)
        #expect(
            String(decoding: data, as: UTF8.self)
                == #"{"hasCompletedOnboarding":true,"hasShownPersonalizationInvite":true,"listeningLogEnabled":true,"#
                + #""recommendationSignalsEnabled":true,"showsListeningLogInvite":false}"#
        )
        #expect(try JSONFileStore.makeDecoder().decode(AppPreferences.self, from: data) == preferences)
    }

    /// 旧版本存的 JSON 没有"猜你喜欢"的两个键：照常解码，两项取默认值（关闭 / 未弹过）。
    @Test func decodesLegacyJSONWithoutPersonalizationKeys() throws {
        let legacy = #"{"hasCompletedOnboarding":true,"listeningLogEnabled":true,"showsListeningLogInvite":false}"#
        let decoded = try JSONFileStore.makeDecoder().decode(AppPreferences.self, from: Data(legacy.utf8))
        #expect(decoded == AppPreferences(hasCompletedOnboarding: true, listeningLogEnabled: true, showsListeningLogInvite: false))
        #expect(!decoded.recommendationSignalsEnabled)
        #expect(!decoded.hasShownPersonalizationInvite)
    }
}
