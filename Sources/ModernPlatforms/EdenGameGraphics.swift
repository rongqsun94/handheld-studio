import Foundation
import ROMCatalog

enum EdenGameGraphics {
    /// Applies the resolution inside the isolated settings directory passed to Eden at launch.
    static func apply(
        _ scale: SwitchRenderScale, for game: URL, titleID: UInt64?, keys: URL, configuration: URL
    ) throws {
        // Eden serializes the ResolutionSetup enum index.
        let value: Int
        switch scale {
        case .native: value = 3
        case .double: value = 6
        case .triple: value = 7
        case .quadruple: value = 8
        }
        let files = FileManager.default
        let custom = configuration.appending(path: "custom", directoryHint: .isDirectory)
        if let profileName = perGameProfileName(for: game, selectedTitleID: titleID, keys: keys) {
            try files.createDirectory(at: custom, withIntermediateDirectories: true)
            try writeResolution(value, to: custom.appending(path: "\(profileName).ini"), perGame: true)
            return
        }

        // When Studio cannot identify a program, Eden may still load one of the copied
        // title profiles. Apply the launch setting to those candidates and the global fallback.
        try writeResolution(value, to: configuration.appending(path: "qt-config.ini"), perGame: false)
        guard files.fileExists(atPath: custom.path) else { return }
        for file in try files.contentsOfDirectory(at: custom, includingPropertiesForKeys: [.isRegularFileKey])
            where file.pathExtension == "ini" {
            let stem = file.deletingPathExtension().lastPathComponent
            guard stem == game.standardizedFileURL.lastPathComponent ||
                    (stem.count == 16 && UInt64(stem, radix: 16) != nil),
                  try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { continue }
            try writeResolution(value, to: file, perGame: true)
        }
    }

    private static func writeResolution(_ value: Int, to file: URL, perGame: Bool) throws {
        let contents: String
        do { contents = try String(contentsOf: file, encoding: .utf8) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            contents = ""
        }
        var lines = contents.components(separatedBy: .newlines)
        EdenINI.edit(&lines, section: "Renderer") { section in
            let keys = ["resolution_setup", #"resolution_setup\default"#, #"resolution_setup\use_global"#]
            section.removeAll { line in
                EdenINI.entry(in: line).map { keys.contains($0.key.lowercased()) } ?? false
            }
            section.append("resolution_setup=\(value)")
            section.append(#"resolution_setup\default=false"#)
            if perGame { section.append(#"resolution_setup\use_global=false"#) }
        }
        try lines.joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
    }

    private static func perGameProfileName(for game: URL, selectedTitleID: UInt64?, keys: URL) -> String? {
        let titleID: UInt64?
        switch game.pathExtension.lowercased() {
        case "nro":
            titleID = try? nroTitleID(for: game)
            if titleID == 0 { return game.standardizedFileURL.lastPathComponent }
        case "nsp", "xci", "nca":
            let detected = SwitchStandaloneProgram.titleID(for: game) ?? (try? SwitchDLCArchive.baseTitleID(game, keys: keys))
            titleID = detected.flatMap { UInt64($0, radix: 16) } ?? selectedTitleID
        default:
            return nil
        }
        guard let titleID, titleID != 0 else { return nil }
        return String(format: "%016llX", titleID)
    }

    private static func nroTitleID(for game: URL) throws -> UInt64? {
        let file = try FileHandle(forReadingFrom: game)
        defer { try? file.close() }
        let fileSize = try file.seekToEnd()

        func read(at offset: UInt64, count: Int) throws -> Data? {
            guard offset <= fileSize, UInt64(count) <= fileSize - offset else { return nil }
            try file.seek(toOffset: offset)
            guard let bytes = try file.read(upToCount: count), bytes.count == count else { return nil }
            return bytes
        }

        guard let header = try read(at: 0, count: 0x80),
              header[0x10..<0x14].elementsEqual("NRO0".utf8) else { return nil }
        let assetOffset = littleEndian(header[0x18..<0x1C])
        guard assetOffset >= 0x80, let assets = try read(at: assetOffset, count: 0x38),
              assets.prefix(4).elementsEqual("ASET".utf8) else { return nil }
        let controlOffset = littleEndian(assets[0x18..<0x20])
        let controlSize = littleEndian(assets[0x20..<0x28])
        // Eden's NRO loader takes the title ID from the NACP SaveDataOwnerId field.
        let ownerOffset: UInt64 = 0x3078
        guard controlOffset >= 0x38, controlOffset <= fileSize - assetOffset,
              controlSize <= fileSize - assetOffset - controlOffset, controlSize >= ownerOffset + 8,
              let owner = try read(at: assetOffset + controlOffset + ownerOffset, count: 8) else { return nil }
        return littleEndian(owner)
    }

    private static func littleEndian(_ bytes: Data) -> UInt64 {
        bytes.reversed().reduce(0) { ($0 << 8) | UInt64($1) }
    }
}
