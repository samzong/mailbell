import Foundation

/// Tests on a whole subject or text: mail that never gets a code.
extension VerificationCode {
    private static let replyPrefixes: Set<String> = [
        "re", "fw", "fwd", "aw", "wg", "tr", "rv", "sv", "antw", "res", "enc", "vs", "odp", "doorst", "vb", "vl",
        "pd", "ynt", "rif", "ilt", "antwort", "svar", "reply", "forwarded", "reenv", "απ", "답장", "전달", "回复",
        "转发", "答复", "回覆", "轉寄", "転送", "返信"
    ]

    /// Subjects of automatic mail, which may repeat a code mail's subject, and the
    /// "(fwd)" that some lists put at the end.
    private static let automaticSubjects = [
        "automatic reply", "auto reply", "auto-reply", "autoreply", "out of office", "automatische antwort",
        "undeliverable", "delivery status notification", "not read:", "out-of-office", "réponse automatique",
        "abwesenheitsnotiz", "(fwd)"
    ]

    /// Whether the subject starts as a reply, a forward or automatic mail,
    /// also behind tags: "Re:", "RE[2]:", "[EXT] Fwd :", "EXTERNAL - Re:",
    /// "[Fwd: …]", "FW - …", "(fwd)", "Antw:", "Automatic reply:".
    static func isReplyOrForward(_ subject: String) -> Bool {
        let start = String(subject.prefix(60)).lowercased().folding(options: .widthInsensitive, locale: nil)
        if automaticSubjects.contains(where: start.contains) { return true }
        let tokens = start.split(whereSeparator: \.isWhitespace).prefix(5).map(String.init)
        let wrappers = CharacterSet(charactersIn: "[](){}<>*|-")
        return tokens.indices.contains { index in
            // "(re: new device)" inside an ordinary subject is not a prefix.
            if tokens[index].hasPrefix("("), index > 0 { return false }
            let core = tokens[index].trimmingCharacters(in: wrappers)
            let stem = String(core.prefix { $0.isLetter })
            // "RE[2]:", "Re(2):", "Fwd.:"
            let tail = core.dropFirst(stem.count).drop { "[](). ".contains($0) || $0.isNumber }
            let next = index + 1 < tokens.count ? tokens[index + 1].first : nil
            let hasColon = tail.first == ":" || (tail.isEmpty && next == ":")
            if index == 0 {
                if ["fw", "fwd"].contains(stem), tail.isEmpty { return true }
                if ["r", "i", "auto", "read"].contains(stem), hasColon { return true }
            }
            return hasColon && replyPrefixes.contains(stem)
        }
    }

    /// A discount or coupon code is not a one-time code, and offer mail is full of numbers.
    static func isOffer(_ text: String) -> Bool {
        let lower = text.lowercased()
        if !offerWords.isDisjoint(with: words(lower)) { return true }
        if ["free shipping", "half price"].contains(where: lower.contains) { return true }
        // "Save 20%", "save up to $10"; not "Example Savings Bank".
        if lower.range(of: #"\bsave (up to )?[$€£]?\d"#, options: .regularExpression) != nil { return true }
        // "$10 off", "€5 off".
        if lower.range(of: #"[$€£]\s?\d+([.,]\d+)? off\b"#, options: .regularExpression) != nil { return true }
        // "20% off"; not "20% offline".
        var search = lower[...]
        while let range = search.range(of: "% off") {
            if range.upperBound == search.endIndex || !search[range.upperBound].isLetter { return true }
            search = search[range.upperBound...]
        }
        return false
    }

    private static let offerWords: Set<String> = ["discount", "coupon", "promo", "voucher", "checkout", "cashback"]
}
