import Darwin
import Foundation
import RetroBridge
import ROMCatalog

struct AuditError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

private struct Probe: Codable {
    let status: String
    var coreVersion: String?
    var frameCount: UInt64?
    var width: UInt32?
    var height: UInt32?
    var distinctFrames: Int?
    var audioFrames: Int?
    var detail: String?
    var requirement: String?
}

private struct Report: Encodable {
    enum CatalogEvidence: String, Encodable {
        case exactCartridgeSHA1, cartridgeCode, titleID

        init(_ identifier: PokemonCatalog.Title.Identifier) {
            switch identifier.kind {
            case .sha1: self = .exactCartridgeSHA1
            case .cartCode: self = .cartridgeCode
            case .titleId: self = .titleID
            }
        }
    }

    struct File: Encodable {
        let path: String
        let inspection: ROMInspection
        let threeDS: ThreeDSGameInspection?
        let switchGame: SwitchGameIdentification?
        let catalogTitleID: String?
        let region: String?
        let evidenceSource: String?
        let catalogEvidence: CatalogEvidence?
        let boot: Probe?
    }

    struct Title: Encodable {
        let id: String
        let name: String
        let platform: ROMPlatform
        let matchingFiles: Int
        let exactMatchingFiles: Int
        let identityOnlyMatchingFiles: Int
        let nativeBootFiles: Int
        let identityOnlyNativeBootFiles: Int
    }

    struct DSSystem: Encodable {
        let directory: String
        let status: String
        let files: [String: DSSystemImages.Status]
        let readError: String?
    }

    let schemaVersion = 1
    let files: [File]
    let titles: [Title]
    let dsSystem: DSSystem?
}

@main
enum Audit {
    private static let usage = """
    Usage: HandheldAudit [--boot] [--ds-system DIRECTORY] [--switch-keys FILE] [--catalog FILE] [--cores DIRECTORY] ROM-OR-DIRECTORY...
           HandheldAudit --performance --core FILE [--frames N] [--warm-up N] [--scenario idle|buttons|quina|minesweeper] [--interpreter] [--vulkan FILE --scale N] ROM
    Print a JSON inventory with header and catalog evidence. Directories are scanned recursively.
    --boot observes video and audio from supported native cores in temporary profiles, including decrypted base CIA/ZCIA.
    --ds-system reports DS BIOS and firmware availability and copies valid images into temporary DS boot profiles.
    --switch-keys reads a local key file to identify Switch base packages. It does not run an external engine.
    nativeBootFiles counts rendered cartridge images matched by exact SHA-1.
    identityOnlyNativeBootFiles reports rendered files that matched by cartridge code or Title ID.
    A rendered frame is a startup result. Gameplay, saves and multiplayer require separate checks.
    --performance profiles a single native core in a temporary profile and emits JSON.
    """

    static func main() {
        do {
            let arguments = Array(CommandLine.arguments.dropFirst())
            if arguments.first == "--probe-one" {
                try runWorker(Array(arguments.dropFirst()))
            } else if arguments.first == "--performance" {
                try writeJSON(PerformanceAudit.run(arguments.dropFirst()))
            } else if arguments.isEmpty || arguments == ["--help"] {
                print(usage)
            } else {
                try writeJSON(inventory(arguments))
            }
        } catch {
            FileHandle.standardError.write(Data("HandheldAudit: \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }

    private static func writeJSON(_ value: some Encodable) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        FileHandle.standardOutput.write(try encoder.encode(value))
        FileHandle.standardOutput.write(Data([10]))
    }

    private static func inventory(_ arguments: [String]) throws -> Report {
        var options = arguments[...]
        var shouldBoot = false
        var catalogURL: URL?
        var coreFolder: URL?
        var dsSystemFolder: URL?
        var switchKeys: URL?
        var inputs: [URL] = []
        while let argument = options.popFirst() {
            switch argument {
            case "--boot":
                shouldBoot = true
            case "--catalog", "--cores", "--ds-system", "--switch-keys":
                guard let path = options.popFirst() else { throw AuditError("Expected a path after \(argument).") }
                if argument == "--catalog" { catalogURL = fileURL(path) }
                else if argument == "--cores" { coreFolder = fileURL(path) }
                else if argument == "--ds-system" { dsSystemFolder = fileURL(path) }
                else { switchKeys = fileURL(path) }
            case "--":
                inputs.append(contentsOf: options.map(fileURL))
                options.removeAll()
            default:
                guard !argument.hasPrefix("-") else { throw AuditError("Unknown option \(argument).") }
                inputs.append(fileURL(argument))
            }
        }
        guard !inputs.isEmpty else { throw AuditError("Provide a ROM file or directory.") }
        guard let catalogURL = catalogURL ?? PokemonCatalog.defaultURL() else {
            throw AuditError("Could not locate PokemonCatalog.json. Use --catalog FILE.")
        }
        var dsSystem: Report.DSSystem?
        var dsSystemFiles: [DSSystemImages.Kind: Data] = [:]
        if let folder = dsSystemFolder {
            guard (try? folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
                throw AuditError("Expected a DS system directory at \(folder.path).")
            }
            let images = DSSystemImages(folder: folder)
            let statuses = Dictionary(uniqueKeysWithValues: DSSystemImages.Kind.allCases.map { ($0.rawValue, images.status($0)) })
            var status = images.isComplete ? "complete" : "incomplete"
            var readError: String?
            if shouldBoot {
                do { dsSystemFiles = try images.readAvailable() }
                catch DSSystemImages.Issue.changedImage(let kind) {
                    status = "unreadable"
                    readError = "The DS system image \(kind.rawValue) is no longer usable."
                }
                catch {
                    status = "unreadable"
                    readError = error.localizedDescription
                }
            }
            dsSystem = Report.DSSystem(directory: folder.path, status: status,
                                       files: statuses, readError: readError)
        }
        let catalog = try PokemonCatalog.load(at: catalogURL)
        let directory = coreFolder ?? defaultCoreFolder()
        let files: [Report.File] = try candidateFiles(inputs).compactMap { url in
            let switchGame = ["nsp", "xci", "nca"].contains(url.pathExtension.lowercased())
                ? SwitchGameIdentification.inspect(url, keys: switchKeys) : nil
            guard let inspection = ROMInspection.inspect(url, switchGame: switchGame, includeCartridgeSHA1: true) else {
                return nil
            }
            let threeDS = inspection.platform == .threeDS ? ThreeDSGameInspection.inspect(url) : nil
            let match = catalog.match(inspection).map { ($0.title, $0.identifier) }
                ?? ciaCatalogMatch(threeDS, catalog: catalog)
            let boot = shouldBoot ? probeROM(url, inspection: inspection, threeDS: threeDS, switchGame: switchGame, coreFolder: directory,
                                             dsSystemFiles: dsSystemFiles) : nil
            return Report.File(
                path: url.path, inspection: inspection, threeDS: threeDS, switchGame: switchGame, catalogTitleID: match?.0.id,
                region: match?.1.region, evidenceSource: match?.1.source,
                catalogEvidence: match.map { Report.CatalogEvidence($0.1) }, boot: boot
            )
        }
        let matches = Dictionary(grouping: files) { $0.catalogTitleID }
        let titles = catalog.titles.map { title in
            let found = matches[title.id] ?? []
            let exact = found.filter { $0.catalogEvidence == .exactCartridgeSHA1 }
            let identityOnly = found.filter { $0.catalogEvidence != .exactCartridgeSHA1 }
            return Report.Title(id: title.id, name: title.name, platform: title.platform,
                                matchingFiles: found.count, exactMatchingFiles: exact.count,
                                identityOnlyMatchingFiles: identityOnly.count,
                                nativeBootFiles: exact.filter { $0.boot?.status == "rendered" }.count,
                                identityOnlyNativeBootFiles: identityOnly.filter { $0.boot?.status == "rendered" }.count)
        }
        return Report(files: files, titles: titles, dsSystem: dsSystem)
    }

    private static func ciaCatalogMatch(_ package: ThreeDSGameInspection?, catalog: PokemonCatalog)
        -> (PokemonCatalog.Title, PokemonCatalog.Title.Identifier)? {
        guard package?.format == .cia, package?.status == .installableApplication,
              let titleID = package?.titleID else { return nil }
        for title in catalog.titles where title.platform == .threeDS {
            if let identifier = title.identifiers.first(where: {
                $0.kind == .titleId && $0.value.caseInsensitiveCompare(titleID) == .orderedSame
            }) {
                return (title, identifier)
            }
        }
        return nil
    }

    private static func fileURL(_ path: String) -> URL {
        URL(fileURLWithPath: NSString(string: path).expandingTildeInPath).standardizedFileURL.resolvingSymlinksInPath()
    }

    private static func candidateFiles(_ inputs: [URL]) throws -> [URL] {
        let manager = FileManager.default
        var files: Set<URL> = []
        for input in inputs {
            let values = try input.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey])
            if values.isRegularFile == true {
                guard ROMPlatform.fromExtension(input.pathExtension) != nil else {
                    throw AuditError("Unsupported game extension: \(input.lastPathComponent).")
                }
                files.insert(input)
            } else if values.isDirectory == true {
                var scanError: Error?
                let contents = manager.enumerator(
                    at: input, includingPropertiesForKeys: [.isRegularFileKey],
                    options: [.skipsHiddenFiles, .skipsPackageDescendants],
                    errorHandler: { _, error in scanError = error; return false }
                )
                while let entry = contents?.nextObject() as? URL {
                    if ROMPlatform.fromExtension(entry.pathExtension) != nil,
                       try entry.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true {
                        files.insert(entry.standardizedFileURL)
                    }
                }
                if let scanError { throw scanError }
            } else {
                throw AuditError("Expected a regular file or a folder: \(input.path).")
            }
        }
        return files.sorted { $0.path < $1.path }
    }

    private static func defaultCoreFolder() -> URL {
        if let override = ProcessInfo.processInfo.environment["HANDHELD_CORES"] { return fileURL(override) }
        let relative = "Cores/\(ROMPlatform.coreArchitecture)"
        if let executable = Bundle.main.executableURL {
            let resources = executable.deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Resources").appendingPathComponent(relative)
            if FileManager.default.fileExists(atPath: resources.path) { return resources }
        }
        return fileURL(relative)
    }

    private static func probeROM(_ url: URL, inspection: ROMInspection, threeDS: ThreeDSGameInspection?,
                                 switchGame: SwitchGameIdentification?, coreFolder: URL,
                                 dsSystemFiles: [DSSystemImages.Kind: Data]) -> Probe {
        if let threeDS {
            switch threeDS.status {
            case .encryptedExecutable:
                return Probe(status: "requiresDecrypted3DSBackup", detail: "This installed Azahar core requires a decrypted 3DS backup.")
            case .installableApplication where threeDS.isEncrypted == true:
                return Probe(status: "requiresDecrypted3DSBackup", detail: "The base CIA must have decrypted content for the temporary Azahar profile.")
            case .updateOrAddOn:
                return Probe(status: "requiresBase3DSGame", detail: "Select the base game to boot this content.")
            case .nonExecutable:
                return Probe(status: "nonExecutable3DSContent", detail: "The 3DS container has no executable game partition.")
            case .invalid:
                return Probe(status: "invalid3DSContainer", detail: "The 3DS file is incomplete or its container header is invalid.")
            case .installableApplication, .clearExecutable, .managedByEngine:
                break
            }
        }
        switch inspection.header {
        case .invalid, .unreadable:
            return Probe(status: "skippedHeader")
        case .installedByEngine:
            guard threeDS?.status == .installableApplication else {
                return Probe(status: "requiresEngineInstallation", detail: "This 3DS package has no verified base application to install.")
            }
        case .valid, .readByEngine:
            break
        }
        guard var coreName = inspection.platform.coreName else {
            if switchGame?.status == .noBaseGame {
                return Probe(status: "requiresBaseSwitchGame", detail: "No base program and matching base metadata were found in this package.")
            }
            return Probe(status: "externalEngineRequired", detail: "Launch in the Switch engine selected in Handheld Studio.")
        }

        let manager = FileManager.default
        let enhanced = inspection.platform.enhancedCoreNames
        let preferred = inspection.platform == .nds ? [ROMPlatform.dsUnifiedCore] + enhanced : enhanced
        coreName = preferred.first {
            manager.isReadableFile(atPath: coreFolder.appendingPathComponent($0).path)
        } ?? coreName
        let core = coreFolder.appendingPathComponent(coreName)
        guard manager.isReadableFile(atPath: core.path) else {
            return Probe(status: "missingCore", detail: core.path)
        }
        guard let executable = Bundle.main.executableURL else {
            return Probe(status: "probeError", detail: "Unable to find the audit executable.")
        }
        let sandbox = manager.temporaryDirectory.appendingPathComponent("HandheldAudit-\(UUID().uuidString)")
        let report = sandbox.appendingPathComponent("probe.json")
        defer { try? manager.removeItem(at: sandbox) }
        do {
            try manager.createDirectory(at: sandbox, withIntermediateDirectories: false,
                                        attributes: [.posixPermissions: 0o700])
            if inspection.platform == .nds, !dsSystemFiles.isEmpty {
                let system = sandbox.appending(path: "system", directoryHint: .isDirectory)
                try manager.createDirectory(at: system, withIntermediateDirectories: false)
                for (kind, bytes) in dsSystemFiles {
                    try bytes.write(to: system.appending(path: kind.rawValue), options: .atomic)
                }
            }
            let worker = Process()
            let finished = DispatchSemaphore(value: 0)
            worker.executableURL = executable
            worker.arguments = ["--probe-one", url.path, core.path, sandbox.path]
            worker.currentDirectoryURL = sandbox
            worker.standardInput = FileHandle.nullDevice
            worker.standardOutput = FileHandle.nullDevice
            worker.standardError = FileHandle.nullDevice
            worker.terminationHandler = { _ in finished.signal() }
            try worker.run()
            if finished.wait(timeout: .now() + probeTimeout(url, preparesCIA: threeDS?.status == .installableApplication)) == .timedOut {
                if worker.isRunning { kill(worker.processIdentifier, SIGKILL) }
                worker.waitUntilExit()
                return Probe(status: "timedOut")
            }
            guard worker.terminationStatus == 0 else {
                return Probe(status: "workerFailed", detail: "Process status \(worker.terminationStatus).")
            }
            var probe = try JSONDecoder().decode(Probe.self, from: Data(contentsOf: report))
            if inspection.platform == .nds, probe.status == "rejected",
               let detail = probe.detail, let issue = DSBootIssue(coreDiagnostic: detail) {
                switch issue {
                case .missingSystemFiles: probe.requirement = "nativeDSSystemFiles"
                case .unreadableSecureArea: return Probe(status: "invalidDSSecureArea", detail: detail)
                }
            }
            return probe
        } catch {
            return Probe(status: "probeError", detail: error.localizedDescription)
        }
    }

    private static func probeTimeout(_ url: URL, preparesCIA: Bool) -> Double {
        guard preparesCIA else { return 20 }
        let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        // Budget for a streaming copy and hash in addition to the regular frame probe.
        return min(600, max(120, 45 + ceil(Double(bytes) / (16 * 1024 * 1024))))
    }

    private static func runWorker(_ arguments: [String]) throws {
        guard arguments.count == 3 else { throw AuditError("Invalid probe arguments.") }
        let manager = FileManager.default
        let folder = fileURL(arguments[2])
        let system = folder.appendingPathComponent("system")
        let saves = folder.appendingPathComponent("saves")
        for directory in [system, saves] {
            try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        let rom = fileURL(arguments[0])
        let probe: Probe
        if ThreeDSFile.requiresInstallation(rom) {
            probe = probeApplication(rom, core: arguments[1], system: system, saves: saves)
        } else {
            probe = nativeProbe(rom: rom.path, core: arguments[1], system: system, saves: saves)
        }
        let result = try JSONEncoder().encode(probe)
        try result.write(to: folder.appendingPathComponent("probe.json"), options: .atomic)
    }

    private static func probeApplication(_ url: URL, core: String, system: URL, saves: URL) -> Probe {
        do {
            let program = try prepareApplication(url, in: saves)
            return nativeProbe(rom: program.path, core: core, system: system, saves: saves)
        } catch let issue as ThreeDSApplicationArchive.Issue {
            let status: String
            switch issue {
            case .encrypted: status = "requiresDecrypted3DSBackup"
            case .notApplication: status = "nonExecutable3DSContent"
            case .invalidDestination: status = "probeError"
            default: status = "invalid3DSApplicationContent"
            }
            return Probe(status: status, detail: issue.rawValue)
        } catch {
            return Probe(status: "probeError", detail: error.localizedDescription)
        }
    }

    static func prepareApplication(_ url: URL, in saves: URL) throws -> URL {
        let archive = try ThreeDSApplicationArchive.inspect(url)
        let title = String(format: "%016llx", archive.titleID)
        let user = String(repeating: "0", count: 32)
        let parent = saves.appending(path: "Azahar/sdmc/Nintendo 3DS/\(user)/\(user)/title", directoryHint: .isDirectory)
            .appending(path: String(title.prefix(8)), directoryHint: .isDirectory)
            .appending(path: String(title.suffix(8)), directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let content = parent.appending(path: "content", directoryHint: .isDirectory)
        try archive.extract(to: content)
        return content.appending(path: archive.mainRelativePath)
    }

    private static func nativeProbe(rom: String, core: String, system: URL, saves: URL) -> Probe {
        var error = [CChar](repeating: 0, count: 1_024)
        guard let session = rb_create(core, rom, system.path, saves.path, &error, error.count) else {
            return Probe(status: "rejected", detail: String(cString: error))
        }
        defer { rb_destroy(session) }
        _ = rb_set_ds_host_clock(session, true)
        var observed: Set<Data> = []
        var audio = 0
        for step in 0..<180 {
            guard rb_run(session) else {
                let detail = rb_error(session).map { String(cString: $0) }
                return Probe(status: "runFailed", detail: detail)
            }
            audio += rb_audio(session).frames
            // A small, fixed set of evenly spaced pixel samples gives a coarse motion signal.
            if step.isMultiple(of: 15) {
                let frame = rb_frame(session)
                if let pixels = frame.pixels, frame.sequence > 0, frame.width > 0, frame.height > 0 {
                    let columns = Int(frame.width)
                    let rows = Int(frame.height)
                    var sample = Data()
                    for y in 0..<12 {
                        for x in 0..<12 {
                            let offset = y * rows / 12 * frame.stride + x * columns / 12 * 4
                            sample.append(contentsOf: UnsafeBufferPointer(start: pixels + offset, count: 3))
                        }
                    }
                    observed.insert(sample)
                }
            }
        }
        let frame = rb_frame(session)
        return Probe(status: frame.sequence > 0 ? "rendered" : "noVideo",
                     coreVersion: rb_library_version(session).map { String(cString: $0) },
                     frameCount: frame.sequence, width: frame.width, height: frame.height,
                     distinctFrames: observed.count, audioFrames: audio)
    }
}
