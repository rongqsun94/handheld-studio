import Darwin
import Foundation

/// Sends only motion and a neutral controller state to the emulator on this Mac.
public final class SwitchMotionServer: @unchecked Sendable {
    public enum Pad: UInt8, CaseIterable, Hashable, Sendable {
        case primary = 0
        case support = 1
    }

    public let port: UInt16

    private let socket: Int32
    private let queue = DispatchQueue(label: "HandheldStudio.SwitchMotion")
    private let reads: DispatchSourceRead
    private let timer: DispatchSourceTimer
    private let serverID = UInt32.random(in: 1...UInt32.max)
    // The following state is confined to queue.
    private var stopped = false
    private var subscribers: [UInt16: [Int: TimeInterval]] = [:]
    private var poses: [SwitchMotionPose]
    private var packetCounter: UInt32 = 0

    public init(supportPlay: Bool = false) throws {
        let (descriptor, port) = try Self.bindLoopback()
        self.port = port
        poses = Array(repeating: SwitchMotionPose(), count: supportPlay ? 2 : 1)
        socket = descriptor
        reads = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: queue)
        timer = DispatchSource.makeTimerSource(queue: queue)
        reads.setEventHandler { [weak self] in self?.readRequests() }
        reads.setCancelHandler { Darwin.close(descriptor) }
        timer.setEventHandler { [weak self] in self?.broadcastFrame() }
        timer.schedule(deadline: .now(), repeating: .nanoseconds(16_666_667), leeway: .milliseconds(2))
        reads.resume()
        timer.resume()
    }

    deinit {
        timer.cancel()
        reads.cancel()
    }

    public var isConnected: Bool { queue.sync { !subscribers.isEmpty } }

    public func isConnected(for pad: Pad) -> Bool {
        queue.sync { subscribers.values.contains { $0[Int(pad.rawValue)] != nil } }
    }

    public func aim(horizontal: Double, vertical: Double, pad: Pad = .primary) {
        guard horizontal.isFinite, vertical.isFinite else { return }
        update(pad) { $0.aim(horizontal: horizontal, vertical: vertical) }
    }

    public func swing(pad: Pad = .primary) {
        update(pad) { $0.swing(at: Self.uptime) }
    }

    public func swingTogether() {
        queue.async { [weak self] in
            guard let self, !self.stopped else { return }
            let now = Self.uptime
            for index in self.poses.indices { self.poses[index].swing(at: now, restarting: true) }
        }
    }

    public func reset(pad: Pad = .primary) {
        update(pad) { $0.reset() }
    }

    private func update(_ pad: Pad, operation: @escaping @Sendable (inout SwitchMotionPose) -> Void) {
        queue.async { [weak self] in
            let index = Int(pad.rawValue)
            guard let self, !self.stopped, self.poses.indices.contains(index) else { return }
            operation(&self.poses[index])
        }
    }

    public func stop() {
        queue.sync {
            stopped = true
            subscribers.removeAll()
            timer.cancel()
            reads.cancel()
        }
    }

    private static var uptime: TimeInterval { ProcessInfo.processInfo.systemUptime }

    private func readRequests() {
        guard !stopped else { return }
        var buffer = [UInt8](repeating: 0, count: 128)
        for _ in 0..<32 {
            var peer = sockaddr_in()
            var length = socklen_t(MemoryLayout<sockaddr_in>.size)
            let count = withUnsafeMutablePointer(to: &peer) { address in
                address.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    recvfrom(socket, &buffer, buffer.count, MSG_DONTWAIT, $0, &length)
                }
            }
            guard count >= 0 else { break }
            guard count < buffer.count, peer.sin_family == AF_INET,
                  peer.sin_addr.s_addr == inet_addr("127.0.0.1"),
                  let request = DSUProtocol.decodeRequest(Data(buffer.prefix(count))) else { continue }
            switch request {
            case .version:
                send(DSUProtocol.versionResponse(serverID: serverID), to: peer)
            case let .portInfo(slots):
                for slot in slots {
                    send(DSUProtocol.portResponse(slot: slot, serverID: serverID, padCount: poses.count), to: peer)
                }
            case let .subscribe(flags, slot, mac):
                guard subscribers[peer.sin_port] != nil || subscribers.count < 8 else { continue }
                let pads = poses.indices.filter { index in
                    flags == 0 || (flags & 1 != 0 && Int(slot) == index) ||
                        (flags & 2 != 0 && mac == DSUProtocol.mac(for: UInt8(index)))
                }
                // Eden renews its all-pads registration every three seconds.
                let expiry = Self.uptime + 8
                for pad in pads { subscribers[peer.sin_port, default: [:]][pad] = expiry }
            }
        }
    }

    private func broadcastFrame() {
        guard !stopped else { return }
        let now = Self.uptime
        for (port, registrations) in subscribers {
            let active = registrations.filter { $0.value > now }
            subscribers[port] = active.isEmpty ? nil : active
        }
        packetCounter &+= 1
        let timestamp = DispatchTime.now().uptimeNanoseconds / 1_000
        for index in poses.indices {
            let sample = poses[index].sample(at: now)
            let ports = subscribers.compactMap { $0.value[index] == nil ? nil : $0.key }
            guard !ports.isEmpty else { continue }
            let packet = DSUProtocol.padResponse(slot: UInt8(index), serverID: serverID, counter: packetCounter,
                                                 timestamp: timestamp, acceleration: sample.acceleration,
                                                 angularVelocity: sample.angularVelocity)
            for port in ports { send(packet, to: Self.loopback(port: port)) }
        }
    }

    private func send(_ data: Data, to peer: sockaddr_in) {
        var peer = peer
        _ = data.withUnsafeBytes { buffer in
            withUnsafePointer(to: &peer) { address in
                address.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    sendto(socket, buffer.baseAddress, buffer.count, MSG_DONTWAIT, $0,
                           socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
    }

    private static func loopback(port: UInt16 = 0) -> sockaddr_in {
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        address.sin_port = port
        return address
    }

    private static func bindLoopback() throws -> (Int32, UInt16) {
        let descriptor = Darwin.socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard descriptor >= 0 else { throw socketError() }
        do {
            guard fcntl(descriptor, F_SETFD, FD_CLOEXEC) != -1 else { throw socketError() }
            var address = loopback()
            var length = socklen_t(MemoryLayout<sockaddr_in>.size)
            let status = withUnsafeMutablePointer(to: &address) { local in
                local.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(descriptor, $0, length) }
            }
            guard status == 0 else { throw socketError() }
            let bound = withUnsafeMutablePointer(to: &address) { local in
                local.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(descriptor, $0, &length) }
            }
            guard bound == 0 else { throw socketError() }
            return (descriptor, UInt16(bigEndian: address.sin_port))
        } catch {
            Darwin.close(descriptor)
            throw error
        }
    }

    private static func socketError() -> POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
}

private struct SwitchMotionPose {
    private var targetPitch = 0.0
    private var targetYaw = 0.0
    private var basePitch = 0.0
    private var yaw = 0.0
    private var previousPitch = 0.0
    private var sampledAt: TimeInterval?
    private var swingStarted: TimeInterval?

    mutating func aim(horizontal: Double, vertical: Double) {
        targetYaw = max(-1, min(1, horizontal)) * 80
        targetPitch = max(-1, min(1, vertical)) * 60
    }

    mutating func swing(at time: TimeInterval, restarting: Bool = false) {
        if swingStarted == nil || restarting { swingStarted = time }
    }

    mutating func reset() {
        targetYaw = 0
        targetPitch = 0
        basePitch = previousPitch
        swingStarted = nil
    }

    mutating func sample(at now: TimeInterval) -> (acceleration: SIMD3<Float>, angularVelocity: SIMD3<Float>) {
        let delta = max(0.001, now - (sampledAt ?? now))
        sampledAt = now
        let adjustment = 1 - exp(-delta * 24)
        let previousYaw = yaw
        yaw += (targetYaw - yaw) * adjustment
        basePitch += (targetPitch - basePitch) * adjustment

        var pitch = basePitch
        var thrust = 0.0
        if let started = swingStarted {
            let elapsed = now - started
            let flick = 0.16
            let recovery = 0.36
            if elapsed < flick {
                let phase = elapsed / flick
                pitch -= 68 * (1 - cos(.pi * phase)) / 2
                thrust = -1.2 * sin(2 * .pi * phase)
            } else if elapsed < flick + recovery {
                let phase = (elapsed - flick) / recovery
                pitch -= 68 * (1 + cos(.pi * phase)) / 2
            } else {
                swingStarted = nil
            }
        }

        let radians = pitch * .pi / 180
        let pitchSpeed = (pitch - previousPitch) / delta
        let yawSpeed = (yaw - previousYaw) / delta
        previousPitch = pitch
        // Protocol axes are x/y/z in g and pitch/yaw/roll in degrees per second.
        let accelerometer = SIMD3(0, Float(-cos(radians)), Float(sin(radians) + thrust))
        let gyroscope = SIMD3(Float(pitchSpeed), Float(-yawSpeed * cos(radians)), Float(yawSpeed * sin(radians)))
        return (accelerometer, gyroscope)
    }
}
