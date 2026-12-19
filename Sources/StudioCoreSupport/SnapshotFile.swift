import Darwin
import Foundation

public enum SnapshotFile {
    public enum Issue: Error, Equatable {
        case invalidFile
    }

    public static func isValidStateByteCount(_ count: Int) -> Bool {
        (1...CoreSessionData.maximumBytes).contains(count)
    }

    public static func read(_ url: URL, maximumBytes: Int) throws -> Data {
        let descriptor = try url.withUnsafeFileSystemRepresentation { path in
            guard let path else { throw Issue.invalidFile }
            let opened = Darwin.open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
            guard opened >= 0 else { throw readError(errno, url: url) }
            return opened
        }
        defer { Darwin.close(descriptor) }

        var attributes = stat()
        guard fstat(descriptor, &attributes) == 0 else { throw readError(errno, url: url) }
        guard attributes.st_mode & S_IFMT == S_IFREG,
              let size = Int(exactly: attributes.st_size), size > 0, size <= maximumBytes, size < Int.max else {
            throw Issue.invalidFile
        }

        // Read the original size and one extra byte from the same descriptor to catch a changing file.
        var contents = Data(count: size + 1)
        let count = try contents.withUnsafeMutableBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let amount = Darwin.read(descriptor, buffer.baseAddress?.advanced(by: offset), buffer.count - offset)
                if amount > 0 { offset += amount }
                else if amount == 0 { break }
                else if errno != EINTR { throw readError(errno, url: url) }
            }
            return offset
        }
        guard count == size else { throw Issue.invalidFile }
        contents.removeLast()
        return contents
    }

    private static func readError(_ code: Int32, url: URL) -> CocoaError {
        let failure: CocoaError.Code
        switch code {
        case ENOENT, ENOTDIR: failure = .fileReadNoSuchFile
        case EACCES, EPERM: failure = .fileReadNoPermission
        default: failure = .fileReadUnknown
        }
        let underlying = POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        return CocoaError(failure, userInfo: [NSURLErrorKey: url, NSUnderlyingErrorKey: underlying])
    }
}
