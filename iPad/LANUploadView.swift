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
        let server = LANTransferServer(
            browserLanguage: LANUploadMessages.browserLanguage,
            browserMessage: { LANUploadMessages.browserMessage(for: $0) }
        ) { [library, weak self] url in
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
            error = (failure as? LANTransferStartError).map(LANUploadMessages.startFailure(for:))
                ?? failure.localizedDescription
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

private enum LANUploadMessages {
    static var browserLanguage: String {
        Bundle.main.preferredLocalizations.first == "en" ? "en" : "zh-Hans"
    }

    static func startFailure(for error: LANTransferStartError) -> String {
        switch error {
        case .noLocalNetwork:
            String(localized: "runtime.lanUpload.startup.noLocalNetwork",
                   defaultValue: "请先连接具有 IPv4 地址的 Wi-Fi 或以太网，再开启上传。", table: "RuntimeAlerts")
        case .alreadyStarting:
            String(localized: "runtime.lanUpload.startup.alreadyStarting",
                   defaultValue: "局域网上传正在启动。", table: "RuntimeAlerts")
        case .unavailable:
            String(localized: "runtime.lanUpload.startup.unavailable",
                   defaultValue: "暂时无法开启局域网上传。请检查网络连接后重试。", table: "RuntimeAlerts")
        }
    }

    static func browserMessage(for message: LANTransferBrowserMessage) -> String {
        switch message {
        case .uploadFailure(let failure):
            uploadFailure(for: failure)
        case .title:
            String(localized: "runtime.lanUpload.browser.title",
                   defaultValue: "Handheld Studio · 上传游戏", table: "RuntimeAlerts")
        case .heading:
            String(localized: "runtime.lanUpload.browser.heading",
                   defaultValue: "上传游戏", table: "RuntimeAlerts")
        case .introduction:
            String(localized: "runtime.lanUpload.browser.introduction",
                   defaultValue: "Handheld Studio 会把游戏按平台加入游戏库。可同时选择多个 GB、GBC、GBA 或 NDS 文件。", table: "RuntimeAlerts")
        case .chooseFiles:
            String(localized: "runtime.lanUpload.browser.chooseFiles",
                   defaultValue: "选择游戏文件", table: "RuntimeAlerts")
        case .submit:
            String(localized: "runtime.lanUpload.browser.submit",
                   defaultValue: "上传到 Handheld Studio", table: "RuntimeAlerts")
        case .progress:
            String(localized: "runtime.lanUpload.browser.progress",
                   defaultValue: "当前文件上传进度", table: "RuntimeAlerts")
        case .fileLimit:
            String(localized: "runtime.lanUpload.browser.fileLimit",
                   defaultValue: "单个文件最大 512 MB。", table: "RuntimeAlerts")
        case .results:
            String(localized: "runtime.lanUpload.browser.results",
                   defaultValue: "上传结果", table: "RuntimeAlerts")
        case .missingToken:
            String(localized: "runtime.lanUpload.browser.missingToken",
                   defaultValue: "请从 Handheld Studio 复制完整的上传链接。", table: "RuntimeAlerts")
        case .importing:
            String(localized: "runtime.lanUpload.browser.importing",
                   defaultValue: "正在识别并加入游戏库…", table: "RuntimeAlerts")
        case .uploadFailed:
            String(localized: "runtime.lanUpload.browser.uploadFailed",
                   defaultValue: "上传失败，请重试。", table: "RuntimeAlerts")
        case .connectionLost:
            String(localized: "runtime.lanUpload.browser.connectionLost",
                   defaultValue: "连接中断。请在 App 中确认上传仍处于开启状态。", table: "RuntimeAlerts")
        case .uploading:
            String(localized: "runtime.lanUpload.browser.uploading",
                   defaultValue: "{index}/{total} 正在上传 {filename}", table: "RuntimeAlerts")
        case .emptyFile:
            String(localized: "runtime.lanUpload.browser.emptyFile",
                   defaultValue: "这是一个空文件。", table: "RuntimeAlerts")
        case .fileTooLarge:
            String(localized: "runtime.lanUpload.browser.fileTooLarge",
                   defaultValue: "文件超过 512 MB。", table: "RuntimeAlerts")
        case .added:
            String(localized: "runtime.lanUpload.browser.added",
                   defaultValue: "{title} · {platform} · 已加入游戏库", table: "RuntimeAlerts")
        case .summary:
            String(localized: "runtime.lanUpload.browser.summary",
                   defaultValue: "已导入 {imported}/{total} 个文件。", table: "RuntimeAlerts")
        }
    }

    private static func uploadFailure(for failure: LANTransferUploadError) -> String {
        switch failure {
        case .badRequest:
            String(localized: "runtime.lanUpload.http.badRequest",
                   defaultValue: "上传请求无效。", table: "RuntimeAlerts")
        case .headersTooLarge:
            String(localized: "runtime.lanUpload.http.headersTooLarge",
                   defaultValue: "上传信息过长。", table: "RuntimeAlerts")
        case .notFound:
            String(localized: "runtime.lanUpload.http.notFound",
                   defaultValue: "页面不存在。", table: "RuntimeAlerts")
        case .forbidden:
            String(localized: "runtime.lanUpload.http.forbidden",
                   defaultValue: "上传链接无效。请在 App 中复制完整链接。", table: "RuntimeAlerts")
        case .unsupported:
            String(localized: "runtime.lanUpload.http.unsupported",
                   defaultValue: "请选择 GB、GBC、GBA 或 NDS 游戏文件。", table: "RuntimeAlerts")
        case .expectation:
            String(localized: "runtime.lanUpload.http.expectation",
                   defaultValue: "浏览器的上传请求不受支持。", table: "RuntimeAlerts")
        case .storage:
            String(localized: "runtime.lanUpload.http.storage",
                   defaultValue: "无法写入文件，请检查设备的可用空间。", table: "RuntimeAlerts")
        case .importFailed:
            String(localized: "runtime.lanUpload.http.importFailed",
                   defaultValue: "App 无法导入此游戏。请确认文件完整，且属于受支持的平台。", table: "RuntimeAlerts")
        case .fileTooLarge:
            String(localized: "runtime.lanUpload.browser.fileLimit",
                   defaultValue: "单个文件最大 512 MB。", table: "RuntimeAlerts")
        }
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
                        Button(copiedAddress == address
                               ? String(localized: "runtime.lanUpload.view.addressCopied", defaultValue: "地址已复制",
                                        table: "RuntimeAlerts")
                               : String(localized: "runtime.lanUpload.view.copyAddress", defaultValue: "复制地址",
                                        table: "RuntimeAlerts"),
                               systemImage: "doc.on.doc") {
                            UIPasteboard.general.url = address
                            copiedAddress = address
                        }
                        Button(String(localized: "runtime.lanUpload.view.stop", defaultValue: "停止接收",
                                      table: "RuntimeAlerts"), role: .destructive, action: model.stop)
                    } else if model.starting {
                        ProgressView(String(localized: "runtime.lanUpload.view.starting", defaultValue: "正在开启…",
                                            table: "RuntimeAlerts"))
                    } else {
                        Button(String(localized: "runtime.lanUpload.view.start", defaultValue: "开启上传",
                                      table: "RuntimeAlerts"), systemImage: "wifi") { Task { await model.start() } }
                            .accessibilityIdentifier("startLANUpload")
                    }
                } footer: {
                    Text(String(localized: "runtime.lanUpload.view.instructions",
                                defaultValue: "在同一 Wi‑Fi 下，用电脑或手机浏览器打开网址，也可以扫描二维码。上传时请保持此页面打开。",
                                table: "RuntimeAlerts"))
                }
                if let lastImport = model.lastImport {
                    Section(String(localized: "runtime.lanUpload.view.recentImport", defaultValue: "最近导入",
                                    table: "RuntimeAlerts")) {
                        Label(lastImport, systemImage: "checkmark.circle")
                    }
                }
                if let error = model.error {
                    Section {
                        Label(error, systemImage: "exclamationmark.circle")
                    }
                }
            }
            .navigationTitle(String(localized: "runtime.lanUpload.view.title", defaultValue: "局域网上传",
                                    table: "RuntimeAlerts"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "runtime.lanUpload.view.done", defaultValue: "完成",
                                  table: "RuntimeAlerts")) { dismiss() }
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
