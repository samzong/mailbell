import Foundation

/// The three layouts that tie a number to a code word.
extension VerificationCode {
    // MARK: - After a label

    /// "Your code is 482913", "code: 482913", "code is **482913**". The
    /// caller also checks that the number ends its clause.
    static func isLabelled(_ number: Number, in line: Line) -> Bool {
        guard let (stars, before) = unwrapped(number, in: line) else { return false }
        let chars = line.chars
        var index = before
        // "**Verification code:** 482913"
        var bold = index
        while bold > 0, isSpace(chars[bold - 1]) || chars[bold - 1] == "*" { bold -= 1 }
        if bold > 0, chars[bold - 1] == ":" { index = bold }
        let hasColon = index > 0 && chars[index - 1] == ":"
        if !hasColon {
            guard index > 0, isSpace(chars[index - 1]) || stars > 0 else { return false }
            while index > 0, isSpace(chars[index - 1]) { index -= 1 }
        }
        return endsWithLabel(line, at: index)
    }

    /// Whether the line up to `end` ends with a code word followed by ":", "is" or "is:".
    static func endsWithLabel(_ line: Line, at end: Int) -> Bool {
        // A label is short: 60 characters hold the longest qualifier and code word.
        let windowStart = max(0, end - 60)
        var text = String(line.chars[windowStart ..< end]).lowercased()
        var hasSeparator = false
        if text.hasSuffix(":") {
            text.removeLast()
            hasSeparator = true
        }
        let (clause, isWholeText) = lastClause(text)
        let startsLine = windowStart == 0 && isWholeText
        text = clause.trimmingCharacters(in: .whitespaces)
        if text.hasSuffix(" is") {
            text.removeLast(3)
            text = text.trimmingCharacters(in: .whitespaces)
            hasSeparator = true
        }
        guard hasSeparator, let last = text.last, last.isLetter || last == ")" else { return false }
        // "…your" above "code: 482913": the qualifier may sit at the end of the line above.
        let before = startsLine ? wrapped(line.above?.trailingWord) : nil
        return endsWithKeyword(words(text), before: before, strict: true)
    }

    /// The end of `text` after its last sentence end or open bracket, so a
    /// qualifier stays in the same clause: not "…log you in. Code: 4001" or
    /// "…sign in (code: 4001". The flag is true when nothing was cut.
    static func lastClause(_ text: String) -> (String, Bool) {
        var clause = text[...]
        // A mark inside a word ("sam@example.com", "4.5") does not end a clause.
        let ends = clause.indices.filter { index in
            let next = clause.index(after: index)
            return ".!?;".contains(clause[index]) && (next == clause.endIndex || clause[next].isWhitespace)
        }
        if let cut = ends.last { clause = clause[clause.index(after: cut)...] }
        if let open = clause.lastIndex(of: "("), !clause[open...].contains(")") {
            clause = clause[clause.index(after: open)...]
        }
        return (String(clause), clause.startIndex == text.startIndex)
    }

    /// Whether the labelled number ends its clause, or a word from `followers` comes next.
    static func endsClause(_ line: Line, end: Int) -> Bool {
        let chars = line.chars
        var index = end
        while index < chars.count, chars[index] == "*", index - end < 2 { index += 1 }
        let afterStars = index
        while index < chars.count, isSpace(chars[index]) { index += 1 }
        guard index < chars.count, index > afterStars, chars[index].isLetter else { return true }
        let word = String(chars[index...].prefix(while: \.isLetter)).lowercased()
        return followers.contains(word)
    }

    // MARK: - Before "is your … code"

    /// "482913 is your Example verification code."
    static func precedesKeyword(_ line: Line, start: Int, end: Int) -> Bool {
        let chars = line.chars
        if let previous = line.word(before: start), numberLabels.contains(previous) { return false }
        // "482 – 9137 is your code": the number may be the end of a longer one.
        if var left = chars[..<start].lastIndex(where: { !isSpace($0) }), left < start - 1 {
            // "1471 . 5827 is your code"
            if ".,·/|".contains(chars[left]), let far = chars[..<left].lastIndex(where: { !isSpace($0) }) { left = far }
            if isDigit(chars[left]) || dashes.contains(chars[left]) { return false }
        }
        if start > 0 {
            // "G-482913 is your code": a short prefix of capitals may come first.
            let before = chars[start - 1]
            var prefix = start - 1
            while before == "-", prefix > 0, chars[prefix - 1].isUppercase, start - prefix <= 3 { prefix -= 1 }
            let isPrefixed = before == "-" && prefix < start - 1 && (prefix == 0 || isSpace(chars[prefix - 1]))
            guard isSpace(before) || isPrefixed else { return false }
        }
        // "is your", up to four words, and the code word fit in 80 characters.
        var index = end
        while index < chars.count, !line.endsSentence(at: index, marks: ".!?;"), index - end < 80 { index += 1 }
        var following = words(String(chars[end ..< index]))
        // "482913 is your verification code for Example"
        if let tail = following.firstIndex(of: "for"), tail >= 3, following.count - tail <= 4 {
            following = Array(following[..<tail])
        }
        return (3 ... 7).contains(following.count) && following[0] == "is" && following[1] == "your"
            && endsWithKeyword(Array(following.dropFirst(2)), before: nil, strict: false)
    }

    // MARK: - Alone below an introduction

    /// The number fills its line, right below "Enter this code to sign in".
    static func standsAlone(_ number: Number, in line: Line) -> Bool {
        guard let above = line.above, let (stars, before) = unwrapped(number, in: line),
              line.chars[..<before].allSatisfy(\.isWhitespace),
              line.chars[(number.end + stars)...].allSatisfy(\.isWhitespace),
              isIntroduction(above) else { return false }
        return introducesCode(above, before: wrapped(above.above?.trailingWord))
    }

    /// A line that may introduce a code on the next line: a sentence, or a
    /// label ending in ":" or "is". Not a question ("Need help with your
    /// code?") and not a short table header ("Verification code").
    static func isIntroduction(_ line: Line) -> Bool {
        let text = line.text.trimmingCharacters(in: .whitespaces)
        if text.hasSuffix("?") { return false }
        let all = words(text)
        return text.hasSuffix(":") || all.last == "is" || all.count >= 3
    }

    /// Whether the line ends with a code word, or with "is", "to …" or
    /// "below …" after it, and has no number of its own. `before` is the
    /// word that ends the line above.
    static func introducesCode(_ line: Line, before: String?) -> Bool {
        // "Enter the 6-digit code below" may name the code's length, and
        // "Use this code within 10 minutes" a time. Earlier sentences do not count.
        let sentenceEnd = CharacterSet.whitespaces.union(CharacterSet(charactersIn: ".!?"))
        let text = lastClause(line.text.trimmingCharacters(in: sentenceEnd)).0
            .replacingOccurrences(of: #"\b\d-digit\b|\([^)]*\)"#, with: "", options: .regularExpression)
            .replacingOccurrences(
                of: #"\b(within |in |for )?\d{1,3} (seconds|minutes|hours|days|mins|hrs)\b"#, with: "",
                options: [.regularExpression, .caseInsensitive]
            )
        guard !text.contains(where: \.isNumber) else { return false }
        let all = words(text)
        guard let index = all.indices.last(where: { isKeyword(all, at: $0, before: before, strict: true) })
        else { return false }
        let tail = all[(index + 1)...]
        // "Sign in to see your code." is a statement, not an introduction.
        if tail.isEmpty, line.chars.last(where: { !$0.isWhitespace }) == "." { return false }
        guard let first = tail.first, tail != ["is"] else { return true }
        return ["to", "below"].contains(first) && tail.count <= 8 && (first == "below" || tail.count >= 2)
            && introductionStops.isDisjoint(with: tail)
            // "…sent a code to the email on file for account" introduces an account number.
            && Array(tail.suffix(2)) != ["for", "account"] && tail.last != "us"
    }

    /// Matching "*" or "**" around a number: their count, and the index
    /// before them. Nil when they do not match, as in "**7651".
    static func unwrapped(_ number: Number, in line: Line) -> (Int, Int)? {
        let chars = line.chars
        var before = number.start
        while before > 0, chars[before - 1] == "*", number.start - before < 2 { before -= 1 }
        var after = number.end
        while after < chars.count, chars[after] == "*", after - number.end < 2 { after += 1 }
        let stars = number.start - before
        return stars == after - number.end ? (stars, before) : nil
    }
}
