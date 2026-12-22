import Foundation

/// The text as the rules read it: lines, the numbers on them, and the answers asked more than once.
extension VerificationCode {
    /// A number on a line: "482913", or "482 913" read as one.
    struct Number {
        let digits: String
        /// The count of digits in each group: [3, 3] for "482 913".
        let groups: [Int]
        let start: Int
        let end: Int

        /// 4 to 8 digits, or two equal groups of 3 or 4.
        var hasCodeShape: Bool {
            if groups.count == 1 { return (4 ... 8).contains(groups[0]) }
            return groups.count == 2 && groups[0] == groups[1] && (3 ... 4).contains(groups[0])
        }

        var isYear: Bool {
            VerificationCode.isYear(digits, groups: groups)
        }
    }

    /// "2026", or "2026 2027" read as two groups.
    static func isYear(_ digits: String, groups: [Int]) -> Bool {
        guard digits.count.isMultiple(of: 4), groups.allSatisfy({ $0 == 4 }) else { return false }
        return stride(from: 0, to: digits.count, by: 4).allSatisfy { offset in
            (1900 ... 2099).contains(Int(digits.dropFirst(offset).prefix(4)) ?? 0)
        }
    }

    /// The words of one sentence, or of a whole line, with the answers the rules need.
    final class Sentence {
        let text: String
        private var signIn: [Bool: Bool] = [:]
        private(set) lazy var namesCodeOrSignIn = VerificationCode.namesCodeOrSignIn(text)
        private(set) lazy var reportsFailure = VerificationCode.reportsFailure(text)
        private(set) lazy var hasSampleLead = VerificationCode.hasSampleLead(text)

        init(_ text: String) {
            self.text = text
        }

        func signsIn(securityCode: Bool) -> Bool {
            if let known = signIn[securityCode] { return known }
            let value = VerificationCode.signsIn(text, securityCode: securityCode)
            signIn[securityCode] = value
            return value
        }
    }

    /// One line of a text and the lines around it. What the rules ask about a line is
    /// worked out once, not once per number, so a long line stays cheap.
    final class Line {
        let chars: [Character]
        /// Where the line starts in its text.
        let offset: Int
        /// Whether the line has a letter or a digit.
        let hasText: Bool
        /// The nearest line above that is not blank. The neighbours are weak:
        /// the array from `lines(of:)` owns every line.
        private(set) weak var above: Line?
        /// The nearest lines above and below with a letter or digit.
        private(set) weak var aboveText: Line?
        fileprivate(set) weak var belowText: Line?

        private(set) lazy var text = String(chars)
        /// The line read as one sentence, links included: the wider test for an unread number.
        private(set) lazy var whole = Sentence(text)
        /// The same without links, whose words are not the sender's wording about signing in.
        private(set) lazy var wording = sentence(0 ..< chars.count)
        private(set) lazy var numbers = readNumbers()
        /// The last word, when the line ends with a letter and so may run on into the next line.
        private(set) lazy var trailingWord: String? =
            chars.last { !$0.isWhitespace }?.isLetter == true ? word(before: chars.count) : nil

        /// Whether the token around each index is a link.
        private lazy var inLink = linkFlags()
        private var sentences: [Range<Int>: Sentence] = [:]
        private var links: [Range<Int>: Bool] = [:]
        private lazy var sentenceEnds = chars.indices.filter { endsSentence(at: $0) }
        /// Whether a number that starts at each index is inside an open quotation.
        private lazy var openQuote = quoteFlags()
        /// False when no sentence of the line can hold a sample lead: each lead has a piece
        /// without a space ("example" of "for example"), and that piece must be in the line.
        private lazy var mayHoldSampleLead: Bool = {
            let lower = text.lowercased()
            return VerificationCode.sampleLeads.contains { lead in
                lead.split(separator: " ").max { $0.count < $1.count }.map { lower.contains($0) } ?? true
            }
        }()

        fileprivate init(_ chars: [Character], offset: Int, above: Line?, aboveText: Line?) {
            self.chars = chars
            self.offset = offset
            self.above = above
            self.aboveText = aboveText
            hasText = chars.contains { $0.isLetter || $0.isNumber }
        }

        /// A mark before a space or the end of the line. One inside a word
        /// ("Booking.com", "4.5") does not end a sentence.
        func endsSentence(at index: Int, marks: String = ".!?") -> Bool {
            marks.contains(chars[index]) && (index + 1 == chars.count || chars[index + 1].isWhitespace)
        }

        /// The sentence that holds `chars[start ..< end]`, without its links.
        func sentence(start: Int, end: Int) -> Sentence {
            sentence(sentenceStart(before: start) ..< (firstEnd(from: end) ?? chars.count))
        }

        /// The words of the sentence before `start`: what leads up to a number there.
        func lead(before start: Int) -> Sentence {
            // A mark right before the number ends the sentence: nothing leads up to it.
            if start > 0, ".!?".contains(chars[start - 1]) { return sentence(start ..< start) }
            return sentence(sentenceStart(before: start) ..< start)
        }

        /// "For example: 482913", "You may get a text saying …".
        func hasSampleLead(before start: Int) -> Bool {
            guard mayHoldSampleLead else { return false }
            // The last dot of "e.g." ends a sentence, so it is not in the lead.
            return lead(before: start).hasSampleLead
                || String(chars[max(0, start - 6) ..< start]).lowercased().contains("e.g.")
        }

        func isInLink(at index: Int) -> Bool {
            inLink[index]
        }

        func isInOpenQuote(at start: Int) -> Bool {
            openQuote[start]
        }

        /// The last word before `end`, in lower case.
        func word(before end: Int) -> String? {
            var last = end
            while last > 0, !chars[last - 1].isLetter { last -= 1 }
            var first = last
            while first > 0, chars[first - 1].isLetter { first -= 1 }
            return first < last ? String(chars[first ..< last]).lowercased() : nil
        }

        private func sentence(_ range: Range<Int>) -> Sentence {
            if let known = sentences[range] { return known }
            let sentence = Sentence(pieces(in: range).joined(separator: " "))
            sentences[range] = sentence
            return sentence
        }

        /// The pieces of `chars[range]` between spaces, without links: a link's own words
        /// ("https://example.com/login") are not the sentence's. Each piece is tested once.
        private func pieces(in range: Range<Int>) -> [String] {
            var kept: [String] = []
            var first = range.lowerBound
            for index in range.lowerBound ... range.upperBound where index == range.upperBound || chars[index] == " " {
                if first < index, !isLink(first ..< index) { kept.append(String(chars[first ..< index])) }
                first = index + 1
            }
            return kept
        }

        private func isLink(_ piece: Range<Int>) -> Bool {
            if let known = links[piece] { return known }
            let value = VerificationCode.isLink(String(chars[piece]))
            links[piece] = value
            return value
        }

        private func sentenceStart(before index: Int) -> Int {
            let count = sentenceEnds.partitioningIndex { $0 >= index }
            return count > 0 ? sentenceEnds[count - 1] + 1 : 0
        }

        /// The first sentence end at or after `index`.
        private func firstEnd(from index: Int) -> Int? {
            let position = sentenceEnds.partitioningIndex { $0 >= index }
            return position < sentenceEnds.count ? sentenceEnds[position] : nil
        }

        private func linkFlags() -> [Bool] {
            var flags = [Bool](repeating: false, count: chars.count)
            var first = 0
            for index in 0 ... chars.count where index == chars.count || chars[index].isWhitespace {
                if first < index, VerificationCode.isLink(String(chars[first ..< index])) {
                    flags.replaceSubrange(first ..< index, with: repeatElement(true, count: index - first))
                }
                first = index + 1
            }
            return flags
        }

        /// Joins digit groups split by one space, hyphen or no-break space ("482 913").
        private func readNumbers() -> [Number] {
            var found: [Number] = []
            var index = 0
            while index < chars.count {
                guard isDigit(chars[index]) else {
                    index += 1
                    continue
                }
                let start = index
                var digits = ""
                var groups = [0]
                while index < chars.count {
                    if isDigit(chars[index]) {
                        digits.append(chars[index])
                        groups[groups.count - 1] += 1
                    } else if " -\u{00A0}".contains(chars[index]), index + 1 < chars.count, isDigit(chars[index + 1]) {
                        groups.append(0)
                    } else {
                        break
                    }
                    index += 1
                }
                found.append(Number(digits: digits, groups: groups, start: start, end: index))
            }
            return found
        }

        /// One pass over the line. A straight single quote opens a quotation after a space and
        /// closes one after a letter: "Click 'Verify' and enter this code: 482913" has none open.
        private func quoteFlags() -> [Bool] {
            var flags = [false]
            flags.reserveCapacity(chars.count + 1)
            let marks: [Character: (pair: Int, step: Int)] = [
                "“": (0, 1), "”": (0, -1), "‘": (1, 1), "’": (1, -1), "«": (2, 1), "»": (2, -1)
            ]
            var straight = 0
            var pairs = [0, 0, 0]
            var opens = 0
            var closes = 0
            for index in chars.indices {
                // The quote before this character closed a quotation unless a letter follows it.
                // An apostrophe with no quotation open ("users' devices") closes nothing.
                if index > 1, chars[index - 1] == "'", !chars[index - 2].isWhitespace, !chars[index].isLetter,
                   closes < opens {
                    closes += 1
                }
                var closesHere = 0
                // "Here’s": between two letters the mark is an apostrophe.
                let isApostrophe = chars[index] == "’" && index > 0 && chars[index - 1].isLetter
                    && index + 1 < chars.count && chars[index + 1].isLetter
                if isApostrophe {
                    // Nothing opens or closes.
                } else if let mark = marks[chars[index]] {
                    // "Don’t" closes nothing.
                    pairs[mark.pair] = max(0, pairs[mark.pair] + mark.step)
                } else if chars[index] == "\"" {
                    straight += 1
                } else if chars[index] == "'" {
                    if index == 0 || chars[index - 1].isWhitespace { opens += 1 } else { closesHere = 1 }
                }
                flags.append(
                    !straight.isMultiple(of: 2) || opens > closes + closesHere || pairs.contains { $0 > 0 }
                )
            }
            return flags
        }
    }

    /// The lines of `text`, each knowing the lines around it.
    static func lines(of text: String) -> [Line] {
        var lines: [Line] = []
        var offset = 0
        var above: Line?
        var aboveText: Line?
        for chars in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let line = Line(Array(chars), offset: offset, above: above, aboveText: aboveText)
            lines.append(line)
            offset += line.chars.count + 1
            if line.chars.contains(where: { !$0.isWhitespace }) { above = line }
            if line.hasText { aboveText = line }
        }
        var below: Line?
        for line in lines.reversed() {
            line.belowText = below
            if line.hasText { below = line }
        }
        return lines
    }

    /// The text without characters that take no space: mail pads hidden
    /// preheaders with them ("482913\u{034F}\u{200C}"), and they would cut a code short.
    static func visible(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.filter { !hiddenScalars.contains($0) }))
    }

    private static let hiddenScalars: Set<Unicode.Scalar> = [
        "\u{034F}", "\u{200B}", "\u{200C}", "\u{200D}", "\u{2060}", "\u{FEFF}", "\u{00AD}"
    ]

    static let dashes = "-‐‑‒–—−"

    static func isSpace(_ char: Character) -> Bool {
        char.isWhitespace && !char.isNewline
    }

    static func isDigit(_ char: Character) -> Bool {
        char.isASCII && char.isNumber
    }
}

private extension Array where Element == Int {
    /// The index of the first element for which `belongs` is true, in an array where
    /// every element after the first such one also satisfies it.
    func partitioningIndex(where belongs: (Int) -> Bool) -> Int {
        var low = 0
        var high = count
        while low < high {
            let middle = (low + high) / 2
            if belongs(self[middle]) { high = middle } else { low = middle + 1 }
        }
        return low
    }
}
