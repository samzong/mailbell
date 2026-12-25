@testable import mailbell
import XCTest

struct CodeCase {
    let subject: String
    let body: String?
    let code: String

    init(_ subject: String, _ body: String?, _ code: String) {
        self.subject = subject
        self.body = body
        self.code = code
    }
}

func findCode(_ subject: String, _ body: String?, complete: Bool = true, html: Bool = false) -> String? {
    VerificationCode.find(
        subject: subject, body: body.map { VerificationCode.Body(text: $0, isComplete: complete, isHTML: html) }
    )
}

/// Finds a code the way the app does: in the text a fetched message part gives.
func findCode(subject: String, in preview: MessagePreview) -> String? {
    VerificationCode.find(subject: subject, body: preview.codeText)
}

/// Finds a code in a mail whose subject also talks about signing in, so a test
/// of another rule does not pass only because the mail lacks sign-in words.
func findInSignInMail(subject: String, body: String?) -> String? {
    findCode(VerificationCode.isReplyOrForward(subject) ? subject : "Sign-in code - " + subject, body)
}

/// A whole message part, as fetched.
func codePreview(_ text: String, html: Bool) throws -> MessagePreview {
    var part = PreviewPart(section: "1", subtype: html ? "HTML" : "PLAIN", charset: "UTF-8", encoding: "8BIT")
    part.octets = text.utf8.count
    return try XCTUnwrap(MessagePreview(data: Data(text.utf8), part: part))
}
