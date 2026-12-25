import Foundation

struct MessagePreview {
    let text: String?
    let completePlainText: String?
    /// What the Copy Code finder reads, before any shortening for display. Kept only in memory.
    let codeText: VerificationCode.Body

    static let preferenceKey = "mailbell.showMessagePreview"
    static let byteLimit = 4096

    init?(data: Data, part: PreviewPart) {
        var complete = part.octets == data.count && data.count < Self.byteLimit
        guard data.count <= Self.byteLimit,
              let bytes = Self.transferDecoded(data, encoding: part.encoding, complete: &complete),
              let decoded = Self.decodeText(bytes, charset: part.charset, complete: &complete) else { return nil }
        let validCharset = part.charset == "UTF-8" || (part.charset == "US-ASCII" && bytes.allSatisfy { $0 < 128 })
        completePlainText = part.isPrimaryAlternative && complete && validCharset ? decoded : nil
        let isHTML = part.subtype == "HTML"
        text = Self.summary(Self.replyCut(isHTML ? Self.plainText(decoded, for: .display).text : decoded).reply)
        let (plain, quoted) = isHTML ? Self.plainText(decoded, for: .codes) : (decoded, "")
        let (reply, rest) = Self.replyCut(plain, for: .codes)
        codeText = VerificationCode.Body(
            text: reply.joined(separator: "\n"), rest: (rest + [quoted]).joined(separator: "\n"),
            isComplete: complete, isHTML: isHTML
        )
    }

    private static func summary(_ reply: [String]) -> String? {
        let preview = NotificationText.singleLine(reply.joined(separator: " "))
        guard !preview.isEmpty else { return nil }
        return preview.count > 100 ? String(preview.prefix(99)) + "…" : preview
    }

    private static let quoteMarkers = [
        "-------- Forwarded Message", "Begin forwarded message:"
    ]

    /// What a text is read for. Codes need more care than the displayed
    /// preview: text that display drops may hold a second number.
    enum Purpose { case display, codes }

    /// The lines before quoted text, a signature or a forwarded message, and the lines after.
    /// For codes, a line that holds a bare address and ends with ":"
    /// ("…your Google Account sam@example.com… Your verification code is:")
    /// does not start a reply; one that names a sender ("Sam <sam@example.com>") does.
    private static func replyCut(
        _ plain: String, for purpose: Purpose = .display
    ) -> (reply: [String], rest: [String]) {
        let forCodes = purpose == .codes
        let lines = plain.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        var reply: [String] = []
        for (index, line) in lines.enumerated() {
            if forCodes, startsQuotedMail(lines, at: index) { return (reply, Array(lines[index...])) }
            if line.hasPrefix(">") || line == "--" || line.hasPrefix("-----Original Message-----")
                || line.hasPrefix("---------- Forwarded message") || line.hasPrefix("Sent from my ")
                || quoteMarkers.contains(where: line.hasPrefix) { return (reply, Array(lines[index...])) }
            let normalized = line.folding(options: .widthInsensitive, locale: nil)
            if normalized.hasSuffix(":") {
                if forCodes, normalized.contains("@"), isOwnWording(line) {
                    reply.append(line)
                    continue
                }
                let attribution = normalized.hasSuffix("wrote:") || normalized.contains("@")
                if attribution && line.hasPrefix("On ") { return (reply, Array(lines[index...])) }
                if attribution, let start = reply.suffix(2).lastIndex(where: {
                    $0.hasPrefix("On ") || ($0.contains("<") && $0.contains("@") && $0.contains(">"))
                }) {
                    let removed = Array(reply[start...])
                    reply.removeSubrange(start...)
                    return (reply, removed + lines[index...])
                }
                if normalized.contains("@") || normalized == "wrote:" || (forCodes && normalized.hasSuffix("wrote:")) {
                    return (reply, Array(lines[index...]))
                }
            }
            reply.append(line)
        }
        return (reply, [])
    }

    private static func transferDecoded(_ data: Data, encoding: String, complete: inout Bool) -> Data? {
        switch encoding {
        case "BASE64":
            let encoded = data.filter { ![9, 10, 13, 32].contains($0) }
            complete = complete && encoded.count.isMultiple(of: 4)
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
                    complete = complete && hex.allSatisfy(\.isHexDigit)
                    bytes.append(value)
                    remaining = remaining.dropFirst(2)
                } else {
                    complete = false
                    if !remaining.isEmpty { bytes.append(first) }
                }
            }
            return bytes
        default:
            return data
        }
    }

    private static func decodeText(_ bytes: Data, charset: String, complete: inout Bool) -> String? {
        let declared = MIMEHeaderDecoder.stringEncoding(forCharset: charset[...])
        let encoding: String.Encoding = declared == .ascii ? .utf8 : declared
        for length in 0 ... min(3, bytes.count) {
            if let text = String(data: bytes.dropLast(length), encoding: encoding) { return text }
            complete = false
        }
        let firstLine = bytes.prefix { $0 != 10 && $0 != 13 }
        return String(data: firstLine, encoding: encoding)
    }

    private static let blocks: Set<String> = [
        "br", "div", "p", "li", "tr", "td", "th", "h1", "h2", "h3", "h4", "h5", "h6"
    ]
    private static let quoteClasses = ["gmail_quote", "gmail_signature", "moz-cite-prefix", "divrplyfwdmsg"]

    /// The text of an HTML part, up to its first quote or signature. For codes,
    /// `quoted` is the text after that point, and:
    /// - every tag is a gap, so "<b>482913</b><i>10 min</i>" never reads as one number;
    /// - more elements break the line (`codeBlocks`);
    /// - a line break in the source is a space, as a browser shows it, so
    ///   "code is⏎<b>482913</b>" stays one sentence;
    /// - a zero-width or combining character right after a tag mark is dropped
    ///   (`withoutJoinedMarks`).
    private static func plainText(_ html: String, for purpose: Purpose) -> (text: String, quoted: String) {
        let forCodes = purpose == .codes
        let html = forCodes ? withoutJoinedMarks(withBreaksAsSpaces(html)) : html
        var text = ""
        var beforeQuote: String?
        var remaining = html[...]
        var hidden: String?
        let result = {
            (decodeEntities(beforeQuote ?? text), beforeQuote == nil ? "" : decodeEntities(text))
        }
        while let start = remaining.firstIndex(of: "<") {
            if hidden == nil { text += remaining[..<start] }
            remaining = remaining[remaining.index(after: start)...]
            // "valid for <10 minutes": for codes, a "<" that starts no tag is text, as a browser shows it.
            if forCodes, hidden == nil, let next = remaining.first, !next.isLetter, !"/!?".contains(next) {
                text += "<"
                continue
            }
            guard let tag = readTag(&remaining) else { return result() }
            let name = tag.prefix { !$0.isWhitespace }
            let element = name.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if let hiddenTag = hidden {
                hidden = name == "/\(hiddenTag)" ? nil : hiddenTag
            } else if ["script", "style", "head"].contains(name) {
                hidden = String(name)
            } else if name == "blockquote" || quoteClasses.contains(where: tag.contains) {
                guard forCodes else { return result() }
                if beforeQuote == nil {
                    beforeQuote = text
                    text = ""
                }
                text += "\n"
            } else {
                text += gap(for: element, forCodes: forCodes)
            }
        }
        if hidden == nil { text += remaining }
        return result()
    }

    private static func withBreaksAsSpaces(_ html: String) -> String {
        // Not where the mail keeps its own line breaks: "white-space: pre", "pre-wrap" or "pre-line".
        if html.contains("<pre") || html.contains(#/white-space:\s*pre/#) { return html }
        // A CRLF is one Character, so a pattern of "\r" or "\n" would not match it.
        return html.split(whereSeparator: \.isNewline).joined(separator: " ")
    }

    /// A zero-width or combining character joins the ">" before it into one
    /// Character that is not ">", and the tag would run on to the next ">". Such
    /// a character right after "<", ">" or a quote mark shows nothing, so for
    /// codes it is dropped.
    private static func withoutJoinedMarks(_ html: String) -> String {
        let marks = "<>\"'".unicodeScalars
        guard html.contains(where: { $0.unicodeScalars.count > 1 && marks.contains($0.unicodeScalars.first ?? " ") })
        else { return html }
        var kept = String.UnicodeScalarView()
        var mark: Unicode.Scalar?
        for scalar in html.unicodeScalars {
            if let mark, String(String.UnicodeScalarView([mark, scalar])).count == 1 { continue }
            kept.append(scalar)
            mark = marks.contains(scalar) ? scalar : nil
        }
        return String(kept)
    }

    /// Moves past the tag that starts `remaining` and returns it in lower case:
    /// "" for a comment, nil when the tag never ends.
    private static func readTag(_ remaining: inout Substring) -> String? {
        if remaining.hasPrefix("!--") {
            remaining = remaining[(remaining.range(of: "-->")?.upperBound ?? remaining.endIndex)...]
            return ""
        }
        guard let end = tagEnd(in: remaining) else { return nil }
        defer { remaining = remaining[remaining.index(after: end)...] }
        return remaining[..<end].lowercased()
    }

    /// What a tag leaves in the text: a line break, a space or nothing.
    private static func gap(for element: String, forCodes: Bool) -> String {
        if element.isEmpty { return "" }
        if blocks.contains(element) || (forCodes && codeBlocks.contains(element)) { return "\n" }
        return forCodes ? " " : ""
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
            ("&nbsp;", " "), ("&ensp;", " "), ("&emsp;", " "), ("&thinsp;", " "), ("&shy;", ""),
            ("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'"),
            ("&rsquo;", "’"), ("&mdash;", "—"), ("&hellip;", "…"), ("&zwnj;", ""),
            ("&ldquo;", "“"), ("&rdquo;", "”"), ("&lsquo;", "‘"), ("&ndash;", "–"),
            ("&copy;", "©"), ("&reg;", "®"), ("&trade;", "™"), ("&bull;", "•"),
            ("&lt;", "<"), ("&gt;", ">"), ("&amp;", "&")
        ] {
            // Literal, or "&nbsp;" before a zero-width or combining character is not found.
            text = text.replacingOccurrences(of: entity, with: value, options: [.caseInsensitive, .literal])
        }
        return text
    }
}
