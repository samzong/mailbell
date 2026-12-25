import Foundation

/// What one number on a line means for the message.
extension VerificationCode {
    enum Verdict {
        /// Tied to a code word by one of the three layouts.
        case code
        /// Not read as the code, but it may be one, so it counts against any other.
        case unread
        case ignored
        /// The message is unclear: it gets no code at all.
        case giveUp
    }

    /// In order:
    /// 1. A number without a code's shape, a year or a suspect is never the code.
    /// 2. A labelled number with another number after it gives up.
    /// 3. A number that no layout ties is never the code.
    /// 4. A tied number is the code only when nothing unclear follows it.
    /// A number that is "never the code" still counts against the others when
    /// it may be one (`isCandidate`).
    static func verdict(for number: Number, in line: Line, ownLine: Bool) -> Verdict {
        // A number the finder cannot read may still be the code: it makes the
        // mail unclear instead of leaving another number as the one code.
        var notRead: Verdict { isCandidate(number, in: line) ? .unread : .ignored }
        guard number.hasCodeShape, !number.isYear, !isSuspect(number, in: line) else { return notRead }
        let hasLabel = isLabelled(number, in: line)
        let after = following(line, end: number.end)
        if hasLabel, after == .ambiguous || hasLaterNumber(line, after: number.end) { return .giveUp }
        let isTied = (hasLabel && endsClause(line, end: number.end))
            || precedesKeyword(line, start: number.start, end: number.end)
            || (ownLine && standsAlone(number, in: line))
        guard isTied else { return notRead }
        switch after {
        // "482913(valid for 10 minutes)" is not read, but it may be the code.
        case .glued: return notRead
        case .ambiguous: return .giveUp
        case .clear: return .code
        }
    }

    // MARK: - What follows the number

    enum Following { case clear, glued, ambiguous }

    /// Glued: a letter, symbol or invisible character touches the number
    /// ("4829ab", "4829\u{202C}13"). Ambiguous: another number, or a group
    /// of capitals and digits, follows on the line ("4829  1375",
    /// "4829 · 1375", "4829/AB3F", "4829–XK"): either may be part of the
    /// code, or a second code.
    static func following(_ line: Line, end: Int) -> Following {
        let chars = line.chars
        guard end < chars.count else { return .clear }
        let first = chars[end]
        let isBoundary = first.isWhitespace || first == "*" || dashes.contains(first)
            || ".,:;!?)]}\"'>|”’»…·/".contains(first)
        guard isBoundary else { return .glued }
        var index = end
        var sawDash = false
        while index < chars.count, !chars[index].isLetter, !chars[index].isNumber {
            if dashes.contains(chars[index]) { sawDash = true }
            index += 1
        }
        // "4829…", "4829 ..." may be a code that was shortened.
        let gap = String(chars[end ..< index]).trimmingCharacters(in: .whitespaces)
        if gap.hasPrefix("…") || gap.hasPrefix("..") { return .ambiguous }
        guard index < chars.count else { return .clear }
        if chars[index].isNumber {
            // "…is 482913. 2-step verification keeps your account safe."
            let isNextSentence = line.endsSentence(at: end) && chars[index...].prefix(while: \.isNumber).count < 3
            return isNextSentence ? .clear : .ambiguous
        }
        let token = String(chars[index...].prefix { $0.isLetter || $0.isNumber })
        // "4829–AB3F": a dash and a letter group may be the rest of the code.
        let isGroup = token.count >= 2 && token.allSatisfy { $0.isUppercase || $0.isNumber }
        let continues = sawDash && (isGroup || token.contains(where: \.isNumber))
        // "4829/AB3F", "4829 (AB3F)": a group of capitals and digits after any mark.
        return continues || isMixedGroup(token) ? .ambiguous : .clear
    }

    /// Whether the sentence after a labelled code holds another number of 4 or
    /// more digits: "Your code is 4829 and 1375", "4829 to 4831".
    static func hasLaterNumber(_ line: Line, after end: Int) -> Bool {
        let chars = line.chars
        var digits = ""
        var index = end
        while index <= chars.count {
            let isDigit = index < chars.count && VerificationCode.isDigit(chars[index])
            if isDigit { digits.append(chars[index]) }
            // "…valid until December 21, 2026" is a date, not another number.
            if !isDigit, digits.count >= 4, !isYear(digits, groups: [digits.count]) { return true }
            if !isDigit { digits = "" }
            guard index < chars.count, !line.endsSentence(at: index) else { break }
            index += 1
        }
        return false
    }

    /// A code at the edge of its line may be half of a code that a line break
    /// split: "Your code is 4829" then "1375. It expires…".
    static func splitsAcrossLines(_ number: Number, in line: Line) -> Bool {
        let chars = line.chars
        let edge: (Character) -> Bool = { $0.isWhitespace || $0 == "*" || dashes.contains($0) }
        let filler: (Character) -> Bool = { $0.isWhitespace || $0 == "*" }
        // The neighbour must start or end with the digit itself: "© 2026 Example" does not.
        if chars[number.end...].allSatisfy(edge), let below = line.belowText {
            // "1375", "750. It expires soon" or "AB3F"; not a list item ("1. Open
            // the app"), "10 minutes left", "1455 Market St", "24/7" or "2FA".
            let rest = below.chars.drop(while: filler)
            let token = String(rest.prefix { !$0.isWhitespace })
            let core = token.trimmingCharacters(in: CharacterSet(charactersIn: ".,;:*)"))
            let endsLine = rest.dropFirst(token.count).allSatisfy(filler)
            if isDigitGroup(core), endsLine || (core != token && core.count >= 3) { return true }
            if core.count >= 4, isMixedGroup(core) { return true }
            // "4829-" above "1375 and it expires soon", or "4829" above the same.
            let next = String(rest.dropFirst(token.count).drop(while: isSpace).prefix(while: \.isLetter)).lowercased()
            let hasDash = chars[number.end...].contains(where: dashes.contains)
            if isDigitGroup(core), hasDash || (core.count >= 3 && followers.contains(next)) { return true }
        }
        guard chars[..<number.start].allSatisfy(edge), let above = line.aboveText?.chars else { return false }
        // "482-" or "1471=" above "9137 is your code".
        if let mark = above.last(where: { !filler($0) }), dashes.contains(mark) || mark == "=",
           above.dropLast().last(where: { !filler($0) && $0 != mark })?.isNumber == true { return true }
        // "4829" above "1375 is your code"; not "…on 21.12.2026" or "…at 10:30".
        return isDigitGroup(String(above.reversed().drop(while: filler).prefix { !$0.isWhitespace }))
    }

    // MARK: - Around the number

    /// A number that has a code's shape but should not be taken as one: one
    /// repeated digit ("0000"), a sample ("123456", "For example: 482913"), or
    /// inside an open quotation ("You get a text: "Your code is 482913"").
    static func isSuspect(_ number: Number, in line: Line) -> Bool {
        Set(number.digits).count == 1 || sampleCodes.contains(number.digits)
            || line.hasSampleLead(before: number.start) || line.isInOpenQuote(at: number.start)
    }

    /// Whether the sentence that holds the code talks about signing in. A code
    /// alone on its line, or after its own short label, may also use the line above.
    static func isNearSignIn(_ number: Number, in line: Line, securityCode: Bool) -> Bool {
        if line.sentence(start: number.start, end: number.end).signsIn(securityCode: securityCode) { return true }
        guard let above = line.aboveText else { return false }
        let chars = line.chars
        guard chars[number.end...].allSatisfy({ $0.isWhitespace || $0 == "*" || ".!".contains($0) })
        else { return false }
        let isAlone = chars[..<number.start].allSatisfy { $0.isWhitespace || $0 == "*" }
        // "Here is your code: 4829137" below "Please use this code to reset the password for …".
        let hasOwnLabel = ownLabels.contains(firstWords(chars[..<number.start], limit: 5))
            && words(above.text).contains("code")
        return (isAlone || hasOwnLabel) && above.wording.signsIn(securityCode: securityCode)
    }
}
