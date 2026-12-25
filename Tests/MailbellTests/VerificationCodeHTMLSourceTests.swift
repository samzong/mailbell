@testable import mailbell
import XCTest

/// How the HTML source is written must not change what the finder reads.
final class VerificationCodeHTMLSourceTests: XCTestCase {
    private let support = "<p>If you call support, your security code is 7712.</p>"

    private func find(_ subject: String, _ html: String) throws -> String? {
        try findCode(subject: subject, in: codePreview(html, html: true))
    }

    /// U+200C, U+200D and combining marks join the ">" before them into one
    /// character, which must still end the tag.
    func testAJoiningCharacterAfterATagDoesNotHideText() throws {
        for mark in ["\u{200C}", "\u{200D}", "\u{034F}", "\u{200C}\u{200D}"] {
            let split = "<p>Your verification code is <b>4829</b>\(mark)1375</p>"
            XCTAssertEqual(try find("Example", split), "48291375", "never 4829 alone")
            let second = "<p>Your verification code is 482913.</p>"
                + "<p>\(mark)Your backup verification code is 771205.</p>"
            XCTAssertNil(try find("Example", second), "the second code counts")
            let cells = "<p>Enter this verification code to sign in:</p><table><tr>"
                + "482913".map { "<td>\(mark)\($0)</td>" }.joined() + "</tr></table>" + support
            XCTAssertNil(try find("Your Example verification code", cells), "never 7712")
            // On its own the mark would hide the whole paragraph.
            let quoted = "<p class=\"a\"\(mark)>Your verification code is 482913.</p>"
            XCTAssertEqual(try find("Example", quoted), "482913", "a mark after an attribute value")
            let kept = "<p>\(mark)Your verification code is <b>482913</b>\(mark).</p>"
            XCTAssertEqual(try find("Example", kept), "482913")
        }
        // Only a mark after "<", ">" or a quote is dropped: letters keep their accents.
        let accents = try codePreview("<p>\u{200C}Cafe\u{0301} na\u{0308}ive</p>", html: true).codeText.text
        XCTAssertEqual(Array(accents.unicodeScalars), Array("Cafe\u{0301} na\u{0308}ive".unicodeScalars))
        // The displayed preview keeps its own tag rules.
        let shown = try codePreview("<p>The sale ends <b>today</b>\u{200D}. See you <i>soon</i></p>", html: true)
        XCTAssertEqual(shown.text, "The sale ends todaysoon")
    }

    /// Indentation and padding between inline elements widen the gap, and a
    /// code split over the elements still counts.
    func testIndentedSourceDoesNotHideASplitCode() throws {
        let subject = "Your Example verification code"
        let intro = "<p>Enter this verification code to sign in:</p>\n"
        let indent = String(repeating: " ", count: 24)
        let halves = intro + "<p>\n\(indent)<span>482</span>\n\(indent)<span>913</span>\n</p>\n" + support
        XCTAssertNil(try find(subject, halves), "never 7712")
        let tabs = intro + "<p>\r\n\t\t\t\t\t\t<span>482</span>\r\n\t\t\t\t\t\t<span>913</span>\r\n</p>" + support
        XCTAssertNil(try find(subject, tabs), "never 7712")
        let digits = intro + "<div class=\"code\">\n"
            + "482913".map { "\(indent)<span class=\"digit\">\($0)</span>\n" }.joined() + "</div>\n" + support
        XCTAssertNil(try find(subject, digits), "never 7712")
        let padded = intro + "<p>482" + String(repeating: "&nbsp;", count: 18) + "913</p>" + support
        XCTAssertNil(try find(subject, padded), "never 7712")
        let together = intro + "<p><span>482</span><span>913</span></p>" + support
        XCTAssertNil(try find(subject, together), "never 7712")
        // A far number does not join a nearer split code into a run too long to count.
        let far = intro + "<p><span>482</span> <span>913</span>" + String(repeating: "&nbsp;", count: 20)
            + "<span>5550</span> <span>1234</span> <span>99</span></p>" + support
        XCTAssertNil(try find(subject, far), "never 7712")
        // What a browser shows as one space is not read as one: no button, as before.
        let sameNode = "<p>Verification code: 482913\n\(indent)5736 is your order number.</p>" + support
        XCTAssertNil(try find("Example", sameNode), "never 7712")
        XCTAssertNil(try find("Example", "<p>Your security code is 1100\n\(indent)6603 is your order number.</p>"))
        // Indentation alone does not cost the button.
        let plain = "<p>\n\(indent)Your verification code is\n\(indent)<b>482913</b>.\n</p>"
        XCTAssertEqual(try find("Example", plain), "482913")
    }

    /// Hidden preheader padding mixes "&nbsp;" with zero-width and combining
    /// characters. The entity is still a space.
    func testPreheaderPaddingIsNotText() throws {
        let paddings = [
            "&#847;&zwnj;&nbsp;", "&#847;&zwnj;&nbsp;&#8199;&#65279;", "&zwnj;&nbsp;", "&nbsp;&zwnj;",
            "&#8204;&nbsp;", "&nbsp;&#8204;", "&nbsp;&#847;", "&#x200C;&#xA0;", "&NBSP;&#847;"
        ]
        for padding in paddings {
            for sentence in ["482913 is your Example verification code", "Your Example verification code is 482913"] {
                let html = "<div style=\"display:none\">\(sentence)" + String(repeating: padding, count: 3) + "</div>"
                    + "<p>Enter this code to finish signing in:</p><h1>482913</h1>"
                let preview = try codePreview(html, html: true)
                XCTAssertEqual(findCode(subject: "Example", in: preview), "482913", padding)
                XCTAssertFalse(preview.text?.lowercased().contains("&nbsp") ?? true, padding)
            }
        }
    }
}
