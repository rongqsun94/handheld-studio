import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct PocketWalkerSetup: View {
    let images: PocketWalkerImages
    let start: ((firmware: URL, eeprom: URL)?) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var firmware: URL?
    @State private var eeprom: URL?
    @State private var starting = false
    @State private var error: String?
    @State private var pickingFirmware = true
    @State private var showFilePicker = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("连接 Pokéwalker").font(.title2.weight(.semibold))
            if images.installed {
                Text("使用这款游戏的计步器资料继续。")
                    .foregroundStyle(.secondary)
                Button("在 Finder 显示配件资料") { NSWorkspace.shared.activateFileViewerSelecting([images.eeprom]) }
                    .disabled(starting)
            } else {
                Text("选择计步器的固件和 EEPROM 备份。应用会为这款游戏保存配件资料的副本。")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                choose("固件 · 48 KiB", file: firmware, isFirmware: true)
                choose("EEPROM · 64 KiB", file: eeprom, isFirmware: false)
            }
            if let error { Text(error).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            HStack {
                if starting { ProgressView().controlSize(.small) }
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction).disabled(starting)
                Button("连接并启动") {
                    guard !starting else { return }
                    let backups: (firmware: URL, eeprom: URL)? = if let firmware, let eeprom {
                        (firmware, eeprom)
                    } else {
                        nil
                    }
                    starting = true
                    error = nil
                    Task {
                        defer { starting = false }
                        do {
                            try await start(backups)
                            dismiss()
                        } catch is CancellationError {
                            return
                        } catch { self.error = RuntimeAlerts.message(for: error) }
                    }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(starting || (!images.installed && (firmware == nil || eeprom == nil)))
            }
        }
        .font(.callout)
        .padding(24)
        .frame(width: 435)
        .interactiveDismissDisabled(starting)
        .fileImporter(isPresented: $showFilePicker, allowedContentTypes: [.data]) { result in
            do {
                let file = try result.get()
                if pickingFirmware { firmware = file }
                else { eeprom = file }
                error = nil
            } catch { self.error = error.localizedDescription }
        }
    }

    private func choose(_ label: String, file: URL?, isFirmware: Bool) -> some View {
        HStack {
            Text(label)
            Spacer()
            if let file {
                Text(file.lastPathComponent).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
            }
            Button(file == nil ? "选择文件…" : "更换…") {
                pickingFirmware = isFirmware
                showFilePicker = true
            }
            .disabled(starting)
            .accessibilityLabel(isFirmware ? "选择计步器固件" : "选择计步器 EEPROM")
        }
    }
}

@MainActor
struct PocketWalkerPanel: View {
    @ObservedObject var accessory: PocketWalkerSession

    var body: some View {
        VStack(alignment: .leading, spacing: 17) {
            Text("Pokéwalker").font(.headline)
            Group {
                if let image = accessory.image {
                    Image(decorative: image, scale: 1)
                        .resizable().interpolation(.none).scaledToFit()
                        .accessibilityLabel("计步器显示屏")
                } else {
                    Color.black
                }
            }
            .frame(width: 180, height: 120)
            .background(.black)
            .clipShape(.rect(cornerRadius: 5))
            HStack(spacing: 7) {
                button(.left, title: "左键", symbol: "arrowtriangle.left.fill")
                button(.middle, title: "中键", symbol: "circle.fill")
                button(.right, title: "右键", symbol: "arrowtriangle.right.fill")
            }
            .disabled(!accessory.running)
            Button { accessory.step() } label: {
                Label("模拟步行", systemImage: "figure.walk")
                    .frame(maxWidth: .infinity)
            }
            .disabled(!accessory.running)
            if let error = accessory.error {
                Text(error).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(16)
        .frame(width: 212)
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .background(StudioTheme.panel)
    }

    private func button(_ key: PocketWalkerSession.ButtonKey, title: String, symbol: String) -> some View {
        Button {} label: {
            Image(systemName: symbol).frame(maxWidth: .infinity, minHeight: 32)
        }
        .buttonStyle(WalkerButtonStyle { accessory.setButton(key, pressed: $0) })
        .accessibilityLabel(title)
        .accessibilityAction { accessory.tap(key) }
        .help(title)
    }
}

private struct WalkerButtonStyle: ButtonStyle {
    let pressed: (Bool) -> Void

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed ? StudioTheme.orange.opacity(0.4) : StudioTheme.line, in: .rect(cornerRadius: 5))
            .onChange(of: configuration.isPressed) { _, down in pressed(down) }
    }
}
