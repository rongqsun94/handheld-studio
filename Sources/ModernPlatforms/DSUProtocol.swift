import Foundation

enum DSUProtocol {
    enum Request: Equatable {
        case version
        case portInfo([UInt8])
        case subscribe(flags: UInt8, slot: UInt8, mac: [UInt8])
    }

    static func mac(for slot: UInt8) -> [UInt8] { [0x02, 0, 0, 0, 0, slot &+ 1] }

    private static let version: UInt16 = 1001
    private static let headerSize = 16
    private static let bodyOffset = 20
    private static let maximumRequestSize = 28
    private static let clientMagic = Array("DSUC".utf8)
    private static let serverMagic = Array("DSUS".utf8)

    private enum Message: UInt32 {
        case version = 0x0010_0000
        case portInfo = 0x0010_0001
        case padData = 0x0010_0002
    }

    static func decodeRequest(_ data: Data) -> Request? {
        guard data.count >= bodyOffset else { return nil }
        var packet = Array(data.prefix(maximumRequestSize))
        guard packet.prefix(4).elementsEqual(clientMagic),
              read(UInt16.self, in: packet, at: 4) == version else { return nil }

        let packetSize = headerSize + Int(read(UInt16.self, in: packet, at: 6))
        guard packetSize >= bodyOffset, packetSize <= packet.count else { return nil }
        let checksum = read(UInt32.self, in: packet, at: 8)
        packet.replaceSubrange(8..<12, with: [0, 0, 0, 0])
        guard crc32(packet.prefix(packetSize)) == checksum,
              let message = Message(rawValue: read(UInt32.self, in: packet, at: headerSize)) else { return nil }

        switch message {
        case .version:
            // C++ clients may serialize an empty payload struct as one padding byte.
            guard packetSize == bodyOffset || packetSize == bodyOffset + 1 else { return nil }
            return .version
        case .portInfo:
            let slotsOffset = bodyOffset + 4
            guard packetSize >= slotsOffset else { return nil }
            let count = Int(read(UInt32.self, in: packet, at: bodyOffset))
            guard (1...4).contains(count),
                  packetSize == slotsOffset + count || packetSize == maximumRequestSize else { return nil }
            let slots = Array(packet[slotsOffset..<(slotsOffset + count)])
            guard slots.allSatisfy({ $0 < 4 }) else { return nil }
            return .portInfo(slots)
        case .padData:
            guard packetSize == maximumRequestSize else { return nil }
            let flags = packet[bodyOffset]
            guard flags & 0b1111_1100 == 0 else { return nil }
            return .subscribe(flags: flags, slot: packet[bodyOffset + 1], mac: Array(packet[(bodyOffset + 2)..<packetSize]))
        }
    }

    static func versionResponse(serverID: UInt32) -> Data {
        var payload: [UInt8] = []
        append(version, to: &payload)
        return response(.version, serverID: serverID, payload: payload)
    }

    static func portResponse(slot: UInt8, serverID: UInt32, padCount: Int = 1) -> Data {
        var payload = controllerInfo(for: slot, connected: Int(slot) < padCount)
        payload.append(0)
        return response(.portInfo, serverID: serverID, payload: payload)
    }

    static func padResponse(
        slot: UInt8 = 0,
        serverID: UInt32,
        counter: UInt32,
        timestamp: UInt64,
        acceleration: SIMD3<Float>,
        angularVelocity: SIMD3<Float>
    ) -> Data {
        var payload = controllerInfo(for: slot, connected: true)
        payload.append(1)
        append(counter, to: &payload)
        payload.append(contentsOf: [0, 0, 0, 0]) // Button masks, Home, and touch button.
        payload.append(contentsOf: [128, 128, 128, 128]) // Both sticks centered.
        payload.append(contentsOf: repeatElement(0, count: 24)) // Pressure and two touch contacts.
        append(timestamp, to: &payload)
        for axis in 0..<3 {
            append(acceleration[axis].bitPattern, to: &payload)
        }
        for axis in 0..<3 {
            append(angularVelocity[axis].bitPattern, to: &payload)
        }
        return response(.padData, serverID: serverID, payload: payload)
    }

    private static func controllerInfo(for slot: UInt8, connected: Bool) -> [UInt8] {
        guard connected else { return [slot] + Array(repeating: 0, count: 10) }
        // Connected, full motion, wired, unique address, and full battery.
        return [slot, 2, 2, 1] + mac(for: slot) + [5]
    }

    private static func response(_ message: Message, serverID: UInt32, payload: [UInt8]) -> Data {
        var packet = serverMagic
        append(version, to: &packet)
        append(UInt16(payload.count + 4), to: &packet)
        append(UInt32(0), to: &packet)
        append(serverID, to: &packet)
        append(message.rawValue, to: &packet)
        packet.append(contentsOf: payload)
        let checksum = crc32(packet[...]).littleEndian
        withUnsafeBytes(of: checksum) { packet.replaceSubrange(8..<12, with: $0) }
        return Data(packet)
    }

    private static func read<T: FixedWidthInteger>(_ type: T.Type, in bytes: [UInt8], at offset: Int) -> T {
        bytes.withUnsafeBytes { T(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: type)) }
    }

    private static func append<T: FixedWidthInteger>(_ value: T, to bytes: inout [UInt8]) {
        withUnsafeBytes(of: value.littleEndian) { bytes.append(contentsOf: $0) }
    }

    private static let crcTable: [UInt32] = (0..<256).map { seed in
        var value = UInt32(seed)
        for _ in 0..<8 {
            value = (value >> 1) ^ ((value & 1 == 0) ? 0 : 0xedb8_8320)
        }
        return value
    }

    private static func crc32(_ packet: ArraySlice<UInt8>) -> UInt32 {
        var checksum = UInt32.max
        for byte in packet {
            checksum = (checksum >> 8) ^ crcTable[Int(UInt8(truncatingIfNeeded: checksum) ^ byte)]
        }
        return ~checksum
    }
}
