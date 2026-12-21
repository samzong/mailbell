import Foundation

struct PreviewPart {
    let section: String
    let subtype: String
    let charset: String
    let encoding: String
    var octets: Int?
    var isPrimaryAlternative = false

    static func readResponse(
        _ first: String, structure: Bool, connection: any IMAPClientTransport
    ) async throws -> (String, Data?)? {
        var line = first
        var literal: Data?
        var valid = true
        var remaining = 65536 - first.utf8.count
        while line.hasSuffix("}") {
            guard let size = IMAPParser.parseLiteralSize(line), size >= 0, size <= remaining,
                  structure || (literal == nil && size <= MessagePreview.byteLimit) else {
                throw IMAPClient.IMAPError.unexpected("Invalid preview size")
            }
            let bytes = try await connection.readBytes(size)
            if structure {
                guard let start = line.lastIndex(of: "{") else {
                    throw IMAPClient.IMAPError.unexpected("Invalid MIME metadata")
                }
                let value = String(data: bytes, encoding: .utf8)
                if value == nil { valid = false }
                let escaped = (value ?? "").replacingOccurrences(of: "\\", with: "\\\\")
                    .replacingOccurrences(of: "\"", with: "\\\"")
                line.replaceSubrange(start..., with: "\"\(escaped)\"")
            } else {
                literal = bytes
            }
            let tail = try await connection.readLine()
            remaining -= size + tail.utf8.count
            line += tail
        }
        return valid ? (line, literal) : nil
    }

    static func parse(_ line: String, uid: Int) -> PreviewPart? {
        attribute("BODYSTRUCTURE", in: line, uid: uid)?.preview(path: [])
    }

    func body(in line: String, literal: Data?, uid: Int) -> Data? {
        guard let value = Self.attribute("BODY[\(section)]<0>", in: line, uid: uid) else { return nil }
        if let literal, value.text == "{\(literal.count)}" { return literal }
        guard case .string(let text) = value, text != "NIL", literal == nil else { return nil }
        return Data(text.utf8)
    }

    private static func attribute(_ name: String, in line: String, uid: Int) -> Field? {
        guard line.utf8.count <= 65536, let start = line.firstIndex(of: "(") else { return nil }
        let scanner = Scanner(string: String(line[start...]))
        guard let attributes = Field.read(scanner, depth: 0)?.items, scanner.isAtEnd,
              attributes.count.isMultiple(of: 2) else { return nil }
        var result: Field?
        var matchesUID = false
        for index in stride(from: 0, to: attributes.count, by: 2) {
            let key = attributes[index].text
            let value = attributes[index + 1]
            if key == "UID" { matchesUID = value.text == String(uid) }
            if key == name { result = value }
        }
        return matchesUID ? result : nil
    }
}

private enum Field {
    case string(String)
    case list([Field])

    var text: String? {
        if case .string(let value) = self { return value.uppercased() }
        return nil
    }

    var items: [Field]? {
        if case .list(let fields) = self { return fields }
        return nil
    }

    static func read(_ scanner: Scanner, depth: Int) -> Field? {
        guard depth < 24 else { return nil }
        if scanner.scanString("(") != nil {
            var items: [Field] = []
            while scanner.scanString(")") == nil {
                guard let field = read(scanner, depth: depth + 1) else { return nil }
                items.append(field)
            }
            return .list(items)
        }
        if scanner.scanString("\"") != nil {
            scanner.charactersToBeSkipped = nil
            defer { scanner.charactersToBeSkipped = .whitespacesAndNewlines }
            var text = ""
            let special = CharacterSet(charactersIn: "\\\"")
            while !scanner.isAtEnd {
                text += scanner.scanUpToCharacters(from: special) ?? ""
                if scanner.scanString("\"") != nil { return .string(text) }
                guard scanner.scanString("\\") != nil, let next = scanner.scanCharacter(),
                      next == "\"" || next == "\\" else { return nil }
                text.append(next)
            }
            return nil
        }
        let delimiters = CharacterSet(charactersIn: "()\" ").union(.whitespacesAndNewlines)
        return scanner.scanUpToCharacters(from: delimiters).map { .string($0.uppercased()) }
    }

    func preview(path: [Int]) -> PreviewPart? {
        guard let fields = items, let first = fields.first else { return nil }
        if first.items != nil {
            let parts = fields.prefix { $0.items != nil }
            guard parts.count < fields.count,
                  let kind = fields[parts.count].text,
                  ["MIXED", "RELATED", "ALTERNATIVE", "SIGNED"].contains(kind),
                  allowsInline(parameters: parts.count + 1, disposition: parts.count + 2) else { return nil }
            if kind == "SIGNED" { return first.preview(path: path + [1]) }
            var html: PreviewPart?
            for (index, child) in parts.enumerated() {
                guard var part = child.preview(path: path + [index + 1]) else { continue }
                if path.isEmpty, kind == "ALTERNATIVE", parts.count == 2, index == 0,
                   part.section == "1", part.subtype == "PLAIN",
                   let second = parts[1].items, second.count >= 2, second[0].text == "TEXT", second[1].text == "HTML" {
                    part.isPrimaryAlternative = true
                }
                if kind != "ALTERNATIVE" || part.subtype == "PLAIN" { return part }
                html = part
            }
            return html
        }
        guard fields.count >= 8, first.text == "TEXT", fields[6].text != "0",
              let subtype = fields[1].text, ["PLAIN", "HTML"].contains(subtype),
              let encoding = fields[5].text,
              ["7BIT", "8BIT", "QUOTED-PRINTABLE", "BASE64"].contains(encoding),
              allowsInline(parameters: 2, disposition: 9) else { return nil }
        let section = path.isEmpty ? "1" : path.map(String.init).joined(separator: ".")
        let charset = fields[2].parameter("CHARSET") ?? "UTF-8"
        return PreviewPart(
            section: section, subtype: subtype, charset: charset, encoding: encoding,
            octets: fields[6].text.flatMap(Int.init)
        )
    }

    private func allowsInline(parameters: Int, disposition: Int) -> Bool {
        guard let fields = items else { return false }
        if fields.indices.contains(parameters), fields[parameters].hasFilename { return false }
        guard fields.indices.contains(disposition), fields[disposition].text != "NIL" else { return true }
        guard let values = fields[disposition].items, values.first?.text == "INLINE" else { return false }
        return values.count == 1 || !values[1].hasFilename
    }

    private var hasFilename: Bool {
        guard let items else { return text != "NIL" }
        return stride(from: 0, to: items.count, by: 2).contains { index in
            guard let key = items[index].text else { return true }
            return key.hasPrefix("NAME") || key.hasPrefix("FILENAME")
        }
    }

    private func parameter(_ key: String) -> String? {
        guard let items else { return nil }
        for index in stride(from: 0, to: items.count - 1, by: 2) where items[index].text == key {
            return items[index + 1].text
        }
        return nil
    }
}
