import Foundation
import Testing
@testable import MusicMateCore

struct TrackRefTests {
    private func ref(library: String? = nil, catalog: String? = nil, isrc: String? = nil) throws -> TrackRef {
        try #require(TrackRef(libraryId: library, catalogId: catalog, isrc: isrc))
    }

    // MARK: - 构造与 ISRC 规范化

    @Test func initRequiresAtLeastOneValidID() {
        #expect(TrackRef() == nil)
        #expect(TrackRef(libraryId: "  ", catalogId: "\n\t", isrc: "") == nil)
        // 唯一给出的 ID 是不合法的 ISRC：视为缺失
        #expect(TrackRef(catalogId: " ", isrc: "not-an-isrc") == nil)
    }

    @Test func initTrimsIDsAndDropsBlankOnes() throws {
        let trackRef = try ref(library: " i.AbC123 \n", catalog: "   ")
        #expect(trackRef.libraryId == "i.AbC123")
        #expect(trackRef.catalogId == nil)
        #expect(trackRef.isrc == nil)
    }

    @Test(arguments: [
        ("USAB12600001", "USAB12600001"),
        ("us-ab1-26-00001", "USAB12600001"),
        (" US AB1 26 00001 ", "USAB12600001"),
        ("gb\u{2010}x9z\u{2010}25\u{2010}12345", "GBX9Z2512345"),
    ])
    func isrcIsNormalized(raw: String, expected: String) throws {
        #expect(try ref(isrc: raw).isrc == expected)
    }

    @Test(arguments: [
        "USAB1260001",    // 11 位
        "USAB126000012",  // 13 位
        "1SAB12600001",   // 国家码含数字
        "US_B12600001",   // 登记者码含非法字符
        "USAB1260000X",   // 后 7 位含字母
        "ÜSAB12600001",   // 非 ASCII
        "ßAB12600001",    // 非 ASCII：若先大写会变成合法的 "SSAB12600001"
    ])
    func invalidISRCIsDiscarded(raw: String) throws {
        #expect(TrackRef(isrc: raw) == nil)
        let trackRef = try ref(catalog: "1440857781", isrc: raw)
        #expect(trackRef.isrc == nil)
        #expect(trackRef.catalogId == "1440857781")
    }

    // MARK: - match

    @Test func sameISRCMeansSameEvenIfCatalogIdsDiffer() throws {
        let a = try ref(catalog: "100", isrc: "USAB12600001")
        let b = try ref(catalog: "200", isrc: "us-ab1-26-00001")
        #expect(a.match(b) == .same)
        #expect(b.match(a) == .same)
    }

    @Test func differentISRCMeansDifferentEvenIfCatalogIdsMatch() throws {
        let a = try ref(catalog: "100", isrc: "USAB12600001")
        let b = try ref(catalog: "100", isrc: "USAB12600002")
        #expect(a.match(b) == .different)
    }

    @Test func fallsBackToCatalogIdWhenOneSideLacksISRC() throws {
        let a = try ref(library: "i.a", catalog: "100", isrc: "USAB12600001")
        let sameCatalog = try ref(library: "i.b", catalog: "100")
        let otherCatalog = try ref(library: "i.a", catalog: "200")
        #expect(a.match(sameCatalog) == .same)
        #expect(sameCatalog.match(a) == .same)
        // catalogId 已决定结果，libraryId 相同也不再参与
        #expect(a.match(otherCatalog) == .different)
    }

    @Test func fallsBackToLibraryIdWhenNoCommonISRCOrCatalogId() throws {
        let a = try ref(library: "i.a", isrc: "USAB12600001")
        let sameLibrary = try ref(library: "i.a", catalog: "100")
        let otherLibrary = try ref(library: "i.b", catalog: "100")
        #expect(a.match(sameLibrary) == .same)
        #expect(a.match(otherLibrary) == .different)
    }

    @Test func undeterminedWithoutCommonIDKind() throws {
        let library = try ref(library: "i.a")
        let catalog = try ref(catalog: "100")
        let isrcOnly = try ref(isrc: "USAB12600001")
        let libraryAndCatalog = try ref(library: "i.a", catalog: "100")
        #expect(library.match(catalog) == .undetermined)
        #expect(isrcOnly.match(libraryAndCatalog) == .undetermined)
    }

    // MARK: - preferredKey / merged

    @Test func preferredKeyFollowsPriority() throws {
        #expect(try ref(library: "i.a", catalog: "100", isrc: "us-ab1-26-00001").preferredKey == "isrc:USAB12600001")
        #expect(try ref(library: "i.a", catalog: "100").preferredKey == "catalog:100")
        #expect(try ref(library: "i.a").preferredKey == "library:i.a")
    }

    @Test func mergedFillsMissingIDsPreferringOwnValues() throws {
        let libraryOnly = try ref(library: "i.a")
        let full = try ref(library: "i.b", catalog: "100", isrc: "USAB12600001")

        let merged = libraryOnly.merged(with: full)
        #expect(merged.libraryId == "i.a")
        #expect(merged.catalogId == "100")
        #expect(merged.isrc == "USAB12600001")

        #expect(full.merged(with: libraryOnly) == full)
    }

    // MARK: - Codable

    @Test func codableRoundTripOmitsMissingIDs() throws {
        let original = try ref(catalog: "100", isrc: "USAB12600001")
        let data = try JSONFileStore.makeEncoder().encode(original)
        #expect(String(decoding: data, as: UTF8.self) == #"{"catalogId":"100","isrc":"USAB12600001"}"#)
        #expect(try JSONFileStore.makeDecoder().decode(TrackRef.self, from: data) == original)
    }

    @Test func decodingNormalizesLikeInit() throws {
        let json = #"{"libraryId":" i.a ","catalogId":"  ","isrc":"us-ab1-26-00001"}"#
        let decoded = try JSONDecoder().decode(TrackRef.self, from: Data(json.utf8))
        let expected = try ref(library: "i.a", isrc: "USAB12600001")
        #expect(decoded == expected)
    }

    @Test func decodingDropsInvalidISRCWhenAnotherIDExists() throws {
        let json = #"{"catalogId":"100","isrc":"bad"}"#
        let decoded = try JSONDecoder().decode(TrackRef.self, from: Data(json.utf8))
        #expect(decoded.isrc == nil)
        #expect(decoded.catalogId == "100")
    }

    @Test(arguments: [
        "{}",
        #"{"libraryId":"  ","catalogId":""}"#,
        #"{"isrc":"not-an-isrc"}"#,
        #"{"catalogId":null}"#,
    ])
    func decodingWithoutValidIDThrows(json: String) {
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(TrackRef.self, from: Data(json.utf8))
        }
    }
}
