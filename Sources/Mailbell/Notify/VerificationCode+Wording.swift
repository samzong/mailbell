import Foundation

/// The word lists behind `VerificationCode`, and the tests on words.
extension VerificationCode {
    static func words(_ text: String) -> [String] {
        text.lowercased().split { !$0.isLetter }.map(String.init)
    }

    /// Like `words`, but a digit is part of a word: "2fa", "2" of "2-step".
    private static func tokens(_ text: String) -> [String] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    /// The first words of `text`: at most `limit`, so a longer text never equals a short phrase.
    static func firstWords(_ text: ArraySlice<Character>, limit: Int) -> [String] {
        var found: [String] = []
        for word in text.split(whereSeparator: { !$0.isLetter }) where found.count < limit {
            found.append(String(word).lowercased())
        }
        return found
    }

    // MARK: - Code words

    static let codeWords: Set<String> = ["code", "passcode", "otp", "pin"]
    private static let codeNouns = codeWords.union(["codes"])

    /// Words that may come right before a code word in the label and
    /// own-line layouts: "verification code", "your code", "sign-in code".
    /// Any other word, as in "Meeting passcode" or "Biller code", means the
    /// number is not taken. "OTP" alone needs none. `words` splits at every
    /// character that is not a letter, so "sign-in code" ends "in", "code",
    /// "2FA code" ends "fa", "code" and "one-time code" ends "time", "code".
    private static let qualifiers: Set<String> = [
        "verification", "verify", "security", "secure", "login", "signin", "in", "one", "time",
        "temporary", "temp", "access", "authentication", "fa", "factor", "step", "mfa", "sms", "device",
        "pairing", "reset", "new", "following", "your", "the", "this", "otp", "password", "digit"
    ]

    /// Before "is your … code", any word may come before the code word but these.
    private static let notOneTime: Set<String> = [
        "promotional", "gift", "referral", "invite", "invitation", "zip", "postal", "post", "area", "country",
        "dial", "error", "exit", "status", "return", "response", "failure", "reason", "category", "merchant",
        "tracking", "order", "booking", "reservation", "confirmation", "reference", "product", "item", "source",
        "qr", "dress", "tax", "hs", "sort", "swift", "bsb", "bank", "branch", "airport", "flight", "offer", "sale",
        "redeem", "redemption", "pin", "auth", "authorization", "approval", "cpt", "customer", "support", "of",
        "lines", "low", "no"
    ]

    /// Only "your" qualifies a code word from the end of the line above: a
    /// line ending "…the verification" or "…unable to sign in" is often a
    /// whole statement, and the next line's "Code: 4001" is an error code.
    static func wrapped(_ word: String?) -> String? {
        word == "your" ? word : nil
    }

    /// Whether `words[index]` is a code word. `strict` needs a word from
    /// `qualifiers` before it; otherwise any word not in `notOneTime` will do.
    /// `before` is the word before `words[0]`.
    static func isKeyword(_ words: [String], at index: Int, before: String?, strict: Bool) -> Bool {
        let word = words[index]
        let previous = index > 0 ? words[index - 1] : before
        if word == "password" { return previous == "time" }
        guard codeWords.contains(word) else { return false }
        // A PIN or passcode is often permanent ("Your PIN is 7712", a meeting
        // passcode): only a one-time one counts.
        if word == "pin" || word == "passcode" {
            return ["time", "otp", "verification", "temporary"].contains(previous ?? "")
                && !(index + 1 < words.count && words[index + 1] == "code")
        }
        guard strict else { return previous.map { !notOneTime.contains($0) } ?? true }
        guard let previous else { return word == "otp" }
        // "One-Time Passcode (OTP) is 482913"
        if word == "otp", ["passcode", "pin", "code"].contains(previous) { return true }
        if previous == "use" { return index > 1 && words[index - 2] == "single" }
        return qualifiers.contains(previous)
    }

    static func endsWithKeyword(_ words: [String], before: String?, strict: Bool) -> Bool {
        !words.isEmpty && isKeyword(words, at: words.count - 1, before: before, strict: strict)
    }

    // MARK: - Around a code

    /// Words that may follow a labelled code on its line: "Your code is
    /// 482913 and expires soon". Any other word, as in "The code is 10000
    /// lines long", means the number is not the code.
    static let followers: Set<String> = [
        "and", "it", "this", "that", "which", "valid", "expires", "expire", "will", "to", "for", "use",
        "enter", "please", "if", "do", "don", "never", "you", "is"
    ]

    /// Words right before a number that name it as something else: "Order
    /// 482913 is your first using this code".
    static let numberLabels: Set<String> = [
        "order", "invoice", "ticket", "ref", "reference", "account", "number", "no", "id", "case", "booking"
    ]

    /// After "code to …", these mean the line asks for something else than typing the code.
    static let introductionStops: Set<String> = ["number", "phone", "ending", "pay", "invoice", "order"]

    /// A code's own short label, which may sit below the sentence about signing in.
    static let ownLabels: Set<[String]> = [["your", "code"], ["here", "is", "your", "code"], ["your", "code", "is"]]

    static let phoneWords: Set<String> = ["call", "phone", "tel", "dial", "text", "fax", "on", "at"]

    static let units: Set<String> = [
        "second", "seconds", "sec", "secs", "minute", "minutes", "min", "mins", "hour", "hours", "day", "days",
        "digit", "digits", "character", "characters", "times", "attempts", "ms"
    ]

    static let sampleCodes: Set<String> = ["1234", "12345", "123456", "1234567", "12345678", "654321"]
    static let sampleLeads = [
        "for example", "example:", "e.g.", "reads:", "saying:", "saying \"", "saying '", "saying \u{2018}",
        "saying \u{201C}", "says:", "typical message", "typical text"
    ]

    /// A lead counts as a whole word: "reads:", not "Goodreads:".
    static func hasSampleLead(_ text: String) -> Bool {
        let lower = text.lowercased()
        return sampleLeads.contains { lead in
            lower.ranges(of: lead).contains { range in
                range.lowerBound == lower.startIndex || !lower[lower.index(before: range.lowerBound)].isLetter
            }
        }
    }

    // MARK: - Signing in

    /// Words and phrases that show a text is about signing in or proving who
    /// you are. Matched as whole words, so "lifeguard" or "design in" do not count.
    /// "Password" alone is not here: "the wifi password is …" is not about
    /// signing in. Only the phrases below count for it.
    private static let signInWords: Set<String> = [
        "verification", "verify", "verifying", "signin", "login", "logon", "authentication", "authenticate",
        "authenticator", "otp", "2fa", "mfa", "identity"
    ]
    private static let signInPhrases: Set<[String]> = [
        ["sign", "in"], ["sign", "into"], ["signing", "in"], ["signing", "into"], ["signed", "in"], ["log", "in"],
        ["log", "into"], ["logging", "in"], ["one", "time"], ["two", "factor"], ["two", "step"], ["2", "step"],
        ["multi", "factor"], ["reset", "password"], ["password", "reset"], ["reset", "your", "password"],
        ["reset", "the", "password"], ["single", "use"]
    ]
    private static let signInPhraseStarts = Set(signInPhrases.compactMap(\.first))

    static func mentionsSignIn(_ text: String) -> Bool {
        let all = tokens(text)
        return all.indices.contains { index in
            if signInWords.contains(all[index]) { return true }
            // Only a word that starts a phrase is worth the lookup.
            guard signInPhraseStarts.contains(all[index]) else { return false }
            return (2 ... 3).contains { length in
                index + length <= all.count && signInPhrases.contains(Array(all[index ..< index + length]))
            }
        }
    }

    /// True when `text` talks about signing in, or says "security code" in a
    /// mail that names no card.
    static func signsIn(_ text: String, securityCode: Bool) -> Bool {
        mentionsSignIn(text) || (securityCode && namesSecurityCode(text))
    }

    /// A gift card's "security code" is not a one-time code.
    static let cardWords: Set<String> = ["card", "cards", "gift", "gifts", "giftcard", "giftcards", "egift", "ecard"]

    private static let securityLeads: Set<String> = ["your", "the", "following", "new", "account", "this", "a"]

    /// "Your security code", "Security code:", "the following security code";
    /// not "the alarm security code" or "Gate security code".
    static func namesSecurityCode(_ text: String) -> Bool {
        let all = words(text)
        return all.indices.contains { index in
            guard all[index] == "security", index + 1 < all.count, ["code", "codes"].contains(all[index + 1])
            else { return false }
            // "Your Slack security code", "Your Epic Games security code": a brand of one
            // or two words between "your" and the code.
            return index == 0 || securityLeads.contains(all[index - 1])
                || all[max(0, index - 3) ..< index].dropLast().contains("your")
        }
    }

    /// A subject or first line that names a sign-in code: "Your sign-in code",
    /// "Example verification code", "OTP", not "Cannot log in" or "Door code
    /// and wifi password".
    static func namesSignInCode(_ text: String, securityCode: Bool) -> Bool {
        let all = tokens(text)
        return all.indices.contains { index in
            if all[index] == "otp" { return namesOTP(all, at: index) }
            guard codeNouns.contains(all[index]), index > 0 else { return false }
            let previous = all[index - 1]
            let beforePrevious = index > 1 ? all[index - 2] : ""
            let leadsSecurity = index == 1 || securityLeads.contains(beforePrevious)
                || all[max(0, index - 4) ..< index - 1].dropLast().contains("your")
            return signInWords.contains(previous) || (securityCode && previous == "security" && leadsSecurity)
                || (["in", "into"].contains(previous)
                    && ["sign", "log", "signing", "logging"].contains(beforePrevious))
                || (["time", "use"].contains(previous) && ["one", "single"].contains(beforePrevious))
        }
    }

    private static let otpNear: Set<String> = [
        "your", "the", "is", "code", "for", "one", "time", "use", "enter", "verification", "login", "new", "sms"
    ]

    /// "Your OTP", "OTP: 482913", "OTP for login"; not "OTP-Bank" or "Weekly OTP report".
    private static func namesOTP(_ all: [String], at index: Int) -> Bool {
        let previous = index > 0 ? all[index - 1] : nil
        let next = index + 1 < all.count ? all[index + 1] : nil
        if next == nil || next?.allSatisfy(\.isNumber) == true { return true }
        return [previous, next].contains { $0.map(otpNear.contains) == true }
    }

    /// The weaker test for a number the finder does not read: its sentence
    /// names a code, or typing one in.
    static func namesCodeOrSignIn(_ text: String) -> Bool {
        !codeNouns.union(["enter", "entering"]).isDisjoint(with: words(text)) || mentionsSignIn(text)
    }

    // MARK: - Failures

    private static let failureWords: Set<String> = [
        "failed", "failure", "unable", "error", "errors", "denied", "declined", "rejected", "unsuccessful",
        "cannot", "invalid", "blocked", "incorrect", "expired"
    ]
    private static let failurePhrases = [
        "not accepted", "could not", "couldn't", "couldn\u{2019}t", "can't", "can\u{2019}t", "not successful",
        "did not work", "timed out", "a problem"
    ]

    /// "Unable to sign in, code: 4001"; not "If you are unable to sign in, use this code: 482913".
    static func reportsFailure(_ text: String) -> Bool {
        let all = words(text)
        guard all.first != "if" else { return false }
        let lower = text.lowercased()
        return !failureWords.isDisjoint(with: all) || failurePhrases.contains(where: lower.contains)
    }
}
