import Foundation

enum MessagePreview {
    static let preferenceKey = "mailbell.showMessagePreview"
    static let byteLimit = 4096

    static func decode(_ data: Data, part: PreviewPart) -> String? {
        guard data.count <= byteLimit, let bytes = transferDecoded(data, encoding: part.encoding),
              let text = decodeText(bytes, charset: part.charset) else { return nil }
        let plain = part.subtype == "HTML" ? plainText(text) : text
        let lines = plain.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        var reply: [String] = []
        for line in lines {
            if line.hasPrefix(">") || line == "--" || line.hasPrefix("-----Original Message-----")
                || line.hasPrefix("---------- Forwarded message") || line.hasPrefix("Sent from my ") { break }
            let normalized = line.folding(options: .widthInsensitive, locale: nil)
            if normalized.hasSuffix(":") {
                let attribution = normalized.hasSuffix("wrote:") || normalized.contains("@")
                if attribution && line.hasPrefix("On ") { break }
                if attribution, let start = reply.suffix(2).lastIndex(where: {
                    $0.hasPrefix("On ") || ($0.contains("<") && $0.contains("@") && $0.contains(">"))
                }) {
                    reply.removeSubrange(start...)
                    break
                }
                if normalized == "wrote:" || normalized.contains("@") { break }
            }
            reply.append(line)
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
                var tail = remaining.drop(while: { $0 == 32 || $0 == 9 })
                if tail.first == 13 { tail = tail.dropFirst() }
                if tail.first == 10 {
                    remaining = tail.dropFirst()
                } else if remaining.count >= 2, let hex = String(data: remaining.prefix(2), encoding: .ascii),
                          let value = UInt8(hex, radix: 16) {
                    bytes.append(value)
                    remaining = remaining.dropFirst(2)
                } else if !remaining.isEmpty {
                    bytes.append(first)
                }
            }
            return bytes
        default:
            return data
        }
    }

    private static func decodeText(_ bytes: Data, charset: String) -> String? {
        let declared = MIMEHeaderDecoder.stringEncoding(forCharset: charset[...])
        let encoding: String.Encoding = declared == .ascii ? .utf8 : declared
        for length in 0...min(3, bytes.count) {
            if let text = String(data: bytes.dropLast(length), encoding: encoding) {
                return text
            }
        }
        let firstLine = bytes.prefix { $0 != 10 && $0 != 13 }
        return String(data: firstLine, encoding: encoding)
    }

    private static func plainText(_ html: String) -> String {
        var text = ""
        var remaining = html[...]
        var hidden: String?
        while let start = remaining.firstIndex(of: "<") {
            if hidden == nil { text += remaining[..<start] }
            remaining = remaining[remaining.index(after: start)...]
            if remaining.hasPrefix("!--") {
                let end = remaining.range(of: "-->")?.upperBound ?? remaining.endIndex
                remaining = remaining[end...]
                continue
            }
            guard let end = tagEnd(in: remaining) else { return decodeEntities(text) }
            let tag = remaining[..<end].lowercased()
            remaining = remaining[remaining.index(after: end)...]
            let name = tag.prefix { !$0.isWhitespace }
            if let hiddenTag = hidden {
                hidden = name == "/\(hiddenTag)" ? nil : hiddenTag
            } else if ["script", "style", "head"].contains(name) {
                hidden = String(name)
            } else if name == "blockquote" || tag.contains("gmail_quote") || tag.contains("gmail_signature")
                        || tag.contains("moz-cite-prefix") || tag.contains("divrplyfwdmsg") {
                return decodeEntities(text)
            } else if ["br", "br/", "div", "p", "li", "tr", "td", "th", "h1", "h2", "h3", "h4", "h5", "h6"]
                .contains(name.trimmingCharacters(in: CharacterSet(charactersIn: "/"))) {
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
        text = text.replacingOccurrences(of: "&eacute;", with: "é").replacingOccurrences(of: "&Eacute;", with: "É")
        for (entity, value) in [
            ("&nbsp;", " "), ("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'"),
            ("&rsquo;", "’"), ("&mdash;", "—"), ("&hellip;", "…"), ("&zwnj;", ""),
            ("&ldquo;", "“"), ("&rdquo;", "”"), ("&lsquo;", "‘"), ("&ndash;", "–"),
            ("&copy;", "©"), ("&reg;", "®"), ("&trade;", "™"), ("&bull;", "•"),
            ("&lt;", "<"), ("&gt;", ">"), ("&amp;", "&")
        ] {
            text = text.replacingOccurrences(of: entity, with: value, options: .caseInsensitive)
        }
        return text
    }
}
