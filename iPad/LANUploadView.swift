import CoreImage.CIFilterBuiltins
import LANTransfer
import ROMCatalog
import SwiftUI
import UIKit

@MainActor
final class LANUploadModel: ObservableObject {
    @Published private(set) var address: URL?
    @Published private(set) var starting = false
    @Published private(set) var lastImport: String?
    @Published private(set) var error: String?

    private let library: IPadLibrary
    private var server: LANTransferServer?
    private var session: UUID?

    init(library: IPadLibrary) {
        self.library = library
    }

    func start() async {
        guard server == nil else { return }
        let session = UUID()
        self.session = session
        starting = true
        error = nil
        lastImport = nil
        let server = LANTransferServer { [library, weak self] url in
            let game = try await library.importROM(url)
            let platform = game.platform.iPadTitle
            await self?.recordImport(game.title, platform: platform, session: session)
            return LANTransferImportResult(title: game.title, platform: platform)
        }
        self.server = server
        do {
            let url = try await server.start()
            if self.session == session {
                address = url
                starting = false
            } else {
                server.stop()
            }
        } catch let failure {
            guard self.session == session else { return }
            stop()
            error = failure.localizedDescription
        }
    }

    func stop() {
        session = nil
        server?.stop()
        server = nil
        address = nil
        starting = false
    }

    private func recordImport(_ title: String, platform: String, session: UUID) {
        guard self.session == session else { return }
        lastImport = "\(title) · \(platform)"
    }
}

@MainActor
struct LANUploadView: View {
    @ObservedObject var model: LANUploadModel
    @Environment(\.dismiss) private var dismiss
    @State private var copiedAddress: URL?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if let address = model.address {
                        HStack {
                            Spacer()
                            if let image = qrCode(for: address) {
                                Image(uiImage: image)
                                    .resizable()
                                    .interpolation(.none)
                                    .frame(width: 154, height: 154)
                                    .padding(10)
                                    .background(.white, in: RoundedRectangle(cornerRadius: 6))
                                    .accessibilityHidden(true)
                            }
                            Spacer()
                        }
                        .padding(.vertical, 10)
                        Text(address.absoluteString)
                            .font(.system(.footnote, design: .monospaced))
                            .textSelection(.enabled)
                            .accessibilityIdentifier("lanUploadAddress")
                        Button(copiedAddress == address ? "地址已复制" : "复制地址", systemImage: "doc.on.doc") {
                            UIPasteboard.general.url = address
                            copiedAddress = address
                        }
                        Button("停止接收", role: .destructive, action: model.stop)
                    } else if model.starting {
                        ProgressView("正在开启…")
                    } else {
                        Button("开启上传", systemImage: "wifi") { Task { await model.start() } }
                            .accessibilityIdentifier("startLANUpload")
                    }
                } footer: {
                    Text("在同一 Wi‑Fi 下，用电脑或手机浏览器打开网址，也可以扫描二维码。上传时请保持此页面打开。")
                }
                if let lastImport = model.lastImport {
                    Section("最近导入") {
                        Label(lastImport, systemImage: "checkmark.circle")
                    }
                }
                if let error = model.error {
                    Section {
                        Label(error, systemImage: "exclamationmark.circle")
                    }
                }
            }
            .navigationTitle("局域网上传")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                        .accessibilityIdentifier("closeLANUpload")
                }
            }
        }
    }

    private func qrCode(for address: URL) -> UIImage? {
        let generator = CIFilter.qrCodeGenerator()
        generator.message = Data(address.absoluteString.utf8)
        generator.correctionLevel = "M"
        guard let output = generator.outputImage else { return nil }
        let context = CIContext()
        guard let image = context.createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: image)
    }
}
