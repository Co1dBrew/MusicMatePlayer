import CloudKit
import Foundation
import Testing
@testable import MusicMate

/// FR-SYNC-01 CloudKit 传输的纯函数：容器标识、错误与账户状态映射、记录 ID / 类型、CKRecord ↔ 同步记录、系统字段。
/// 不创建 CKContainer / CKSyncEngine（测试宿主不签名，没有 iCloud entitlement）。
struct CloudKitSyncTransportTests {
    private typealias Transport = CloudKitSyncTransport

    // MARK: 容器标识

    @Test func containerIdentifierFromInfoPlist() {
        let key = Transport.infoPlistKey
        #expect(Transport.containerIdentifier(infoDictionary: [key: " iCloud.com.example.musicmate\n"]) == "iCloud.com.example.musicmate")
        #expect(Transport.containerIdentifier(infoDictionary: [key: "iCloud.$(BUNDLE_ID_PREFIX).musicmate"]) == nil)
        #expect(Transport.containerIdentifier(infoDictionary: [key: "iCloud."]) == nil)
        #expect(Transport.containerIdentifier(infoDictionary: [key: "group.com.example.musicmate"]) == nil)
        #expect(Transport.containerIdentifier(infoDictionary: [key: 42]) == nil)
        #expect(Transport.containerIdentifier(infoDictionary: [:]) == nil)
        #expect(Transport.containerIdentifier(infoDictionary: nil) == nil)
    }

    @Test func appInfoPlistDeclaresExpandedContainerIdentifier() throws {
        let identifier = try #require(Transport.containerIdentifier(infoDictionary: Bundle.main.infoDictionary))
        #expect(identifier.hasSuffix(".musicmate"))
    }

    // MARK: 错误与账户状态

    @Test func mapsCloudKitErrors() {
        let cases: [(CKError.Code, SyncTransportError)] = [
            (.notAuthenticated, .unavailable(.noAccount)),
            (.quotaExceeded, .unavailable(.quotaExceeded)),
            (.networkUnavailable, .unavailable(.network)),
            (.networkFailure, .unavailable(.network)),
            (.managedAccountRestricted, .unavailable(.restricted)),
            (.accountTemporarilyUnavailable, .unavailable(.temporarilyUnavailable)),
            (.serviceUnavailable, .unavailable(.temporarilyUnavailable)),
            (.requestRateLimited, .unavailable(.temporarilyUnavailable)),
            (.zoneBusy, .unavailable(.temporarilyUnavailable)),
            (.invalidArguments, .other(code: "ck\(CKError.Code.invalidArguments.rawValue)")),
            (.serverRecordChanged, .other(code: "ck14")),
        ]
        for (code, expected) in cases {
            #expect(Transport.transportError(from: CKError(code)) == expected, "CKError code \(code.rawValue)")
        }
    }

    @Test func partialFailureTakesMostSevereInnerError() {
        let first = CKRecord.ID(recordName: "a", zoneID: Transport.zoneID)
        let second = CKRecord.ID(recordName: "b", zoneID: Transport.zoneID)
        let third = CKRecord.ID(recordName: "c", zoneID: Transport.zoneID)
        let mixed: [AnyHashable: any Error] = [
            first: CKError(.zoneBusy),
            second: CKError(.quotaExceeded),
            third: CKError(.serverRecordChanged),
        ]
        let error = CKError(.partialFailure, userInfo: [CKPartialErrorsByItemIDKey: mixed])
        #expect(Transport.transportError(from: error) == .unavailable(.quotaExceeded))

        let conflictsOnly: [AnyHashable: any Error] = [first: CKError(.serverRecordChanged)]
        let conflicts = CKError(.partialFailure, userInfo: [CKPartialErrorsByItemIDKey: conflictsOnly])
        #expect(Transport.transportError(from: conflicts) == .other(code: "ck14"))

        #expect(Transport.transportError(from: CKError(.partialFailure)) == .other(code: "ck2"))
    }

    @Test func nonCloudKitErrorsPassThrough() {
        #expect(Transport.transportError(from: SyncTransportError.unavailable(.network)) == .unavailable(.network))
        let other = NSError(domain: "Test", code: 7)
        #expect(Transport.transportError(from: other) == .other(code: "Test#7"))
    }

    @Test func mostSevereErrorWins() {
        #expect(Transport.mostSevere([]) == nil)
        #expect(Transport.mostSevere([.other(code: "x"), .unavailable(.network), .unavailable(.quotaExceeded)]) == .unavailable(.quotaExceeded))
        #expect(Transport.mostSevere([.unavailable(.temporarilyUnavailable), .unavailable(.noAccount)]) == .unavailable(.noAccount))
        #expect(Transport.mostSevere([.unavailable(.restricted), .unavailable(.quotaExceeded)]) == .unavailable(.restricted))
        #expect(Transport.mostSevere([.other(code: "ck9"), .other(code: "ck12")]) == .other(code: "ck12"))
    }

    @Test func mapsAccountStatus() {
        #expect(Transport.accountStatus(from: .available) == .available)
        #expect(Transport.accountStatus(from: .noAccount) == .unavailable(.noAccount))
        #expect(Transport.accountStatus(from: .restricted) == .unavailable(.restricted))
        #expect(Transport.accountStatus(from: .couldNotDetermine) == .unavailable(.temporarilyUnavailable))
        #expect(Transport.accountStatus(from: .temporarilyUnavailable) == .unavailable(.temporarilyUnavailable))
    }

    // MARK: 记录 ID 与类型

    @Test func recordIDsLiveInTheMusicMateZone() {
        let id = SyncRecordID(type: .smartRule, name: "rule-1F2E")
        let recordID = Transport.recordID(for: id)
        #expect(recordID.recordName == "rule-1F2E")
        #expect(recordID.zoneID.zoneName == "MusicMate")
        #expect(recordID.zoneID.ownerName == CKCurrentUserDefaultName)
        #expect(Transport.syncRecordID(for: recordID, recordType: "smartRule") == id)
        #expect(Transport.syncRecordID(for: recordID, recordType: "notAType") == nil)
        #expect(Transport.syncRecordID(for: CKRecord.ID(recordName: "rule-1F2E"), recordType: "smartRule") == nil)
    }

    @Test func recordTypesAreTheFixedRawValues() {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = write(Data([1]), in: directory)
        for type in SyncRecordType.allCases {
            let record = Transport.makeRecord(id: SyncRecordID(type: type, name: "\(type.rawValue)-x"), assetURL: url, systemFields: nil)
            #expect(record.recordType == type.rawValue)
        }
        #expect(SyncRecordType.playlist.rawValue == "playlist")
        #expect(SyncRecordType.smartRule.rawValue == "smartRule")
        #expect(SyncRecordType.playlistSync.rawValue == "playlistSync")
    }

    // MARK: CKRecord ↔ 同步记录

    @Test func payloadRoundTripsThroughAsset() throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let payload = Data("merged-state".utf8)
        let url = write(payload, in: directory)
        let id = SyncRecordID(type: .playlist, name: "playlist-ABC")

        let record = Transport.makeRecord(id: id, assetURL: url, systemFields: nil)
        #expect(record.recordID == Transport.recordID(for: id))
        #expect((record[Transport.payloadKey] as? CKAsset)?.fileURL == url)
        #expect(Transport.syncRecord(from: record) == SyncRecord(id: id, payload: payload))
    }

    @Test func recordsWithoutReadablePayloadAreIgnored() {
        let id = SyncRecordID(type: .playlist, name: "playlist-ABC")
        let empty = CKRecord(recordType: "playlist", recordID: Transport.recordID(for: id))
        #expect(Transport.syncRecord(from: empty) == nil)

        let missingFile = CKRecord(recordType: "playlist", recordID: Transport.recordID(for: id))
        missingFile[Transport.payloadKey] = CKAsset(fileURL: makeDirectory().appending(path: "missing.payload"))
        #expect(Transport.syncRecord(from: missingFile) == nil)

        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let unknownType = CKRecord(recordType: "Contact", recordID: Transport.recordID(for: id))
        unknownType[Transport.payloadKey] = CKAsset(fileURL: write(Data([1]), in: directory))
        #expect(Transport.syncRecord(from: unknownType) == nil)
    }

    @Test func systemFieldsRebuildTheSameRecord() throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let firstURL = write(Data("v1".utf8), in: directory)
        let secondURL = write(Data("v2".utf8), in: directory)
        let id = SyncRecordID(type: .playlistSync, name: "playlistSync-1")
        let original = Transport.makeRecord(id: id, assetURL: firstURL, systemFields: nil)

        let fields = Transport.encodeSystemFields(of: original)
        let restored = try #require(Transport.record(fromSystemFields: fields))
        #expect(restored.recordID == original.recordID)
        #expect(restored.recordType == "playlistSync")
        #expect(restored[Transport.payloadKey] == nil)

        let rebuilt = Transport.makeRecord(id: id, assetURL: secondURL, systemFields: fields)
        #expect(rebuilt.recordID == original.recordID)
        #expect(Transport.syncRecord(from: rebuilt)?.payload == Data("v2".utf8))

        // 别的记录的系统字段不用。
        let otherID = SyncRecordID(type: .playlistSync, name: "playlistSync-2")
        let other = Transport.makeRecord(id: otherID, assetURL: secondURL, systemFields: fields)
        #expect(other.recordID == Transport.recordID(for: otherID))
        #expect(Transport.record(fromSystemFields: Data("junk".utf8)) == nil)
    }

    // MARK: 工具

    private func makeDirectory() -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "CloudKitSyncTransportTests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func write(_ data: Data, in directory: URL) -> URL {
        let url = directory.appending(path: "\(UUID().uuidString).payload")
        try? data.write(to: url)
        return url
    }
}
