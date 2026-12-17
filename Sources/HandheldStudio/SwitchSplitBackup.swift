import Darwin
import Foundation

struct SwitchSplitBackup {
    struct Part {
        let url: URL
        let size: UInt64
    }

    private enum Issue: LocalizedError {
        case missing(String), duplicate(String), invalidPart(String), tooLarge

        var errorDescription: String? {
            switch self {
            case .missing(let file): "缺少游戏分卷「\(file)」。请将同组分卷放在一起。"
            case .duplicate(let file): "有两个游戏分卷使用同一个编号（包括「\(file)」）。"
            case .invalidPart(let file): "游戏分卷「\(file)」的编号、文件类型或大小无效。"
            case .tooLarge: "游戏分卷的总大小超过可合并范围。"
            }
        }
    }

    private struct Group {
        let directory: URL
        let filename: String
        let prefix: String
        let minimumWidth: Int

        func digits(in name: String) -> String? {
            if prefix.isEmpty { return SwitchSplitBackup.isDecimal(name) ? name : nil }
            guard let match = name.range(of: prefix, options: [.anchored, .caseInsensitive]) else { return nil }
            let suffix = String(name[match.upperBound...])
            return SwitchSplitBackup.isDecimal(suffix) ? suffix : nil
        }
    }

    let identifier: URL
    let filename: String
    let parts: [Part]
    let totalSize: UInt64

    static func resolve(_ input: URL) throws -> Self? {
        guard input.isFileURL, let group = group(for: input.standardizedFileURL) else { return nil }
        let directory = group.directory.resolvingSymlinksInPath()
        let entries = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil,
                                                                  options: [.skipsHiddenFiles])
        var indexed: [Int: Part] = [:]
        var total: UInt64 = 0
        var width: Int?
        for url in entries {
            try Task.checkCancellation()
            let name = url.lastPathComponent
            guard let digits = group.digits(in: name) else { continue }
            guard (group.minimumWidth...3).contains(digits.count), let index = Int(digits), index <= 255 else {
                throw Issue.invalidPart(name)
            }
            guard indexed[index] == nil else { throw Issue.duplicate(name) }
            var metadata = stat()
            guard lstat(url.path, &metadata) == 0, metadata.st_mode & S_IFMT == S_IFREG, metadata.st_size > 0 else {
                throw Issue.invalidPart(name)
            }
            let size = UInt64(metadata.st_size)
            guard size <= UInt64(Int64.max) - total else { throw Issue.tooLarge }
            total += size
            if index == 0 { width = digits.count }
            indexed[index] = Part(url: url, size: size)
        }
        let numberWidth = width ?? group.minimumWidth
        let parts = try (0...(indexed.keys.max() ?? 0)).map { index in
            guard let part = indexed[index] else {
                throw Issue.missing(group.prefix + String(format: "%0*d", numberWidth, index))
            }
            return part
        }
        return Self(identifier: parts[0].url, filename: group.filename, parts: parts, totalSize: total)
    }

    private static func group(for input: URL) -> Group? {
        let folder = input.deletingLastPathComponent()
        let name = input.lastPathComponent
        let ext = input.pathExtension.lowercased()
        if isPackage(ext) {
            var metadata = stat()
            guard lstat(input.path, &metadata) == 0, metadata.st_mode & S_IFMT == S_IFDIR else { return nil }
            return Group(directory: input, filename: name, prefix: "", minimumWidth: 2)
        }
        if isPackage(folder.pathExtension.lowercased()), isDecimal(name) {
            return Group(directory: folder, filename: folder.lastPathComponent, prefix: "", minimumWidth: 2)
        }
        let stem = input.deletingPathExtension()
        if isDecimal(ext), isPackage(stem.pathExtension.lowercased()) {
            let filename = stem.lastPathComponent
            return Group(directory: folder, filename: filename, prefix: filename + ".", minimumWidth: 2)
        }
        let format = ext.prefix(2)
        guard (format == "xc" || format == "ns"), isDecimal(ext.dropFirst(2)) else { return nil }
        let basename = stem.lastPathComponent
        let suffix = format == "xc" ? "xci" : "nsp"
        return Group(directory: folder, filename: basename + "." + suffix,
                     prefix: basename + "." + format, minimumWidth: 1)
    }

    private static func isPackage(_ value: String) -> Bool { value == "xci" || value == "nsp" }

    private static func isDecimal(_ value: some StringProtocol) -> Bool {
        !value.isEmpty && value.utf8.allSatisfy { (48...57).contains($0) }
    }
}
