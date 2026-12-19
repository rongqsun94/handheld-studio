import Foundation
import StudioCoreSupport
import SwiftUI
import UniformTypeIdentifiers

struct GameCheat: Codable, EmulationCheatEntry, Identifiable, Equatable, Sendable {
    var id = UUID()
    var name: String
    var code: String
    var enabled: Bool

    static let maximumEntries = 64

    static func readAzaharList(_ url: URL) throws -> [Self] {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        let limit = 512 * 1_024
        let data = try input.read(upToCount: limit + 1) ?? Data()
        guard data.count <= limit, let text = String(data: data, encoding: .utf8), !text.utf8.contains(0) else {
            throw StudioError("请选择 512 KiB 以内的 UTF-8 作弊码文本。")
        }

        let content = text.first == "\u{FEFF}" ? text.dropFirst() : text[...]
        var entries: [Self] = []
        var name = String(url.deletingPathExtension().lastPathComponent.prefix(80))
        var lines: [String] = []

        func saveEntry() throws {
            guard !lines.isEmpty else { return }
            guard entries.count < Self.maximumEntries else {
                throw StudioError("每款游戏最多可保存 \(Self.maximumEntries) 条作弊码。")
            }
            entries.append(Self(name: name, code: lines.joined(separator: "\n"), enabled: false))
            lines.removeAll(keepingCapacity: true)
        }

        for (index, row) in content.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated() {
            let line = row.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("*") else { continue }
            if line.hasPrefix("["), line.hasSuffix("]") {
                try saveEntry()
                name = line.dropFirst().dropLast().trimmingCharacters(in: .whitespaces)
                guard (1...80).contains(name.count) else {
                    throw StudioError("第 \(index + 1) 行的名称需为 1 至 80 个字符。")
                }
            } else {
                let words = line.split(whereSeparator: \.isWhitespace)
                guard words.count == 2, words.allSatisfy({ word in
                    word.utf8.count == 8 && word.utf8.allSatisfy { byte in
                        (48...57).contains(byte) || (65...70).contains(byte) || (97...102).contains(byte)
                    }
                }) else { throw StudioError("第 \(index + 1) 行不是有效的 Gateway 代码。") }
                lines.append(words.joined(separator: " ").uppercased())
            }
        }
        try saveEntry()
        guard !entries.isEmpty else { throw StudioError("这个文件没有可导入的 Gateway 作弊码。") }
        return entries
    }
}

@MainActor
struct CheatEditor: View {
    let platform: Platform
    let apply: @MainActor ([GameCheat]) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var entries: [GameCheat]
    @State private var selection: GameCheat.ID?
    @State private var errorMessage: String?
    @State private var importing = false
    @State private var applying = false

    init(platform: Platform, entries: [GameCheat], apply: @escaping @MainActor ([GameCheat]) async throws -> Void) {
        self.platform = platform
        self.apply = apply
        _entries = State(initialValue: entries)
        _selection = State(initialValue: entries.first?.id)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("游戏作弊码").font(.title2.weight(.semibold))
            HStack(alignment: .top, spacing: 16) {
                List(selection: $selection) {
                    ForEach(entries) { entry in
                        Label(entry.name.isEmpty ? "未命名" : entry.name,
                              systemImage: entry.enabled ? "checkmark.circle.fill" : "circle")
                            .lineLimit(1)
                            .tag(entry.id)
                    }
                }
                .frame(width: 180)
                .accessibilityLabel("作弊码列表")

                if let index = entries.firstIndex(where: { $0.id == selection }) {
                    editor($entries[index])
                } else {
                    Text("添加一条作弊码后，在这里编辑。")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(height: 235)
            if let errorMessage {
                Text(errorMessage).font(.callout).foregroundStyle(.red)
            }
            HStack(spacing: 10) {
                Button {
                    let entry = GameCheat(name: "", code: "", enabled: true)
                    entries.append(entry)
                    selection = entry.id
                    errorMessage = nil
                } label: { Label("添加", systemImage: "plus") }
                    .disabled(entries.count >= GameCheat.maximumEntries)

                Button(role: .destructive) {
                    entries.removeAll { $0.id == selection }
                    selection = entries.first?.id
                    errorMessage = nil
                } label: { Label("删除", systemImage: "minus") }
                    .disabled(selection == nil)
                if platform == .threeDS {
                    Button("导入 Azahar 文本…") { importing = true }
                        .disabled(importing || entries.count >= GameCheat.maximumEntries)
                }
                Spacer()
                if applying {
                    ProgressView().controlSize(.small).accessibilityLabel("正在应用作弊码")
                }
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("应用", action: submit)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(importing)
            }
        }
        .disabled(applying)
        .interactiveDismissDisabled(applying)
        .padding(22)
        .frame(width: 610)
        .tint(StudioTheme.orange)
        .fileImporter(isPresented: $importing, allowedContentTypes: [.plainText]) { result in
            do { try addAzaharEntries(from: result.get()) }
            catch { errorMessage = error.localizedDescription }
        }
    }

    private func submit() {
        guard !applying else { return }
        let draft = entries
        errorMessage = nil
        applying = true
        Task {
            defer { applying = false }
            do {
                try await apply(draft)
                dismiss()
            } catch is CancellationError {
                dismiss()
            } catch {
                errorMessage = RuntimeAlerts.message(for: error)
            }
        }
    }

    private func addAzaharEntries(from url: URL) throws {
        let added = try GameCheat.readAzaharList(url).filter { candidate in
            !entries.contains { $0.name == candidate.name && $0.code == candidate.code }
        }
        guard entries.count + added.count <= GameCheat.maximumEntries else {
            throw StudioError("每款游戏最多可保存 \(GameCheat.maximumEntries) 条作弊码。")
        }
        guard let first = added.first else { throw StudioError("这些作弊码已在列表中。") }
        entries.append(contentsOf: added)
        selection = first.id
        errorMessage = nil
    }

    private func editor(_ entry: Binding<GameCheat>) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("名称", text: entry.name).textFieldStyle(.roundedBorder)
            Toggle("启用", isOn: entry.enabled)
            TextEditor(text: entry.code)
                .font(.system(.body, design: .monospaced))
                .padding(4)
                .border(.secondary.opacity(0.4))
                .accessibilityLabel("代码")
            Text(formatHint)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var formatHint: String {
        switch platform {
        case .gb, .gbc: "GameShark 使用 8 位十六进制。Game Genie 使用 XXX-XXX 或 XXX-XXX-XXX。"
        case .gba: "CodeBreaker 是 8＋4 位十六进制，GameShark 是 8＋8 位。每行输入一组。"
        case .ds: "Action Replay 每行输入两组 8 位十六进制，用空格分隔。"
        case .threeDS: "Gateway 每行输入两组 8 位十六进制。导入的条目默认停用。"
        case .switchConsole: ""
        }
    }
}
