import Darwin
import Foundation
import Testing
@testable import ModernPlatforms

// Request fixtures use Python struct and zlib. Response fixtures use DSUwU's packet encoder.
@Test
func dsuProtocolReadsVersionAndControllerRequests() {
    let version = dsuBytes("44 53 55 43 e9 03 04 00 7f 94 c0 16 21 43 65 87 00 00 10 00")
    let paddedVersion = dsuBytes("44 53 55 43 e9 03 05 00 5c 98 55 ab 21 43 65 87 00 00 10 00 00")
    let ports = dsuBytes("44 53 55 43 e9 03 0c 00 76 4f cc f9 21 43 65 87 01 00 10 00 04 00 00 00 00 01 02 03")
    let singlePort = dsuBytes("44 53 55 43 e9 03 09 00 11 29 8c 86 21 43 65 87 01 00 10 00 01 00 00 00 03")
    let paddedPort = dsuBytes("44 53 55 43 e9 03 0c 00 78 7f 6d a3 21 43 65 87 01 00 10 00 01 00 00 00 01 00 00 00")
    let subscribeAll = dsuBytes("44 53 55 43 e9 03 0c 00 73 ca e5 a0 21 43 65 87 02 00 10 00 00 00 00 00 00 00 00 00")
    let subscribe = dsuBytes("44 53 55 43 e9 03 0c 00 0d 5c a5 14 21 43 65 87 02 00 10 00 03 00 02 00 00 00 00 01")

    #expect(DSUProtocol.decodeRequest(version) == .version)
    #expect(DSUProtocol.decodeRequest(paddedVersion) == .version)
    #expect(DSUProtocol.decodeRequest(ports) == .portInfo([0, 1, 2, 3]))
    #expect(DSUProtocol.decodeRequest(singlePort) == .portInfo([3]))
    #expect(DSUProtocol.decodeRequest(paddedPort + Data([36, 37])) == .portInfo([1]))
    #expect(DSUProtocol.decodeRequest(subscribeAll) == .subscribe(flags: 0, slot: 0, mac: Array(repeating: 0, count: 6)))
    #expect(DSUProtocol.decodeRequest(subscribe) == .subscribe(flags: 3, slot: 0, mac: [2, 0, 0, 0, 0, 1]))
}

@Test
func dsuProtocolRejectsDamagedAndUnsupportedRequests() {
    let lateVersion = dsuBytes("44 53 55 43 ea 03 04 00 8d 20 08 3f 21 43 65 87 00 00 10 00")
    let invalidSlot = dsuBytes("44 53 55 43 e9 03 09 00 b2 bc e8 18 21 43 65 87 01 00 10 00 01 00 00 00 04")
    let invalidCount = dsuBytes("44 53 55 43 e9 03 0c 00 1a 61 5b e7 21 43 65 87 01 00 10 00 ff ff ff ff 00 01 02 03")
    let invalidFlags = dsuBytes("44 53 55 43 e9 03 0c 00 89 c4 af 24 21 43 65 87 02 00 10 00 04 00 00 00 00 00 00 00")
    let subscribe = dsuBytes("44 53 55 43 e9 03 0c 00 ed ca 4f 6c 21 43 65 87 02 00 10 00 01 00 00 00 00 00 00 00")
    var invalidChecksum = subscribe
    invalidChecksum[8] ^= 1

    #expect(DSUProtocol.decodeRequest(lateVersion) == nil)
    #expect(DSUProtocol.decodeRequest(invalidSlot) == nil)
    #expect(DSUProtocol.decodeRequest(invalidCount) == nil)
    #expect(DSUProtocol.decodeRequest(invalidFlags) == nil)
    #expect(DSUProtocol.decodeRequest(subscribe.dropLast()) == nil)
    #expect(DSUProtocol.decodeRequest(invalidChecksum) == nil)
}

@Test
func dsuProtocolMatchesIndependentResponseVectors() {
    let serverID: UInt32 = 0x1234_5678
    let version = dsuBytes("44 53 55 53 e9 03 06 00 52 31 61 1b 78 56 34 12 00 00 10 00 e9 03")
    let connected = dsuBytes("44 53 55 53 e9 03 10 00 13 2e f1 1c 78 56 34 12 01 00 10 00 00 02 02 01 02 00 00 00 00 01 05 00")
    let disconnected = dsuBytes("44 53 55 53 e9 03 10 00 53 18 1d 1e 78 56 34 12 01 00 10 00 03 00 00 00 00 00 00 00 00 00 00 00")
    let pad = dsuBytes("""
        44 53 55 53 e9 03 54 00 e8 cf 68 19 78 56 34 12 02 00 10 00
        00 02 02 01 02 00 00 00 00 01 05 01 ef cd ab 90 00 00 00 00
        80 80 80 80 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00
        00 00 00 00 00 00 00 00 08 07 06 05 04 03 02 01 00 00 80 3e
        00 00 80 bf 00 00 40 bf 00 00 f0 42 00 00 b4 c2 00 00 a4 41
        """)

    #expect(DSUProtocol.versionResponse(serverID: serverID) == version)
    #expect(DSUProtocol.portResponse(slot: 0, serverID: serverID) == connected)
    #expect(DSUProtocol.portResponse(slot: 3, serverID: serverID) == disconnected)
    #expect(DSUProtocol.padResponse(
        serverID: serverID,
        counter: 0x90ab_cdef,
        timestamp: 0x0102_0304_0506_0708,
        acceleration: SIMD3(0.25, -1, -0.75),
        angularVelocity: SIMD3(120, -90, 20.5)
    ) == pad)
}

private func dsuBytes(_ hex: String) -> Data {
    Data(hex.split(whereSeparator: \.isWhitespace).map { UInt8($0, radix: 16)! })
}

@Test
func dsuSupportPlayRoutesTargetedSubscriptionsAndIsolatesAiming() throws {
    let server = try SwitchMotionServer(supportPlay: true)
    defer { server.stop() }
    let primary = try DSUTestClient(port: server.port)
    let support = try DSUTestClient(port: server.port)
    try primary.send(dsuBytes("44 53 55 43 e9 03 0c 00 ed ca 4f 6c 21 43 65 87 02 00 10 00 01 00 00 00 00 00 00 00"))
    try support.send(dsuBytes("44 53 55 43 e9 03 0c 00 29 0d 06 41 21 43 65 87 02 00 10 00 02 00 02 00 00 00 00 02"))
    let first = try #require(primary.find { _ in true })
    let second = try #require(support.find { _ in true })
    #expect(first[20] == 0 && second[20] == 1)
    #expect(first[24..<30].elementsEqual([2, 0, 0, 0, 0, 1]))
    #expect(second[24..<30].elementsEqual([2, 0, 0, 0, 0, 2]))
    #expect(server.isConnected(for: .primary) && server.isConnected(for: .support))

    server.aim(horizontal: 0.4, vertical: 1, pad: .support)
    let aimed = try #require(support.find { dsuFloat($0, offset: 84) > 0.2 })
    #expect(aimed[20] == 1)
    let unchanged = try #require(primary.find { dsuUInt64($0, offset: 68) >= dsuUInt64(aimed, offset: 68) })
    #expect(unchanged[20] == 0)
    #expect(dsuFloat(unchanged, offset: 80) == -1 && dsuFloat(unchanged, offset: 84) == 0)
}

@Test
func dsuSupportPlayCanRestartTwoSwingsWithACommonTime() throws {
    let server = try SwitchMotionServer(supportPlay: true)
    defer { server.stop() }
    let client = try DSUTestClient(port: server.port)
    try client.send(dsuBytes("44 53 55 43 e9 03 0c 00 73 ca e5 a0 21 43 65 87 02 00 10 00 00 00 00 00 00 00 00 00"))
    _ = try #require(client.find { $0[20] == 0 })
    _ = try #require(client.find { $0[20] == 1 })
    server.swing(pad: .primary)
    let firstSwing = try #require(client.find { $0[20] == 0 && dsuFloat($0, offset: 84) < -0.2 })
    server.swingTogether()

    var primarySample: Data?
    let supportSample = try #require(client.find { packet in
        if packet[20] == 0 {
            primarySample = packet
            return false
        }
        guard let sample = primarySample else { return false }
        let timestamp = dsuUInt64(packet, offset: 68)
        return timestamp > dsuUInt64(firstSwing, offset: 68) && dsuUInt64(sample, offset: 68) == timestamp &&
            dsuFloat(packet, offset: 84) < -0.3
    })
    let paired = try #require(primarySample)
    #expect(dsuFloat(paired, offset: 84) == dsuFloat(supportSample, offset: 84))
    #expect(dsuFloat(paired, offset: 80) == dsuFloat(supportSample, offset: 80))
}

private final class DSUTestClient {
    private let descriptor: Int32

    init(port: UInt16) throws {
        let socket = Darwin.socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        try #require(socket >= 0)
        do {
            var timeout = timeval(tv_sec: 0, tv_usec: 200_000)
            try #require(setsockopt(socket, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size)) == 0)
            var address = sockaddr_in()
            address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            address.sin_family = sa_family_t(AF_INET)
            address.sin_port = port.bigEndian
            address.sin_addr.s_addr = inet_addr("127.0.0.1")
            let status = withUnsafePointer(to: &address) { address in
                address.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.connect(socket, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            try #require(status == 0)
        } catch {
            Darwin.close(socket)
            throw error
        }
        descriptor = socket
    }

    deinit { Darwin.close(descriptor) }

    func send(_ data: Data) throws {
        let sent = data.withUnsafeBytes { Darwin.send(descriptor, $0.baseAddress, $0.count, 0) }
        try #require(sent == data.count)
    }

    func find(_ matches: (Data) -> Bool) -> Data? {
        let deadline = ContinuousClock.now + .seconds(2)
        var buffer = [UInt8](repeating: 0, count: 100)
        while ContinuousClock.now < deadline {
            let count = Darwin.recv(descriptor, &buffer, buffer.count, 0)
            guard count == buffer.count else { continue }
            let data = Data(buffer)
            if matches(data) { return data }
        }
        return nil
    }
}

private func dsuFloat(_ packet: Data, offset: Int) -> Float {
    Float(bitPattern: packet.withUnsafeBytes {
        UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
    })
}

private func dsuUInt64(_ packet: Data, offset: Int) -> UInt64 {
    packet.withUnsafeBytes { UInt64(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt64.self)) }
}
