import Foundation
import Testing
@testable import MusicMateCore

struct ActiveAppearanceTests {
    private func decode(_ json: String) throws -> ActiveAppearance {
        try JSONFileStore.makeDecoder().decode(ActiveAppearance.self, from: Data(json.utf8))
    }

    @Test func defaultValues() {
        let appearance = ActiveAppearance.default
        #expect(appearance.themeId == "app.musicmate.default")
        #expect(appearance.appearanceMode == .system)
        #expect(appearance.iconMode == .manual)
        #expect(appearance.selectedIconId == "default")
        #expect(ActiveAppearance() == ActiveAppearance.default)
    }

    // MARK: - 向前兼容解码

    @Test func emptyObjectDecodesToDefault() throws {
        #expect(try decode("{}") == ActiveAppearance.default)
    }

    @Test func missingFieldsFallBackToDefaults() throws {
        let appearance = try decode(#"{"themeId":"com.example.neon","iconMode":"followTheme"}"#)
        #expect(appearance == ActiveAppearance(themeId: "com.example.neon", iconMode: .followTheme))
    }

    @Test func unknownEnumValuesFallBackToDefaults() throws {
        let appearance = try decode(
            #"{"themeId":"com.example.neon","appearanceMode":"sepia","iconMode":"seasonal","selectedIconId":"neon"}"#
        )
        #expect(appearance.appearanceMode == .system)
        #expect(appearance.iconMode == .manual)
        #expect(appearance.themeId == "com.example.neon")
        #expect(appearance.selectedIconId == "neon")
    }

    @Test func mismatchedTypesNullsAndExtraKeysFallBackToDefaults() throws {
        let appearance = try decode(
            #"{"themeId":42,"appearanceMode":null,"iconMode":["manual"],"selectedIconId":null,"futureField":{"a":1}}"#
        )
        #expect(appearance == ActiveAppearance.default)
    }

    @Test func nonObjectFailsDecoding() {
        #expect(throws: DecodingError.self) {
            try decode("[]")
        }
    }

    // MARK: - 编码

    @Test func codableRoundTrip() throws {
        let appearance = ActiveAppearance(
            themeId: "com.example.neon",
            appearanceMode: .light,
            iconMode: .followTheme,
            selectedIconId: "neon"
        )
        let data = try JSONFileStore.makeEncoder().encode(appearance)
        #expect(
            String(decoding: data, as: UTF8.self)
                == #"{"appearanceMode":"light","iconMode":"followTheme","selectedIconId":"neon","themeId":"com.example.neon"}"#
        )
        #expect(try JSONFileStore.makeDecoder().decode(ActiveAppearance.self, from: data) == appearance)
    }
}
