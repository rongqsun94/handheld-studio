import Foundation
import Network

/// All connection state is confined to the listener's serial queue.
final class LANTransferConnection: @unchecked Sendable {
    private static let headerLimit = 16 * 1024
    private static let fileLimit = 512 * 1024 * 1024
    private static let extensions = ["gb", "gbc", "gba", "nds"]
    private static let separator = Data([13, 10, 13, 10])

    private let connection: NWConnection
    private let queue: DispatchQueue
    private let host: String
    private let token: String
    private let localization: LANTransferPage.Localization
    private let importFile: LANTransferServer.ImportFile
    private let onClose: () -> Void
    private let timeout: DispatchSourceTimer
    private var headers = Data()
    private var upload: TemporaryUpload?
    private var handle: FileHandle?
    private var remaining = 0
    private var importTask: Task<Void, Never>?
    private var responding = false
    private var closed = false

    init(
        connection: NWConnection, queue: DispatchQueue, host: String, token: String,
        localization: LANTransferPage.Localization, importFile: @escaping LANTransferServer.ImportFile,
        onClose: @escaping () -> Void
    ) {
        self.connection = connection
        self.queue = queue
        self.host = host
        self.token = token
        self.localization = localization
        self.importFile = importFile
        self.onClose = onClose
        timeout = DispatchSource.makeTimerSource(queue: queue)
        timeout.setEventHandler { [weak self] in self?.close() }
        timeout.activate()
    }

    deinit {
        timeout.cancel()
        connection.cancel()
        importTask?.cancel()
    }

    func start() {
        timeout.schedule(deadline: .now() + 20)
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready: self?.receive()
            case .failed, .cancelled: self?.close()
            default: break
            }
        }
        connection.start(queue: queue)
    }

    func close() {
        guard !closed else { return }
        closed = true
        timeout.cancel()
        connection.cancel()
        importTask?.cancel()
        try? handle?.close()
        handle = nil
        upload = nil
        onClose()
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) {
            [weak self] data, _, endOfStream, error in
            guard let self, !self.closed else { return }
            do {
                if let data, !data.isEmpty {
                    if self.handle == nil {
                        try self.readHeaders(data)
                    } else {
                        try self.writeBody(data)
                    }
                }
                guard !self.responding else { return }
                if endOfStream || error != nil {
                    self.close()
                } else {
                    self.receive()
                }
            } catch let error as LANTransferUploadError {
                self.respond(error)
            } catch {
                self.respond(.storage)
            }
        }
    }

    private func readHeaders(_ data: Data) throws {
        headers.append(data)
        guard let separator = headers.range(of: Self.separator) else {
            if headers.count > Self.headerLimit { throw LANTransferUploadError.headersTooLarge }
            return
        }
        guard separator.lowerBound <= Self.headerLimit,
              let text = String(data: headers[..<separator.lowerBound], encoding: .utf8) else {
            throw LANTransferUploadError.badRequest
        }
        let request = try UploadRequest(text)
        guard request.headers["host"] == host else { throw LANTransferUploadError.badRequest }
        switch (request.method, request.path) {
        case ("GET", "/"):
            let nonce = UUID().uuidString
            send(
                status: "200 OK", body: Data(LANTransferPage.html(nonce: nonce, localization: localization).utf8),
                contentType: "text/html; charset=utf-8",
                extraHeaders: [
                    "Content-Security-Policy: default-src 'none'; script-src 'nonce-\(nonce)'; style-src 'unsafe-inline'; connect-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'"
                ]
            )
        case ("POST", "/upload"):
            let body = Data(headers[separator.upperBound...])
            headers.removeAll()
            try startUpload(request, body: body)
        default:
            throw LANTransferUploadError.notFound
        }
    }

    private func startUpload(_ request: UploadRequest, body: Data) throws {
        guard request.headers["x-handheld-token"] == token else { throw LANTransferUploadError.forbidden }
        guard request.headers["content-type"] == "application/octet-stream",
              let encodedName = request.headers["x-handheld-filename"],
              let name = encodedName.removingPercentEncoding, name.utf8.count <= 200,
              !name.hasPrefix("."), !name.contains("/"), !name.contains("\\"),
              !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              Self.extensions.contains((name as NSString).pathExtension.lowercased()) else {
            throw LANTransferUploadError.unsupported
        }
        guard let lengthHeader = request.headers["content-length"], !lengthHeader.isEmpty,
              lengthHeader.utf8.allSatisfy({ (48...57).contains($0) }),
              let length = Int(lengthHeader), length > 0 else { throw LANTransferUploadError.badRequest }
        guard length <= Self.fileLimit else { throw LANTransferUploadError.fileTooLarge }
        if let expect = request.headers["expect"] {
            guard expect.lowercased() == "100-continue" else { throw LANTransferUploadError.expectation }
        }

        let file = try TemporaryUpload(filename: name)
        let handle = try FileHandle(forWritingTo: file.url)
        self.handle = handle
        upload = file
        remaining = length
        if request.headers["expect"] != nil {
            connection.send(content: Data("HTTP/1.1 100 Continue\r\n\r\n".utf8), completion: .idempotent)
        }
        try writeBody(body)
    }

    private func writeBody(_ data: Data) throws {
        guard let handle, let upload, data.count <= remaining else { throw LANTransferUploadError.badRequest }
        try handle.write(contentsOf: data)
        remaining -= data.count
        timeout.schedule(deadline: .now() + 30)
        guard remaining == 0 else { return }

        try handle.close()
        self.handle = nil
        self.upload = nil
        responding = true
        timeout.schedule(deadline: .now() + 120)
        importTask = Task { [weak self, importFile] in
            do {
                try Task.checkCancellation()
                let result = try await importFile(upload.url)
                let json = try JSONEncoder().encode(result)
                self?.queue.async { [weak self] in self?.send(status: "201 Created", body: json) }
            } catch {
                self?.queue.async { [weak self] in self?.respond(.importFailed) }
            }
        }
    }

    private func respond(_ error: LANTransferUploadError) {
        try? handle?.close()
        handle = nil
        upload = nil
        send(status: error.status, body: localization.errorBody(for: error))
    }

    private func send(
        status: String, body: Data, contentType: String = "application/json; charset=utf-8",
        extraHeaders: [String] = []
    ) {
        guard !closed else { return }
        responding = true
        timeout.schedule(deadline: .now() + 10)
        let fields = [
            "HTTP/1.1 \(status)",
            "Content-Type: \(contentType)",
            "Content-Length: \(body.count)",
            "Cache-Control: no-store",
            "Referrer-Policy: no-referrer",
            "X-Content-Type-Options: nosniff",
            "X-Frame-Options: DENY",
            "Connection: close"
        ] + extraHeaders
        var response = Data((fields.joined(separator: "\r\n") + "\r\n\r\n").utf8)
        response.append(body)
        connection.send(content: response, isComplete: true, completion: .contentProcessed { [weak self] _ in
            self?.close()
        })
    }
}

private struct UploadRequest {
    let method: String
    let path: String
    let headers: [String: String]

    init(_ text: String) throws {
        let lines = text.components(separatedBy: "\r\n")
        guard let first = lines.first else { throw LANTransferUploadError.badRequest }
        let parts = first.split(separator: " ", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[2] == "HTTP/1.1" else { throw LANTransferUploadError.badRequest }
        method = String(parts[0])
        path = String(parts[1])

        var fields: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { throw LANTransferUploadError.badRequest }
            let name = String(line[..<colon]).lowercased()
            guard !name.isEmpty, name.utf8.allSatisfy({
                (97...122).contains($0) || (48...57).contains($0) || $0 == 45
            }), fields[name] == nil else { throw LANTransferUploadError.badRequest }
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            guard !value.unicodeScalars.contains(where: { $0.value < 32 && $0.value != 9 || $0.value == 127 })
            else { throw LANTransferUploadError.badRequest }
            fields[name] = value
        }
        guard fields["transfer-encoding"] == nil else { throw LANTransferUploadError.badRequest }
        headers = fields
    }
}

private final class TemporaryUpload: Sendable {
    let url: URL
    private let folder: URL

    init(filename: String) throws {
        let fileManager = FileManager.default
        folder = fileManager.temporaryDirectory.appendingPathComponent("HandheldUpload-\(UUID().uuidString)", isDirectory: true)
        url = folder.appendingPathComponent(filename, isDirectory: false)
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        guard fileManager.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            try? fileManager.removeItem(at: folder)
            throw LANTransferUploadError.storage
        }
    }

    deinit {
        try? FileManager.default.removeItem(at: folder)
    }
}

public enum LANTransferUploadError: Error, Sendable {
    case badRequest, headersTooLarge, notFound, forbidden, unsupported, fileTooLarge, expectation, storage, importFailed

    var status: String {
        switch self {
        case .badRequest: "400 Bad Request"
        case .headersTooLarge: "431 Request Header Fields Too Large"
        case .notFound: "404 Not Found"
        case .forbidden: "403 Forbidden"
        case .unsupported: "415 Unsupported Media Type"
        case .fileTooLarge: "413 Content Too Large"
        case .expectation: "417 Expectation Failed"
        case .storage: "500 Internal Server Error"
        case .importFailed: "422 Unprocessable Content"
        }
    }

}
