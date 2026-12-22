import AppKit

/// Finds a one-time code in a message, for the Copy Code notification action.
///
/// It is deliberately strict: a wrong code is worse than no button. A code is
/// 4 to 8 ASCII digits, or two equal groups of 3 or 4 digits, that is not a
/// year from 1900 to 2099, in one of three layouts:
/// - after a code word and a colon or "is", ending its clause on the same line:
///   "Your code is 482913", "Security code: 482 913. It expires soon.";
/// - before "is your … code" at the end of a sentence: "482913 is your Example code";
/// - in plain text only, alone on its line, right below a sentence or label that
///   ends with the code word, or with "is", "to …" or "below …" after it: "Enter
///   this code to sign in" then "482913".
///
/// The code's own sentence must also talk about signing in (`isNearSignIn`),
/// or the subject must name a sign-in code. Words in a footer do not count.
///
/// The code words are "code", "passcode", "OTP", "PIN" and "one-time password".
/// In the first and third layouts the word before them (across a line break, only "your")
/// must name a sign-in code ("your", "verification", "security"; see
/// `qualifiers`); in the second, any word not in `notOneTime` will do. A PIN or
/// passcode must be one-time ("one-time PIN"), as many are permanent. The message gets no
/// code when it is a reply or forward, names two different codes or a code with
/// letters, looks like an offer, has a number that may continue past the code,
/// also on the next or previous line, or when the fetch limit may have cut it.
/// The bundled app does not log or store the code.
///
/// Terms used in the code:
/// - tied: one of the three layouts ties the number to a code word (`Verdict.code`);
/// - confirmed: a tied number near sign-in wording; only a confirmed number is offered;
/// - candidate, unread: a number that is not tied but may still be a code, so it
///   counts against any other (`Verdict.unread`);
/// - loose, stacked: digit groups with wide gaps or on lines of their own, also unread;
/// - suspect: a sample or quoted number, never tied;
/// - glued, ambiguous: what follows a number (`Following`).
enum VerificationCode {
    /// Asks clipboard managers not to record the code
    /// ([nspasteboard.org](http://nspasteboard.org)).
    static let concealedType = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")

    /// Only the start of a subject is read, so a very long one stays cheap.
    static let subjectLimit = 500

    /// On an incomplete text, a code this close to the cut may continue past it.
    static let cutMargin = 80

    /// The message text the finder reads besides the subject.
    struct Body: Equatable {
        /// The sender's own text, without quoted mail or a signature.
        var text: String
        /// The text after that cut. A number there counts against a code, but is never the code.
        var rest = ""
        /// False when the fetch limit may have cut the text.
        var isComplete = true
        /// HTML turns off the own-line layout: every table cell is a line, so
        /// the cell below a "Verification code" header may hold another value.
        var isHTML = false
    }

    /// How to read one text: the subject or the body.
    struct Scope {
        var isComplete: Bool
        /// Whether a number alone on its line may be read as the code.
        var ownLine: Bool
        /// Whether "security code" counts as sign-in wording.
        var securityCode: Bool
        /// True when every code in this text counts as confirmed: for the body,
        /// the subject names a sign-in code; for the subject, it or the first
        /// line of the body does.
        var topic: Bool
    }

    /// Every number that may be a code, and the codes read near sign-in wording.
    struct Tally {
        var all = Set<String>()
        var confirmed = Set<String>()

        /// A second number that may be a code, even without a sign-in word, makes the mail unclear.
        var onlyCode: String? {
            all.count == 1 ? all.first.flatMap { confirmed.contains($0) ? $0 : nil } : nil
        }
    }

    static func find(subject: String, body: Body? = nil) -> String? {
        let start = visible(String(subject.prefix(subjectLimit)))
        if isReplyOrForward(start) { return nil }
        // An encoded word that could not be decoded may hide the rest of a code.
        if start.contains("=?") { return nil }
        let text = body.map { visible($0.text) }
        let securityCode = cardWords.isDisjoint(with: words(start + " " + (text ?? "")))
        // "Verification code not accepted" is about a failure, not a new code.
        let namesCode: (String) -> Bool = { namesSignInCode($0, securityCode: securityCode) && !reportsFailure($0) }
        let subjectTopic = namesCode(start)
        // A link's words ("https://example.com/verification-code") are not the sender's.
        let firstLine = text?.split(whereSeparator: \.isNewline).first { $0.contains(where: \.isLetter) }
            .map { $0.split(separator: " ").filter { !isLink(String($0)) }.joined(separator: " ") }
        var tally = Tally()
        let subjectScope = Scope(
            isComplete: subject.prefix(subjectLimit + 1).count <= subjectLimit, ownLine: false,
            securityCode: securityCode, topic: subjectTopic || firstLine.map(namesCode) == true
        )
        guard read(start, scope: subjectScope, into: &tally) else { return nil }
        // "Verification code: 482913 (invalid)"
        if reportsFailure(start) { tally.confirmed.removeAll() }
        if let body, let text {
            let scope = Scope(
                isComplete: body.isComplete, ownLine: !body.isHTML, securityCode: securityCode, topic: subjectTopic
            )
            let rest = visible(body.rest)
            // "…code is 4829" cut right before "> 1375": the code may go on after the cut.
            let continues = text.last { !$0.isWhitespace }?.isNumber == true
                && rest.first { !$0.isWhitespace && $0 != ">" }?.isNumber == true
            guard !continues, read(text, scope: scope, into: &tally), count(rest: rest, into: &tally)
            else { return nil }
        }
        return tally.onlyCode
    }

    /// Adds each code found in `text`. Returns false when no code can be
    /// trusted: the text looks like an offer, names a code with letters, has
    /// a number that may belong to a code, or may have been cut near a code.
    private static func read(_ text: String, scope: Scope, into tally: inout Tally) -> Bool {
        if isOffer(text) { return false }
        let lines = lines(of: text)
        tally.all.formUnion(stackedNumbers(in: lines))
        let length = lines.last.map { $0.offset + $0.chars.count } ?? 0
        let safeEnd = scope.isComplete ? Int.max : length - cutMargin
        for line in lines {
            if holdsLetterCode(line) { return false }
            tally.all.formUnion(looseNumbers(in: line))
            for number in line.numbers {
                switch verdict(for: number, in: line, ownLine: scope.ownLine) {
                case .giveUp: return false
                case .ignored: continue
                case .unread: tally.all.insert(number.digits)
                case .code:
                    if line.offset + number.end > safeEnd || splitsAcrossLines(number, in: line) { return false }
                    tally.all.insert(number.digits)
                    // "Unable to sign in, code: 4001" names an error code.
                    if !line.lead(before: number.start).reportsFailure,
                       scope.topic || isNearSignIn(number, in: line, securityCode: scope.securityCode) {
                        tally.confirmed.insert(number.digits)
                    }
                }
            }
        }
        return true
    }

    /// Counts the numbers after the reply cut that may be codes. Nothing there is read as the code.
    private static func count(rest: String, into tally: inout Tally) -> Bool {
        let lines = lines(of: rest)
        tally.all.formUnion(stackedNumbers(in: lines))
        for line in lines {
            if holdsLetterCode(line) { return false }
            tally.all.formUnion(looseNumbers(in: line))
            tally.all.formUnion(line.numbers.filter { isCandidate($0, in: line) }.map(\.digits))
        }
        return true
    }

    static func isValid(_ code: String) -> Bool {
        (4 ... 8).contains(code.count) && code.allSatisfy(isDigit)
    }

    @MainActor
    static func copy(_ code: String, to pasteboard: NSPasteboard = .general) {
        let item = NSPasteboardItem()
        item.setString(code, forType: .string)
        item.setString("", forType: concealedType)
        // Keeps the code off Universal Clipboard: it is for this Mac's browser.
        pasteboard.prepareForNewContents(with: .currentHostOnly)
        pasteboard.writeObjects([item])
    }
}
