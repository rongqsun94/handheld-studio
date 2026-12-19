import Dispatch
import Foundation
import RetroBridge

/// Owns one libretro allocation. Opening, accepted work, and destruction use the same FIFO thread.
package final class EmulationCoreSession: Sendable {
    package enum NativeContract: Sendable {
        case absent
        case invalid
        case declared(stateFormat: CoreStateFormat?, capabilities: UInt64)

        package var permitsVersionMarkers: Bool {
            if case .invalid = self { return false }
            return true
        }
    }

    package struct Metadata: Sendable {
        package let libraryVersion: String?
        package let framesPerSecond: Double
        package let sampleRate: Double
        package let supportsSnapshots: Bool
        package let supportsCheats: Bool
        package let nativeContract: NativeContract

        fileprivate init(_ handle: OpaquePointer) {
            libraryVersion = rb_library_version(handle).map { String(cString: $0) }
            framesPerSecond = rb_fps(handle)
            sampleRate = rb_audio(handle).sampleRate
            supportsSnapshots = rb_snapshots_supported(handle)
            supportsCheats = rb_cheats_supported(handle)
            if let manifest = rb_core_manifest(handle)?.pointee {
                let format = manifest.state_format.map { CoreStateFormat(rawValue: String(cString: $0)) }
                nativeContract = .declared(stateFormat: format, capabilities: manifest.capabilities)
            } else {
                nativeContract = rb_core_manifest_present(handle) ? .invalid : .absent
            }
        }
    }

    // All access is confined to EmulationThread, including retiring a partially opened core.
    private final class Allocation: @unchecked Sendable {
        var handle: OpaquePointer?

        init(_ handle: OpaquePointer) { self.handle = handle }

        func close() {
            guard let handle else { return }
            self.handle = nil
            rb_destroy(handle)
        }
    }

    private static let thread = EmulationThread.shared
    package let metadata: Metadata
    private let allocation: Allocation

    private init(_ handle: OpaquePointer) {
        allocation = Allocation(handle)
        metadata = Metadata(handle)
    }

    package static func open<Prepared: Sendable>(_ load: @Sendable () throws -> OpaquePointer,
                                                 prepare: @Sendable (EmulationCoreSession) throws -> Prepared)
        throws -> (core: EmulationCoreSession, preparation: Prepared) {
        try thread.sync {
            Result {
                let core = try EmulationCoreSession(load())
                do {
                    return (core, try prepare(core))
                } catch {
                    core.allocation.close()
                    throw error
                }
            }
        }.get()
    }

    /// Only for an owner that is already running on the emulation thread.
    var handleOnWorker: OpaquePointer {
        precondition(Self.thread.isCurrent, "Native core handles belong to the emulation thread")
        guard let handle = allocation.handle else { preconditionFailure("Core session is closed") }
        return handle
    }

    /// Callers must copy any borrowed buffers before this command returns.
    package func access<Value: Sendable>(_ operation: @Sendable (OpaquePointer) -> Value) -> Value {
        Self.thread.sync { operation(handleOnWorker) }
    }

    package func perform(_ operation: @escaping @Sendable (OpaquePointer) -> Void) {
        Self.thread.enqueue { [allocation] in
            if let handle = allocation.handle { operation(handle) }
        }
    }

    /// Lets an already scheduled frame borrow the native handle if the allocation is still open.
    package func withOpenHandleOnWorker(_ operation: (OpaquePointer) -> Void) -> Bool {
        precondition(Self.thread.isCurrent, "Native core handles belong to the emulation thread")
        guard let handle = allocation.handle else { return false }
        operation(handle)
        return true
    }

    package func command<Value: Sendable>(_ operation: @escaping @Sendable (OpaquePointer) throws -> Value) async throws -> Value {
        try await Self.thread.command { [allocation] in
            guard let handle = allocation.handle else { throw CancellationError() }
            return try operation(handle)
        }
    }

    package func close() {
        Self.thread.sync { [allocation] in allocation.close() }
    }

    package struct CloseCompletion: Sendable {
        fileprivate let group: DispatchGroup

        package func wait() { group.wait() }

        package func waitInBackground() async {
            await withCheckedContinuation { continuation in
                group.notify(queue: .global(qos: .utility)) { continuation.resume() }
            }
        }
    }

    package func enqueueClose(then cleanup: @escaping @Sendable () -> Void) -> CloseCompletion {
        let group = DispatchGroup()
        group.enter()
        Self.thread.enqueue { [allocation] in
            allocation.close()
            cleanup()
            group.leave()
        }
        return CloseCompletion(group: group)
    }

    deinit {
        // Work already admitted through perform or command only retains the allocation.
        Self.thread.enqueue { [allocation] in allocation.close() }
    }
}
