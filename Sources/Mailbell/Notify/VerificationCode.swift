import AppKit
import Foundation
import OTPX

enum VerificationCode {
    static let concealedType = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")

    private static let extractor = try? OTPXExtractor()

    static func extract(
        subject: String,
        from: String = "",
        body: String = "",
        isHTML: Bool = false,
        isComplete: Bool = true
    ) -> String? {
        guard let code = extractor?.extract(
            subject: withoutUnrelatedNumbers(subject),
            from: from,
            body: body,
            isHTML: isHTML,
            isComplete: isComplete
        ).code, isValid(code) else {
            return nil
        }
        return code
    }

    /// Keeps a number in the subject only next to code wording, such as `code is 482913` or
    /// `482913 is your code`. Otherwise otpx can pick a year, a card ending or an order number.
    private static func withoutUnrelatedNumbers(_ subject: String) -> String {
        func withoutNumbers(_ part: Substring) -> String {
            part.replacingOccurrences(of: "[A-Za-z0-9]*[0-9][A-Za-z0-9]*", with: "", options: .regularExpression)
        }
        guard let code = subject.range(of: codeInSubject, options: .regularExpression) else {
            return withoutNumbers(subject[...])
        }
        return withoutNumbers(subject[..<code.lowerBound]) + subject[code] + withoutNumbers(subject[code.upperBound...])
    }

    private static let codeInSubject: String = {
        let wording = "(?i:code|passcode|password|otp|pin|c[oó]digo|codice|kode|код|验证码|驗證碼|認証コード|認証番号|인증번호)"
        let link = "(?:[:：–—-]|(?i:is|es|est|ist|lautet|è|é)(?= )|[是為为は])"
        let notJoined = "(?![A-Za-z0-9]|[–—-](?:[A-Z]*[0-9]|[A-Z]{3}))"
        let code = "(?<![A-Z0-9]{3,8}[–—-])(?:[0-9]{3,4}[ -][0-9]{3,4}|(?=[A-Z]*[0-9])[A-Z0-9]{4,8})\(notJoined)"
        let prefix = "^(?:\\[[^\\]]{0,40}\\]|【[^】]{0,40}】|[^:：]{1,40}[:：])? {0,2}(?:G-)?"
        let afterWording = "(?<=\(wording)(?:(?: \\p{L}{1,20}){0,2} {0,2}\(link))? {0,2})\(code)"
        let beforeWording = "(?<=\(prefix))\(code)(?= {0,2}\(link).{0,80}\(wording))"
        return "\(afterWording)|\(beforeWording)"
    }()

    static func isValid(_ code: String) -> Bool {
        (4 ... 12).contains(code.utf8.count) && code.utf8.allSatisfy { byte in
            (48 ... 57).contains(byte) || (65 ... 90).contains(byte) || (97 ... 122).contains(byte)
        }
    }

    @MainActor
    static func copy(_ code: String, to pasteboard: NSPasteboard = .general) {
        let item = NSPasteboardItem()
        item.setString(code, forType: .string)
        item.setString("", forType: concealedType)
        pasteboard.prepareForNewContents(with: .currentHostOnly)
        pasteboard.writeObjects([item])
    }
}
