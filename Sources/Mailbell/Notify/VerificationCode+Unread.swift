import Foundation

/// Numbers and tokens the finder does not read as a code, but that may be
/// one. They count against any code it does read.
extension VerificationCode {
    // MARK: - Numbers

    /// A number with a code's shape, a long single number, or digits spaced
    /// one by one ("4 8 2 9 1 3"), where a code may be (`mayBeCode`).
    static func isCandidate(_ number: Number, in line: Line) -> Bool {
        let (chars, groups, length) = (line.chars, number.groups, number.digits.count)
        let isSpaced = groups.count >= 3 && Set(groups).count == 1
        guard number.hasCodeShape || ((4 ... 12).contains(length) && (groups.count == 1 || isSpaced))
        else { return false }
        // "482913(valid…" and "`482913`" count; "v482913" and "482913px" are part of a word.
        if number.start > 0, chars[number.start - 1].isLetter { return false }
        if number.end < chars.count, chars[number.end].isLetter { return false }
        // A year counts only when it is labelled: "Your verification code is 2015".
        if number.isYear, !isLabelled(number, in: line) { return false }
        return mayBeCode(line, start: number.start, end: number.end)
    }

    /// Short digit groups with wider gaps, as HTML gives for one element per
    /// digit or group ("4  8  2  9  1  3", "482  913"). Nested elements,
    /// indentation and padding widen the gaps.
    static func looseNumbers(in line: Line) -> Set<String> {
        guard line.chars.contains(where: \.isNumber) else { return [] }
        let text = line.text
        var found = Set<String>()
        // Gaps of any width, and gaps of at most 16: a far number must not join
        // a nearer one into a run that is too long to count.
        for pattern in [
            #/\d{1,4}(?:[\s\-\u{2010}-\u{2015}\u{2212}]+\d{1,4})+/#,
            #/\d{1,4}(?:[\s\-\u{2010}-\u{2015}\u{2212}]{1,16}\d{1,4})+/#
        ] {
            // Offsets grow from match to match, so each character is counted once.
            var (seenIndex, seenOffset) = (text.startIndex, 0)
            for match in text.matches(of: pattern) {
                let piece = text[match.range]
                let digits = String(piece.filter(\.isNumber))
                // One space, dash or no-break space between groups is read as a normal number.
                guard (4 ... 12).contains(digits.count), piece.contains(#/\D\D|[^\d \-\u{00A0}]/#) else { continue }
                let start = seenOffset + text.distance(from: seenIndex, to: match.range.lowerBound)
                let end = start + piece.count
                (seenIndex, seenOffset) = (match.range.upperBound, end)
                let isPartOfNumber = (start > 0 && line.chars[start - 1].isNumber)
                    || (end < line.chars.count && line.chars[end].isNumber)
                guard !isPartOfNumber, !isYear(digits, groups: [digits.count]),
                      mayBeCode(line, start: start, end: end) else { continue }
                found.insert(digits)
            }
        }
        return found
    }

    /// Whether a number here may be the code: alone on its line (an HTML
    /// heading or table cell), or in a sentence that names a code or signing
    /// in ("Your Uber code is 4829", "Use 482913 to verify"), unless a unit
    /// follows it.
    static func mayBeCode(_ line: Line, start: Int, end: Int) -> Bool {
        let chars = line.chars
        let isText: (Character) -> Bool = { $0.isLetter || $0.isNumber }
        if line.isInLink(at: start) { return false }
        let startsLine = !chars[..<start].contains(where: isText)
        // Alone on its line, maybe among punctuation: "# 482913", "| 482913 |".
        if startsLine, !chars[end...].contains(where: isText) { return true }
        // A hard wrap: "Your code is" then "482913. It expires soon."
        // The line above must stop in the middle of its sentence, not after its own code.
        if startsLine, let above = line.aboveText, above.whole.namesCodeOrSignIn,
           let last = above.chars.last(where: { !$0.isWhitespace }), last.isLetter || last == ":" { return true }
        if let previous = line.word(before: start), phoneWords.contains(previous) { return false }
        guard line.sentence(start: start, end: end).namesCodeOrSignIn else { return false }
        let next = chars[end...].drop(while: isSpace).prefix(while: \.isLetter)
        return !units.contains(String(next).lowercased())
    }

    /// Digits that an HTML table gives one cell, and so one line, per digit or
    /// group: "4", "8", "2", "9", "1", "3" on lines of their own. Each run of
    /// such lines counts as one number.
    static func stackedNumbers(in lines: [Line]) -> Set<String> {
        var found = Set<String>()
        var run: [String] = []
        for line in lines where line.hasText {
            let digits = line.chars.filter(\.isNumber)
            if digits.count <= 4, !line.chars.contains(where: \.isLetter) {
                run.append(String(digits))
                continue
            }
            if run.count > 1, (4 ... 12).contains(run.joined().count) { found.insert(run.joined()) }
            run = []
        }
        if run.count > 1, (4 ... 12).contains(run.joined().count) { found.insert(run.joined()) }
        return found
    }

    // MARK: - Links

    static func isLink(_ token: String) -> Bool {
        token.contains("://") || token.contains("@") || token.hasPrefix("/")
            // "login.example.com", "meet.example.com/login", "login.html". The pattern needs a dot
            // before a letter, and building it costs more than reading the rest of the line.
            || (hasDotBeforeLetter(token)
                && token.contains(#/^[\w\-]+(?:\.[\w\-]+)*\.[A-Za-z]{2,}(?:\/\S*)?[.,;:!?)]*$/#))
    }

    private static func hasDotBeforeLetter(_ token: String) -> Bool {
        var afterDot = false
        for char in token {
            if afterDot, char.isASCII, char.isLetter { return true }
            afterDot = char == "."
        }
        return false
    }

    // MARK: - Codes with letters

    /// A code with letters where a code would be: "code: XK4P9", "XK4P9 is
    /// your code", "XK4P9" alone below "Your code is:", or a line that is one
    /// group of capitals and digits. The finder cannot read it, so a number
    /// elsewhere in the message must not be taken instead.
    static func holdsLetterCode(_ line: Line) -> Bool {
        if isLoneLetterCode(line) { return true }
        let tokens = line.chars.split(whereSeparator: \.isWhitespace)
        // Any last word of the line before may qualify here: a wider net only removes a button.
        if (1 ... 3).contains(tokens.count), let above = line.above, tokens.allSatisfy(isLetterCode),
           introducesCode(above, before: above.above?.trailingWord) { return true }
        return hasTiedLetterCode(line)
    }

    /// "code: XK4P9", "XK4P9 is your code".
    private static func hasTiedLetterCode(_ line: Line) -> Bool {
        let chars = line.chars
        var index = 0
        while index < chars.count {
            guard !isSpace(chars[index]) else {
                index += 1
                continue
            }
            let start = index
            while index < chars.count, !isSpace(chars[index]) { index += 1 }
            var tokenStart = start
            var labelEnd = start
            // "code:XK4P9"
            if let colon = chars[start ..< index].firstIndex(of: ":"), colon + 1 < index {
                tokenStart = colon + 1
                labelEnd = colon + 1
            } else {
                while labelEnd > 0, isSpace(chars[labelEnd - 1]) { labelEnd -= 1 }
            }
            let token = chars[tokenStart ..< index]
            guard isLetterCode(token) else { continue }
            // A word in capitals is emphasis, not a code: "HERE IS YOUR CODE: 482913",
            // "Your code is ONLY valid for 10 minutes".
            let isWord = !token.contains(where: \.isNumber)
            if isWord, !chars.contains(where: \.isLowercase) { continue }
            let runsOn = isWord && chars[index...].first { !isSpace($0) }?.isLetter == true
            if labelEnd > 0, !runsOn, endsWithLabel(line, at: labelEnd) { return true }
            if precedesKeyword(line, start: start, end: index) { return true }
        }
        return false
    }

    /// A line that is one group of capitals and digits: "XK4P9Q".
    static func isLoneLetterCode(_ line: Line) -> Bool {
        guard line.hasText else { return false }
        let token = line.text.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        return (5 ... 10).contains(token.count) && isMixedGroup(token)
    }

    static func isLetterCode(_ token: ArraySlice<Character>) -> Bool {
        let wrappers = "*\"'`“”‘’()[]"
        let core = token.drop { wrappers.contains($0) }.reversed()
            .drop { wrappers.contains($0) || ".,;:!?".contains($0) }
        // "G-482913" is a prefixed number, not a code with letters.
        let afterPrefix = core.reversed().drop { $0.isUppercase }
        if afterPrefix.first == "-", afterPrefix.dropFirst().allSatisfy(isDigit), afterPrefix.count > 1,
           core.count - afterPrefix.count <= 3 { return false }
        let chars = core.filter { $0 != "-" }
        guard (3 ... 12).contains(chars.count), chars.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }),
              chars.contains(where: \.isLetter) else { return false }
        if chars.count == 3 { return chars.contains(where: isDigit) && chars.contains(where: \.isUppercase) }
        return chars.contains(where: isDigit) || chars.allSatisfy(\.isUppercase)
    }

    /// "1375", "482-": digits and dashes only.
    static func isDigitGroup(_ token: String) -> Bool {
        token.contains(where: \.isNumber) && token.allSatisfy { $0.isNumber || dashes.contains($0) }
    }

    /// "AB3F": capitals and digits together, as in the second half of a code.
    static func isMixedGroup(_ token: String) -> Bool {
        token.count >= 3 && token.allSatisfy { $0.isUppercase || $0.isNumber }
            && token.contains(where: \.isUppercase) && token.contains(where: \.isNumber)
    }
}
