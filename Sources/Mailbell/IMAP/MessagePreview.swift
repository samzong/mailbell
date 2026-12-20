import Foundation

enum MessagePreview {
    static let preferenceKey = "mailbell.showMessagePreview"
    static let byteLimit = 4096

    static func decode(_ data: Data, part: PreviewPart) -> String? {
        guard data.count <= byteLimit, let bytes = transferDecoded(data, encoding: part.encoding),
              let text = decodeText(bytes, charset: part.charset) else { return nil }
        let plain = part.subtype == "HTML" ? plainText(text) : text
        let lines = plain.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        let reply = lines.prefix { line in
            !line.hasPrefix(">") && line != "--" && !line.hasPrefix("-----Original Message-----")
                && !line.hasPrefix("Sent from my ") && !line.hasPrefix("发自我的")
                && !(line.hasPrefix("On ") && line.hasSuffix("wrote:"))
                && !line.hasSuffix("写道：") && !line.hasSuffix("写道:")
        }
        let preview = NotificationText.singleLine(reply.joined(separator: " "))
        guard !preview.isEmpty else { return nil }
        return preview.count > 100 ? String(preview.prefix(99)) + "…" : preview
    }

    private static func transferDecoded(_ data: Data, encoding: String) -> Data? {
        switch encoding {
        case "BASE64":
            let encoded = data.filter { ![9, 10, 13, 32].contains($0) }
            return Data(base64Encoded: encoded.dropLast(encoded.count % 4))
        case "QUOTED-PRINTABLE":
            var bytes = Data()
            var remaining = data[...]
            while let first = remaining.popFirst() {
                guard first == 61 else {
                    bytes.append(first)
                    continue
                }
                if remaining.first == 13 { remaining = remaining.dropFirst() }
                if remaining.first == 10 {
                    remaining = remaining.dropFirst()
                    continue
                }
                guard remaining.count >= 2 else { break }
                guard let hex = String(data: remaining.prefix(2), encoding: .ascii),
                      let value = UInt8(hex, radix: 16) else { return nil }
                bytes.append(value)
                remaining = remaining.dropFirst(2)
            }
            return bytes
        default:
            return data
        }
    }

    private static func decodeText(_ bytes: Data, charset: String) -> String? {
        let encoding = MIMEHeaderDecoder.stringEncoding(forCharset: charset[...])
        for length in 0...min(3, bytes.count) {
            if let text = String(data: bytes.dropLast(length), encoding: encoding) {
                return text
            }
        }
        return nil
    }

    private static func plainText(_ html: String) -> String {
        var text = ""
        let source = html.replacingOccurrences(of: #"(?s)<!--.*?(?:-->|\z)"#, with: "", options: .regularExpression)
        var remaining = source[...]
        var hidden: String?
        while let start = remaining.firstIndex(of: "<") {
            if hidden == nil { text += remaining[..<start] }
            remaining = remaining[remaining.index(after: start)...]
            guard let end = tagEnd(in: remaining) else { return decodeEntities(text) }
            let tag = remaining[..<end].lowercased()
            remaining = remaining[remaining.index(after: end)...]
            let name = tag.prefix { !$0.isWhitespace }
            if let hiddenTag = hidden {
                if name == "/\(hiddenTag)" { hidden = nil }
            } else if ["script", "style", "head"].contains(name) {
                hidden = String(name)
            } else if name == "blockquote" || tag.contains("gmail_quote") || tag.contains("gmail_signature")
                        || tag.contains("moz-cite-prefix") || tag.contains("divrplyfwdmsg") {
                return decodeEntities(text)
            } else if ["br", "br/", "div", "/div", "p", "/p", "li", "/li", "tr", "/tr"].contains(name) {
                text += "\n"
            }
        }
        if hidden == nil { text += remaining }
        return decodeEntities(text)
    }

    private static func tagEnd(in html: Substring) -> String.Index? {
        var quote: Character?
        for index in html.indices {
            let char = html[index]
            if char == quote {
                quote = nil
            } else if quote == nil {
                if char == ">" { return index }
                if char == "\"" || char == "'" { quote = char }
            }
        }
        return nil
    }

    private static func decodeEntities(_ input: String) -> String {
        var text = input.replacing(#/&#([xX]?)([0-9a-fA-F]{1,8});/#) { match in
            guard let code = UInt32(match.2, radix: match.1.isEmpty ? 10 : 16),
                  let scalar = UnicodeScalar(code) else { return " " }
            return String(scalar)
        }
        for (entity, value) in [
            ("&nbsp;", " "), ("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'"),
            ("&lt;", "<"), ("&gt;", ">"), ("&amp;", "&")
        ] {
            text = text.replacingOccurrences(of: entity, with: value, options: .caseInsensitive)
        }
        return text
    }
}
