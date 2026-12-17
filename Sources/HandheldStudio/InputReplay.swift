import CryptoKit
import Darwin
import Foundation

/// A starting core state and the exact input submitted before each subsequent frame.
struct InputReplay: Sendable {
    struct Frame: Equatable, Sendable {
        let buttons: UInt16
        let touchX: Int16
        let touchY: Int16
        let touchDown: Bool
    }

    struct Cursor {
        private let runs: [Run]
        private var runIndex = 0
        private var remainingInRun: UInt32
        private(set) var remainingFrames: Int

        fileprivate init(runs: [Run], frameCount: Int) {
            self.runs = runs
            self.remainingFrames = frameCount
            self.remainingInRun = runs.first?.length ?? 0
        }

        mutating func next() -> Frame? {
            guard remainingFrames > 0 else { return nil }
            let frame = runs[runIndex].frame
            remainingFrames -= 1
            remainingInRun -= 1
            if remainingInRun == 0, remainingFrames > 0 {
                runIndex += 1
                remainingInRun = runs[runIndex].length
            }
            return frame
        }
    }

    enum Issue: LocalizedError, Equatable {
        case malformed, unsupportedVersion, integrityFailure, invalidIdentity, invalidState, invalidMemory, empty, tooLarge

        var errorDescription: String? {
            switch self {
            case .malformed: "输入回放文件格式无效。"
            case .unsupportedVersion: "此输入回放文件使用了当前应用尚未支持的版本。"
            case .integrityFailure: "输入回放文件的完整性校验失败。"
            case .invalidIdentity: "输入回放文件的游戏或内核标识无效。"
            case .invalidState: "起始即时存档无效或超出大小限制。"
            case .invalidMemory: "起始卡带存档或时钟资料无效。"
            case .empty: "还没有录到游戏输入。"
            case .tooLarge: "输入回放文件超出了大小限制。"
            }
        }
    }

    static let pathExtension = "hhreplay"
    static let maximumFrames = 216_000

    private static let magic = Data("HHREPLAY".utf8)
    private static let version: UInt16 = 1
    private static let resultDigestFlag: UInt16 = 1
    private static let memoryFlag: UInt16 = 2
    private static let digestSize = SHA256.byteCount
    private static let headerSize = 28
    private static let runSize = 12
    private static let maximumIdentityBytes = 512
    private static let maximumStateBytes = 64 * 1024 * 1024
    static let maximumMemoryBytes = 8 * 1024 * 1024
    private static let maximumMemoryArea = 2 + 2 * (8 + maximumMemoryBytes)
    private static let maximumFileBytes = headerSize + 2 * maximumIdentityBytes + maximumStateBytes
        + maximumFrames * runSize + maximumMemoryArea + 2 * digestSize

    fileprivate struct Run: Sendable {
        let frame: Frame
        var length: UInt32
    }

    let coreID: String
    let romID: String
    let initialState: Data
    let initialMemory: [UInt32: Data]
    var finalFrameDigest: Data?
    private(set) var frameCount = 0
    private var runs: [Run] = []

    init(coreID: String, romID: String, initialState: Data, initialMemory: [UInt32: Data] = [:]) throws {
        guard Self.validIdentity(coreID), Self.validIdentity(romID) else { throw Issue.invalidIdentity }
        guard (1...Self.maximumStateBytes).contains(initialState.count) else { throw Issue.invalidState }
        guard initialMemory.allSatisfy({ $0.key <= 1 && (1...Self.maximumMemoryBytes).contains($0.value.count) }) else {
            throw Issue.invalidMemory
        }
        self.coreID = coreID
        self.romID = romID
        self.initialState = initialState
        self.initialMemory = initialMemory
    }

    @discardableResult
    mutating func append(_ frame: Frame) -> Bool {
        guard frameCount < Self.maximumFrames else { return false }
        if runs.last?.frame == frame {
            runs[runs.count - 1].length += 1
        } else {
            runs.append(Run(frame: frame, length: 1))
        }
        frameCount += 1
        return true
    }

    func makeCursor() -> Cursor {
        Cursor(runs: runs, frameCount: frameCount)
    }

    func write(to url: URL) throws {
        guard url.isFileURL else { throw Issue.malformed }
        guard frameCount > 0 else { throw Issue.empty }
        if let finalFrameDigest, finalFrameDigest.count != Self.digestSize { throw Issue.malformed }

        // The version 1 header contains little-endian lengths, followed by UTF-8 IDs, raw
        // state bytes, optional SRAM/RTC entries, fixed-width runs, an optional final frame hash,
        // and a file SHA-256.
        var data = Self.magic
        let memorySize = initialMemory.isEmpty ? 0 : 2 + initialMemory.values.reduce(0) { $0 + 8 + $1.count }
        data.reserveCapacity(Self.headerSize + coreID.utf8.count + romID.utf8.count + initialState.count
                             + memorySize + runs.count * Self.runSize
                             + (finalFrameDigest == nil ? 1 : 2) * Self.digestSize)
        let flags = (finalFrameDigest == nil ? 0 : Self.resultDigestFlag)
            | (initialMemory.isEmpty ? 0 : Self.memoryFlag)
        Self.appendInteger(Self.version, to: &data)
        Self.appendInteger(flags, to: &data)
        Self.appendInteger(UInt16(coreID.utf8.count), to: &data)
        Self.appendInteger(UInt16(romID.utf8.count), to: &data)
        Self.appendInteger(UInt32(initialState.count), to: &data)
        Self.appendInteger(UInt32(runs.count), to: &data)
        Self.appendInteger(UInt32(frameCount), to: &data)
        data.append(contentsOf: coreID.utf8)
        data.append(contentsOf: romID.utf8)
        data.append(initialState)
        if !initialMemory.isEmpty {
            Self.appendInteger(UInt16(initialMemory.count), to: &data)
            for (id, bytes) in initialMemory.sorted(by: { $0.key < $1.key }) {
                Self.appendInteger(id, to: &data)
                Self.appendInteger(UInt32(bytes.count), to: &data)
                data.append(bytes)
            }
        }
        for run in runs {
            Self.appendInteger(run.length, to: &data)
            Self.appendInteger(run.frame.buttons, to: &data)
            Self.appendInteger(run.frame.touchX, to: &data)
            Self.appendInteger(run.frame.touchY, to: &data)
            Self.appendInteger(UInt16(run.frame.touchDown ? 1 : 0), to: &data)
        }
        if let finalFrameDigest { data.append(finalFrameDigest) }
        let checksum = SHA256.hash(data: data)
        data.append(contentsOf: checksum)

        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        try data.write(to: url, options: .atomic)
    }

    static func read(from url: URL) throws -> Self {
        guard url.isFileURL else { throw Issue.malformed }
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        // Open non-blocking and check the descriptor so that an invalid special file
        // cannot block the import or change to a directory between the check and read.
        let descriptor = Darwin.open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? file.close() }
        var information = stat()
        guard fstat(descriptor, &information) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        guard information.st_mode & S_IFMT == S_IFREG else { throw Issue.malformed }
        guard information.st_size <= Self.maximumFileBytes else { throw Issue.tooLarge }
        guard information.st_size >= Self.headerSize + Self.digestSize else { throw Issue.malformed }
        let size = Int(information.st_size)
        guard let data = try file.read(upToCount: size), data.count == size,
              try file.read(upToCount: 1)?.isEmpty != false else { throw Issue.malformed }
        return try decode(data)
    }

    private static func decode(_ data: Data) throws -> Self {
        guard data.prefix(magic.count) == magic else { throw Issue.malformed }
        var reader = Reader(bytes: data, offset: magic.count)
        guard try reader.integer(UInt16.self) == version else { throw Issue.unsupportedVersion }
        let flags = try reader.integer(UInt16.self)
        guard flags & ~(resultDigestFlag | memoryFlag) == 0 else { throw Issue.malformed }
        let coreIDSize = Int(try reader.integer(UInt16.self))
        let romIDSize = Int(try reader.integer(UInt16.self))
        let stateSize = Int(try reader.integer(UInt32.self))
        let runCount = Int(try reader.integer(UInt32.self))
        let frameCount = Int(try reader.integer(UInt32.self))
        guard (1...maximumIdentityBytes).contains(coreIDSize), (1...maximumIdentityBytes).contains(romIDSize) else {
            throw Issue.invalidIdentity
        }
        guard (1...maximumStateBytes).contains(stateSize) else { throw Issue.invalidState }
        guard (1...maximumFrames).contains(frameCount), (1...frameCount).contains(runCount) else {
            throw Issue.malformed
        }
        let hasResultDigest = flags & resultDigestFlag != 0
        let hasMemory = flags & memoryFlag != 0
        let payloadSize = data.count - digestSize
        let basePayloadSize = headerSize + coreIDSize + romIDSize + stateSize + runCount * runSize
            + (hasResultDigest ? digestSize : 0)
        let memorySize = payloadSize - basePayloadSize
        guard hasMemory ? (11...maximumMemoryArea).contains(memorySize) : memorySize == 0 else { throw Issue.malformed }
        guard data.suffix(digestSize).elementsEqual(SHA256.hash(data: data.prefix(payloadSize))) else {
            throw Issue.integrityFailure
        }

        guard let coreID = String(data: try reader.take(coreIDSize), encoding: .utf8),
              let romID = String(data: try reader.take(romIDSize), encoding: .utf8) else {
            throw Issue.invalidIdentity
        }
        let state = try reader.take(stateSize)
        let initialMemory = try readMemory(from: &reader, byteCount: memorySize)
        var result = try Self(coreID: coreID, romID: romID, initialState: state, initialMemory: initialMemory)
        result.runs.reserveCapacity(runCount)
        var remainingFrames = frameCount
        for _ in 0..<runCount {
            let length = try reader.integer(UInt32.self)
            let buttons = try reader.integer(UInt16.self)
            let x = try reader.integer(Int16.self)
            let y = try reader.integer(Int16.self)
            let touch = try reader.integer(UInt16.self)
            guard length > 0, Int(length) <= remainingFrames, touch <= 1 else { throw Issue.malformed }
            result.runs.append(Run(frame: Frame(buttons: buttons, touchX: x, touchY: y, touchDown: touch == 1),
                                   length: length))
            remainingFrames -= Int(length)
        }
        guard remainingFrames == 0 else { throw Issue.malformed }
        result.frameCount = frameCount
        if hasResultDigest { result.finalFrameDigest = try reader.take(digestSize) }
        return result
    }

    private static func readMemory(from reader: inout Reader, byteCount: Int) throws -> [UInt32: Data] {
        guard byteCount > 0 else { return [:] }
        let end = reader.offset + byteCount
        let count = Int(try reader.integer(UInt16.self))
        guard (1...2).contains(count) else { throw Issue.invalidMemory }
        var memory: [UInt32: Data] = [:]
        for _ in 0..<count {
            guard end - reader.offset >= 8 else { throw Issue.invalidMemory }
            let id = try reader.integer(UInt32.self)
            let size = Int(try reader.integer(UInt32.self))
            guard id <= 1, memory[id] == nil, (1...maximumMemoryBytes).contains(size),
                  size <= end - reader.offset else { throw Issue.invalidMemory }
            memory[id] = try reader.take(size)
        }
        guard reader.offset == end else { throw Issue.invalidMemory }
        return memory
    }

    private static func validIdentity(_ value: String) -> Bool {
        (1...maximumIdentityBytes).contains(value.utf8.count) && !value.utf8.contains(0)
    }

    private static func appendInteger<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
        var littleEndian = value.littleEndian
        withUnsafeBytes(of: &littleEndian) { data.append(contentsOf: $0) }
    }

    private struct Reader {
        let bytes: Data
        var offset: Int

        mutating func integer<T: FixedWidthInteger>(_ type: T.Type) throws -> T {
            guard MemoryLayout<T>.size <= bytes.count - offset else { throw Issue.malformed }
            let result = bytes.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: type) }
            offset += MemoryLayout<T>.size
            return T(littleEndian: result)
        }

        mutating func take(_ count: Int) throws -> Data {
            guard count <= bytes.count - offset else { throw Issue.malformed }
            defer { offset += count }
            return Data(bytes[offset..<(offset + count)])
        }
    }
}
