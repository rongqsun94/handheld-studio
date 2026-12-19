import Darwin
import Foundation

package enum CartridgeSaveFile {
    package enum Issue: Error, Equatable {
        case invalidFile
        case invalidLength
        case changed
    }

    package static func readIfPresent(_ url: URL, followsSymbolicLinks: Bool = false,
                                      allowedByteCount: (Int) throws -> Bool) throws -> Data? {
        let descriptor = try url.withUnsafeFileSystemRepresentation { path -> Int32? in
            guard let path else { throw Issue.invalidFile }
            let flags = O_RDONLY | O_NONBLOCK | O_CLOEXEC | (followsSymbolicLinks ? 0 : O_NOFOLLOW)
            let opened = Darwin.open(path, flags)
            guard opened >= 0 else {
                let code = posixError(errno)
                if code.code == .ENOENT { return nil }
                if !followsSymbolicLinks, code.code == .ELOOP { throw Issue.invalidFile }
                throw code
            }
            return opened
        }
        guard let descriptor else { return nil }
        defer { Darwin.close(descriptor) }

        var info = stat()
        guard fstat(descriptor, &info) == 0 else { throw posixError(errno) }
        guard info.st_mode & S_IFMT == S_IFREG else { throw Issue.invalidFile }
        guard let size = Int(exactly: info.st_size), (0...CoreSessionData.maximumBytes).contains(size),
              try allowedByteCount(size) else { throw Issue.invalidLength }

        // Read one byte beyond the measured size to detect growth through this descriptor.
        var contents = Data(count: size + 1)
        let count = try contents.withUnsafeMutableBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let amount = Darwin.read(descriptor, buffer.baseAddress?.advanced(by: offset), buffer.count - offset)
                if amount > 0 { offset += amount }
                else if amount == 0 { break }
                else if errno != EINTR { throw posixError(errno) }
            }
            return offset
        }
        var after = stat()
        guard fstat(descriptor, &after) == 0 else { throw posixError(errno) }
        // An atomic rename may unlink this inode without changing the bytes already open.
        guard count == size, after.st_size == info.st_size,
              after.st_mtimespec.tv_sec == info.st_mtimespec.tv_sec,
              after.st_mtimespec.tv_nsec == info.st_mtimespec.tv_nsec else { throw Issue.changed }
        contents.removeLast()
        return contents
    }

    private static func posixError(_ code: Int32) -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
    }
}
