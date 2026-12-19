import Foundation

/// Validates the on-disk shape against the selected core and prepares its native memory.
package struct CartridgeSaveRestore: Sendable {
    package enum Issue: Error, Equatable {
        case incompatibleMemory
    }

    package struct Prepared: Sendable {
        package let stored: Data
        fileprivate let payload: ClassicBattery.Payload

        package var gbaClock: Data? { payload.gbaClock }

        package func write(to core: OpaquePointer, id: UInt32) -> Bool {
            CoreSessionData.writeMemory(payload.memory, id: id, to: core)
        }
    }

    private let expectedSize: Int
    private let isGameBoyAdvance: Bool

    package init(expectedSize: Int, isGameBoyAdvance: Bool) {
        self.expectedSize = expectedSize
        self.isGameBoyAdvance = isGameBoyAdvance
    }

    package func readIfPresent(_ url: URL, followsSymbolicLinks: Bool = false) throws -> Prepared? {
        let data = try CartridgeSaveFile.readIfPresent(url, followsSymbolicLinks: followsSymbolicLinks) { size in
            guard size > 0 else { return false }
            guard ClassicBattery.acceptsLength(size, isGameBoyAdvance: isGameBoyAdvance, expectedSize: expectedSize) else {
                throw Issue.incompatibleMemory
            }
            return true
        }
        guard let data else { return nil }
        guard let prepared = prepare(data) else { throw Issue.incompatibleMemory }
        return prepared
    }

    package func prepare(_ data: Data) -> Prepared? {
        guard let payload = ClassicBattery.payload(data, isGameBoyAdvance: isGameBoyAdvance, expectedSize: expectedSize) else {
            return nil
        }
        return Prepared(stored: data, payload: payload)
    }
}
