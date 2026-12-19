import AppKit
import ROMCatalog
import SwiftUI

@MainActor
struct DSSystemSetupSheet: View {
    let profile: DSSystemProfile
    let notice: String?
    @Environment(\.dismiss) private var dismiss
    @State private var images: DSSystemImages?
    @State private var result: String?
    @State private var importedImages = false
    @State private var useBuiltIn = false
    @State private var dnsAddress = ""
    @State private var savedDNS = ""
    @State private var dnsStatus: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            Text("DS 系统资料").font(.title2.weight(.semibold))
            if let notice, !importedImages {
                Text(notice).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            Toggle("仅使用内置 BIOS 和固件", isOn: Binding(
                get: { useBuiltIn },
                set: { changeSystemSource($0) }
            ))
            if !useBuiltIn {
                Grid(alignment: .leading, horizontalSpacing: 23, verticalSpacing: 8) {
                    ForEach(DSSystemImages.Kind.allCases, id: \.self) { image in
                        let state = images?.status(image) ?? .missing
                        GridRow {
                            Text(image.rawValue).font(.callout.monospaced())
                            Label(label(for: state), systemImage: state == .available ? "checkmark.circle" : "exclamationmark.circle")
                                .font(.callout)
                                .foregroundStyle(state == .available ? Color.green : StudioTheme.secondary)
                        }
                    }
                }
            }
            Text("选择装有原机 BIOS 和 DS 模式固件的目录。模拟器会把设置写入工作副本，保留原文件。")
                .font(.callout).foregroundStyle(StudioTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let result { Text(result).font(.callout).fixedSize(horizontal: false, vertical: true) }
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                Text("DS 联网 DNS").font(.headline)
                HStack {
                    TextField("DS 自定义 DNS", text: $dnsAddress, prompt: Text("留空使用内核默认 DNS"))
                        .labelsHidden()
                        .onSubmit(saveDNS)
                    Button("保存 DNS", action: saveDNS)
                        .disabled(dnsAddress == savedDNS)
                }
                Text("可填写社区 WFC 服务提供的 IPv4 地址。下次单人启动时应用到第一组 Wi-Fi 连接。")
                    .font(.callout).foregroundStyle(StudioTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let dnsStatus { Text(dnsStatus).font(.callout).fixedSize(horizontal: false, vertical: true) }
            }
            HStack {
                Spacer()
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("导入 DS 系统资料…", action: chooseFolder).buttonStyle(.borderedProminent)
            }
        }
        .padding(24)
        .frame(width: 440)
        .onAppear {
            refresh()
            savedDNS = profile.customDNS?.address ?? ""
            dnsAddress = savedDNS
        }
    }

    private func label(for status: DSSystemImages.Status) -> String {
        switch status {
        case .available: "格式匹配"
        case .missing: "缺少"
        case .invalid: "格式不符"
        }
    }

    private func refresh() {
        useBuiltIn = profile.usesBuiltIn
        images = profile.selectedImages
    }

    private func changeSystemSource(_ enabled: Bool) {
        do {
            try profile.setUseBuiltIn(enabled)
            refresh()
            result = "下次启动 DS 游戏时应用。"
        } catch { result = RuntimeAlerts.message(for: error) }
    }

    private func saveDNS() {
        let entered = dnsAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        let custom = DSNetworkDNS(entered)
        guard entered.isEmpty || custom != nil else {
            dnsStatus = "请输入有效的 IPv4 DNS 地址。"
            return
        }
        do {
            try profile.setCustomDNS(custom)
            savedDNS = custom?.address ?? ""
            dnsAddress = savedDNS
            dnsStatus = custom == nil ? "已恢复内核默认 DNS。" : "已保存 DNS。重新启动 DS 游戏时生效。"
        } catch { dnsStatus = error.localizedDescription }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.message = "选择包含 bios7.bin、bios9.bin 和 DS 模式固件的目录。"
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        let accessed = folder.startAccessingSecurityScopedResource()
        defer { if accessed { folder.stopAccessingSecurityScopedResource() } }
        let candidate = DSSystemImages(folder: folder)
        guard candidate.isComplete else {
            let needs = DSSystemImages.Kind.allCases.compactMap { image in
                let state = candidate.status(image)
                return state == .available ? nil : "\(image.rawValue)（\(label(for: state))）"
            }
            result = needs.joined(separator: "、")
            return
        }
        do {
            try profile.install(from: folder)
            refresh()
            importedImages = true
            result = "已导入。重新打开 DS 游戏时会使用这套资料。"
        } catch { result = RuntimeAlerts.message(for: error) }
    }
}
