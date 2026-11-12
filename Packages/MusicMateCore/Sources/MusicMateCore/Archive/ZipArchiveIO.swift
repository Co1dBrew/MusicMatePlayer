import Foundation
import ZIPFoundation

/// ZIP 读写的最小内部封装（基于 ZIPFoundation）。
/// 主题包（.mtheme）的解包与校验后续在此基础上扩展。
enum ZipArchiveIO {
    /// 在 `url` 新建 ZIP，按路径写入各文件条目（deflate 压缩）。
    static func write(_ files: [String: Data], to url: URL) throws {
        let archive = try Archive(url: url, accessMode: .create)
        for (path, data) in files.sorted(by: { $0.key < $1.key }) {
            try archive.addEntry(
                with: path,
                type: .file,
                uncompressedSize: Int64(data.count),
                compressionMethod: .deflate
            ) { position, size in
                let start = data.startIndex + Int(position)
                return data[start..<(start + size)]
            }
        }
    }

    /// 读出 ZIP 中所有文件条目（路径 → 内容），忽略目录与符号链接。
    static func readFiles(at url: URL) throws -> [String: Data] {
        let archive = try Archive(url: url, accessMode: .read)
        var files: [String: Data] = [:]
        for entry in archive where entry.type == .file {
            var data = Data()
            _ = try archive.extract(entry) { data.append($0) }
            files[entry.path] = data
        }
        return files
    }
}
