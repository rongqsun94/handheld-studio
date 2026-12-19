import Foundation
import RetroBridge

/// Copies runtime data while the caller has exclusive access to the libretro session.
public enum CoreSessionData {
    public static let maximumBytes = 64 * 1024 * 1024

    public static func readState(from session: OpaquePointer) throws -> Data {
        let size = rb_state_size(session)
        guard size > 0, size <= maximumBytes else { throw SoftwareEmulationError.saveUnsupported }
        var bytes = Data(count: size)
        guard bytes.withUnsafeMutableBytes({ rb_save_state(session, $0.baseAddress, size) }) else {
            throw SoftwareEmulationError.saveFailed
        }
        return bytes
    }

    public static func restoreState(_ data: Data, to session: OpaquePointer) -> Bool {
        data.withUnsafeBytes { rb_load_state(session, $0.baseAddress, $0.count) }
    }

    public static func readMemory(_ id: UInt32, from session: OpaquePointer) -> Data? {
        let size = rb_memory_size(session, id)
        guard size > 0, size <= maximumBytes else { return nil }
        var data = Data(count: size)
        guard data.withUnsafeMutableBytes({ rb_read_memory(session, id, $0.baseAddress, size) }) else { return nil }
        return data
    }

    public static func writeMemory(_ data: Data, id: UInt32, to session: OpaquePointer) -> Bool {
        data.withUnsafeBytes { rb_write_memory(session, id, $0.baseAddress, $0.count) }
    }
}
