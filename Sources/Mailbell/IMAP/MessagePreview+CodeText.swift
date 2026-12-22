import Foundation

/// What only the Copy Code finder needs from a message text. These rules are
/// stricter than the displayed preview's, which they leave unchanged.
extension MessagePreview {
    /// For codes: a line with an address that is the sender's own wording
    /// ("…confirm your address (sam@example.com) with the code below:",
    /// "Hello sam@example.com:"), not an attribution, which names a sender
    /// ("Example <no-reply@example.com> schrieb:") or a date.
    static func isOwnWording(_ line: String) -> Bool {
        let lower = line.lowercased()
        if lower.hasSuffix("wrote:") { return false }
        // The sender's name or address may hold "code": only the other words count.
        let withoutAddress = lower.split(separator: " ").filter { !$0.contains("@") }.joined(separator: " ")
        if holdsBracketedAddress(lower) { return false }
        if withoutAddress.contains(#/\b(code|passcode|otp|pin)\b/#) { return true }
        // "no-reply@example.com schrieb:" starts with the address; "Hello sam@example.com:" does not.
        if lower.prefix(while: { $0 != " " }).contains("@") { return false }
        return !lower.contains("(") && !withoutAddress.contains(where: \.isNumber)
    }

    /// "<no-reply@example.com>". One pass: a pattern for this would take minutes on a
    /// hostile line of "<@<@<@…".
    private static func holdsBracketedAddress(_ line: String) -> Bool {
        var (isOpen, hasAt) = (false, false)
        for char in line {
            switch char {
            case "<": isOpen = true
            case "@": hasAt = isOpen
            case ">":
                if hasAt { return true }
                (isOpen, hasAt) = (false, false)
            default: break
            }
        }
        return false
    }

    static let senderKeys: Set<String> = ["from", "von", "de", "da", "van", "från", "fra", "od", "от"]

    /// For codes only: a dashed line with words ("---- Original message ----")
    /// or a mail header block ("Da: Example <no-reply@example.com>" above
    /// "Inviato: …"). Previews keep such lines, as relays and forms use them.
    static func startsQuotedMail(_ lines: [String], at index: Int) -> Bool {
        let line = lines[index]
        if ["---", "===", "___"].contains(where: line.hasPrefix), line.contains(where: \.isLetter) { return true }
        guard let key = headerKey(line), let next = lines[(index + 1)...].first(where: { !$0.isEmpty }),
              headerKey(next) != nil else { return false }
        if senderKeys.contains(key) { return true }
        return line.contains("@") && (line.contains("<") || line.contains("[mailto:"))
    }

    /// "Sent" of "Sent: Monday", for a key of one or two words.
    static func headerKey(_ line: String) -> String? {
        guard let colon = line.firstIndex(where: { $0 == ":" || $0 == "：" }) else { return nil }
        // French writes "De : " with a no-break space; Gmail's plain text writes "*From:*".
        let key = line[..<colon].trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "*")))
        guard (1 ... 14).contains(key.count), key.split(separator: " ").count <= 2,
              key.allSatisfy({ $0.isLetter || $0 == " " || $0 == "-" }) else { return nil }
        return key.lowercased()
    }

    /// More block elements, read as line breaks for codes only.
    static let codeBlocks: Set<String> = [
        "center", "section", "article", "header", "footer", "main", "aside", "nav", "table", "tbody", "ul", "ol",
        "dl", "dt", "dd", "hr", "pre", "address", "figure", "figcaption", "form", "fieldset", "caption", "title"
    ]
}
