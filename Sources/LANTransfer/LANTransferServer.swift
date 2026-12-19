import Darwin
import Foundation
import Network

public struct LANTransferImportResult: Codable, Sendable {
    public let title: String
    public let platform: String

    public init(title: String, platform: String) {
        self.title = title
        self.platform = platform
    }
}

public enum LANTransferStartError: Error, Sendable {
    case noLocalNetwork
    case alreadyStarting
    case unavailable
}

/// An opt-in, upload-only HTTP server. Keep it alive while the transfer screen is active.
public final class LANTransferServer: @unchecked Sendable {
    public typealias ImportFile = @Sendable (URL) async throws -> LANTransferImportResult

    private let queue = DispatchQueue(label: "HandheldStudio.LANTransfer")
    private let importFile: ImportFile
    private let localization: LANTransferPage.Localization
    private var listener: NWListener?
    private var startup: CheckedContinuation<URL, any Error>?
    private var address: URL?
    private var clients: [UUID: LANTransferConnection] = [:]

    /// The callback must finish copying or moving the temporary file before returning.
    public convenience init(importFile: @escaping ImportFile) {
        self.init(browserLanguage: "zh-Hans", browserMessage: { LANTransferPage.defaultMessage(for: $0) },
                  importFile: importFile)
    }

    public init(browserLanguage: String,
                browserMessage: @escaping @Sendable (LANTransferBrowserMessage) -> String,
                importFile: @escaping ImportFile) {
        localization = .init(language: browserLanguage, message: browserMessage)
        self.importFile = importFile
    }

    deinit {
        listener?.cancel()
    }

    public func start() async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { self.start(continuation) }
        }
    }

    public func stop() {
        queue.async { self.shutdown(CancellationError()) }
    }

    private func start(_ continuation: CheckedContinuation<URL, any Error>) {
        if let address {
            continuation.resume(returning: address)
            return
        }
        guard listener == nil else {
            continuation.resume(throwing: LANTransferStartError.alreadyStarting)
            return
        }
        guard let local = LANInterface.active() else {
            continuation.resume(throwing: LANTransferStartError.noLocalNetwork)
            return
        }

        do {
            let options = NWParameters.tcp
            options.requiredLocalEndpoint = .hostPort(host: .ipv4(local.address), port: .any)
            let listener = try NWListener(using: options)
            let token = UUID().uuidString.lowercased()
            self.listener = listener
            startup = continuation
            listener.stateUpdateHandler = { [weak self, weak listener] state in
                guard let self, let listener, self.listener === listener else { return }
                switch state {
                case .ready:
                    guard let port = listener.port,
                          let url = URL(string: "http://\(local.address):\(port.rawValue)/#\(token)") else {
                        self.shutdown(LANTransferStartError.unavailable)
                        return
                    }
                    self.address = url
                    self.startup?.resume(returning: url)
                    self.startup = nil
                case .failed, .cancelled, .waiting:
                    self.shutdown(LANTransferStartError.unavailable)
                default:
                    break
                }
            }
            listener.newConnectionHandler = { [weak self, weak listener] connection in
                guard let self, let listener, self.listener === listener,
                      let port = listener.port, local.contains(connection.endpoint),
                      self.clients.count < 6 else {
                    connection.cancel()
                    return
                }
                let id = UUID()
                let client = LANTransferConnection(
                    connection: connection, queue: self.queue,
                    host: "\(local.address):\(port.rawValue)", token: token, localization: self.localization,
                    importFile: self.importFile
                ) { [weak self] in
                    self?.clients.removeValue(forKey: id)
                }
                self.clients[id] = client
                client.start()
            }
            listener.start(queue: queue)
            queue.asyncAfter(deadline: .now() + 10) { [weak self, weak listener] in
                guard let self, let listener, self.listener === listener, self.startup != nil else { return }
                self.shutdown(LANTransferStartError.unavailable)
            }
        } catch {
            continuation.resume(throwing: LANTransferStartError.unavailable)
        }
    }

    private func shutdown(_ error: any Error) {
        let oldListener = listener
        listener = nil
        oldListener?.cancel()
        address = nil
        let activeClients = clients
        clients.removeAll()
        for client in activeClients.values {
            client.close()
        }
        startup?.resume(throwing: error)
        startup = nil
    }
}

private struct LANInterface {
    let address: IPv4Address
    let netmask: Data

    static func active() -> LANInterface? {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0 else { return nil }
        defer { freeifaddrs(head) }
        var cursor = head
        var alternate: LANInterface?
        while let entry = cursor?.pointee {
            cursor = entry.ifa_next
            let name = String(cString: entry.ifa_name)
            let requiredFlags = UInt32(IFF_UP | IFF_RUNNING | IFF_BROADCAST)
            guard name.hasPrefix("en"), entry.ifa_flags & requiredFlags == requiredFlags,
                  let address = bytes(entry.ifa_addr), let netmask = bytes(entry.ifa_netmask),
                  let ip = IPv4Address(address) else { continue }
            let interface = LANInterface(address: ip, netmask: netmask)
            if name == "en0" { return interface }
            if alternate == nil { alternate = interface }
        }
        return alternate
    }

    func contains(_ endpoint: NWEndpoint) -> Bool {
        guard case .hostPort(let host, _) = endpoint, case .ipv4(let peer) = host else { return false }
        return zip(zip(address.rawValue, peer.rawValue), netmask).allSatisfy { pair, mask in
            pair.0 & mask == pair.1 & mask
        }
    }

    private static func bytes(_ address: UnsafePointer<sockaddr>?) -> Data? {
        guard let address, address.pointee.sa_family == AF_INET else { return nil }
        var ip = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
        return withUnsafeBytes(of: &ip) { Data($0) }
    }
}
