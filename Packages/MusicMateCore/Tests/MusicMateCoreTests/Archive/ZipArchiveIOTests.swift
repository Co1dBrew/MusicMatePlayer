import Foundation
import Testing
@testable import MusicMateCore

struct ZipArchiveIOTests {
    @Test func writesAndReadsBackArchiveInTemporaryDirectory() throws {
        let directory = URL.temporaryDirectory
            .appending(path: "MusicMateCoreTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let archiveURL = directory.appending(path: "sample.mtheme")
        let files: [String: Data] = [
            "theme.json": Data(#"{"schemaVersion":1}"#.utf8),
            "images/background.bin": Data((0..<4096).map { UInt8($0 % 251) }),
        ]

        try ZipArchiveIO.write(files, to: archiveURL)

        #expect(try ZipArchiveIO.readFiles(at: archiveURL) == files)
    }
}
