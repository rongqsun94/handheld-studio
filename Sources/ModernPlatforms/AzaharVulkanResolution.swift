import Foundation
import ROMCatalog

public enum AzaharVulkanResolution: Int, CaseIterable, Sendable {
    case native = 1, double, triple, quadruple

    public var title: String { "\(rawValue)×" }

    public enum Issue: LocalizedError, Equatable {
        case titleIDRequired, invalidConfiguration

        public var errorDescription: String? {
            switch self {
            case .titleIDRequired: "此游戏缺少可验证的 3DS Title ID，无法设置 Azahar 的单游戏分辨率。"
            case .invalidConfiguration: "无法安全更新 Azahar 的单游戏设置。请检查该设置文件及所在目录。"
            }
        }
    }

    public static func isAvailable(for game: URL) -> Bool {
        titleID(for: game) != nil
    }

    public static func apply(_ resolution: Self, for game: URL, configurationDirectory: URL) throws {
        guard let title = titleID(for: game) else { throw Issue.titleIDRequired }
        guard configurationDirectory.isFileURL else { throw Issue.invalidConfiguration }
        let configuration = configurationDirectory.standardizedFileURL
        let custom = configuration.appending(path: "custom", directoryHint: .isDirectory)
        let file = custom.appending(path: String(format: "%016llX.ini", title))
        try ensureDirectory(configuration, createParents: true)
        try ensureDirectory(custom, createParents: false)

        let existing: Data
        let type = try typeOfItem(file)
        if let type {
            guard type == .typeRegular else { throw Issue.invalidConfiguration }
            existing = try Data(contentsOf: file)
        } else {
            existing = Data()
        }

        let source = String(decoding: existing, as: UTF8.self)
        guard Data(source.utf8) == existing else { throw Issue.invalidConfiguration }
        let changed = Data(try resolution.applying(to: source).utf8)
        if changed == existing { return }
        guard try typeOfItem(custom) == .typeDirectory, try typeOfItem(file) == type else {
            throw Issue.invalidConfiguration
        }
        try changed.write(to: file, options: .atomic)
    }

    private static func titleID(for game: URL) -> UInt64? {
        return ThreeDSUpdateArchive.baseTitleID(for: game)
    }

    private static func ensureDirectory(_ directory: URL, createParents: Bool) throws {
        if try typeOfItem(directory) == nil {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: createParents)
        }
        guard try typeOfItem(directory) == .typeDirectory else { throw Issue.invalidConfiguration }
    }

    private static func typeOfItem(_ url: URL) throws -> FileAttributeType? {
        do {
            return try FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType
        } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
            return nil
        }
    }

    private func applying(to source: String) throws -> String {
        let settings = [
            ("graphics_api", "2"),
            ("graphics_api\\default", "false"),
            ("graphics_api\\use_global", "false"),
            ("resolution_factor", String(rawValue)),
            ("resolution_factor\\default", "false"),
            ("resolution_factor\\use_global", "false")
        ]
        let renderer = "Renderer"
        let values = Dictionary(uniqueKeysWithValues: settings.map { ("\(renderer)/" + Self.decodedKey($0.0), $0.1) })
        let hasBOM = source.first == "\u{FEFF}"
        let text = String(hasBOM ? source.dropFirst() : source[...]) as NSString
        var found: Set<String> = []
        var group = ""
        var offset = 0
        var insertionIndex: Int?
        var separator: String?
        var lines: [String] = []
        var continued = false
        var quoted = false
        while offset < text.length {
            var end = 0
            var contentsEnd = 0
            text.getLineStart(nil, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: offset, length: 0))
            let body = text.substring(with: NSRange(location: offset, length: contentsEnd - offset))
            let eol = text.substring(with: NSRange(location: contentsEnd, length: end - contentsEnd))
            offset = end
            if separator == nil, !eol.isEmpty { separator = eol }

            let row = body.trimmingCharacters(in: .whitespaces)
            let beginsStatement = !continued && !quoted
            let tokens = Self.scan(body, quoted: quoted)
            continued = tokens.continued
            quoted = tokens.quoted

            var rewritten = body
            if beginsStatement, row.hasPrefix("[") {
                guard let close = row.firstIndex(of: "]") else { throw Issue.invalidConfiguration }
                let name = row[row.index(after: row.startIndex)..<close].trimmingCharacters(in: .whitespaces)
                group = name.caseInsensitiveCompare("general") == .orderedSame ? "" : Self.decodedKey(name)
                if group == renderer, insertionIndex == nil {
                    insertionIndex = lines.count + 1
                }
            } else if beginsStatement, let equals = tokens.equals {
                let key = Self.decodedKey(body[..<equals].trimmingCharacters(in: .whitespaces))
                let fullKey = group.isEmpty ? key : "\(group)/\(key)"
                if let value = values[fullKey] {
                    guard !continued, !quoted else { throw Issue.invalidConfiguration }
                    let current = body[body.index(after: equals)..<(tokens.comment ?? body.endIndex)]
                    let leading = current.prefix(while: \.isWhitespace)
                    let trailing = current.dropFirst(leading.count).reversed().prefix(while: \.isWhitespace).reversed()
                    let comment = tokens.comment.map { body[$0...] } ?? ""
                    rewritten = String(body[...equals]) + leading + value + String(trailing) + comment
                    found.insert(fullKey)
                }
            }
            lines.append(rewritten + eol)
        }
        guard !continued, !quoted else { throw Issue.invalidConfiguration }

        let eol = separator ?? "\n"
        let additions = settings.filter { !found.contains("\(renderer)/" + Self.decodedKey($0.0)) }
            .map { "\($0.0)=\($0.1)" + eol }
        if !additions.isEmpty {
            if let index = insertionIndex {
                if lines[index - 1].last?.isNewline != true { lines[index - 1] += eol }
                lines.insert(contentsOf: additions, at: index)
            } else {
                if let last = lines.last, last.last?.isNewline != true { lines.append(eol) }
                if !lines.isEmpty { lines.append(eol) }
                lines.append("[\(renderer)]" + eol)
                lines.append(contentsOf: additions)
            }
        }
        return (hasBOM ? "\u{FEFF}" : "") + lines.joined()
    }

    // Qt escapes slash-delimited setting names with backslashes and %XX/%UXXXX.
    private static func decodedKey(_ value: String) -> String {
        var rest = value[...]
        var name = ""
        while let character = rest.popFirst() {
            if character == "\\" {
                name += "/"
            } else if character == "%" {
                let unicode = rest.first == "U"
                let digits = rest.dropFirst(unicode ? 1 : 0).prefix(unicode ? 4 : 2)
                if digits.count == (unicode ? 4 : 2), let scalar = UInt32(digits, radix: 16).flatMap(UnicodeScalar.init) {
                    name.unicodeScalars.append(scalar)
                    rest.removeFirst(digits.count + (unicode ? 1 : 0))
                } else {
                    name.append(character)
                }
            } else {
                name.append(character)
            }
        }
        return name
    }

    private static func scan(_ row: String, quoted: Bool)
        -> (equals: String.Index?, comment: String.Index?, continued: Bool, quoted: Bool) {
        var escaped = false
        var quoted = quoted
        var equals: String.Index?
        for index in row.indices {
            let character = row[index]
            if escaped {
                escaped = false
            } else if character == "\\" {
                escaped = true
            } else if character == "\"" {
                quoted.toggle()
            } else if !quoted, character == ";" {
                return (equals, index, false, false)
            } else if !quoted, character == "=", equals == nil {
                equals = index
            }
        }
        return (equals, nil, escaped, quoted)
    }
}
