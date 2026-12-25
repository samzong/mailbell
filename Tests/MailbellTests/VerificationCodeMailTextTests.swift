@testable import mailbell
import XCTest

/// The text the finder gets from a message: the reply cut, quoted mail and HTML.
final class VerificationCodeMailTextTests: XCTestCase {
    private let subject = "Your Example verification code"

    func testANumberAfterTheReplyCutCountsAgainstTheCode() throws {
        let text = "Your verification code is 482913.\n--\nYour verification code is 771205."
        let preview = try codePreview(text, html: false)
        XCTAssertEqual(preview.codeText.text, "Your verification code is 482913.")
        XCTAssertNil(findCode(subject: "Sign in", in: preview))
        var signature = preview.codeText
        signature.rest = "Thanks,\nExample"
        XCTAssertEqual(VerificationCode.find(subject: "Sign in", body: signature), "482913")
    }

    func testAnAddressBeforeTheIntroductionKeepsTheCode() throws {
        let google = "Dear Example User,\n\nWe received a request to access your Example Account sam@example.com"
            + " through your email address. Your Example verification code is:\n\n482913\n\nSincerely yours,"
        let plain = try codePreview(google, html: false)
        XCTAssertEqual(findCode(subject: "Example Verification Code", in: plain), "482913")
        XCTAssertEqual(plain.text, "Dear Example User,", "the displayed preview still cuts at the address line")
        let html = "<p>Use this code to sign in as sam@example.com:</p><p>482913</p>"
        XCTAssertNil(findCode(subject: "Example", in: try codePreview(html, html: true)), "a code alone in HTML")
        let hello = "<p>Hello sam@example.com:</p><p>Your login code is <b>482913</b>.</p>"
        XCTAssertEqual(findCode(subject: "Example", in: try codePreview(hello, html: true)), "482913")
        let timed = "Use this code within 10 minutes to sign in:\n\n482913"
        XCTAssertEqual(findCode(subject: "Example", in: try codePreview(timed, html: false)), "482913")
        let earlier = "Your account 77120534 is ready. Your verification code is:\n\n482913"
        XCTAssertEqual(findCode(subject: "Example", in: try codePreview(earlier, html: false)), "482913")
    }

    func testAnHTMLQuoteStillCountsAgainstTheCode() throws {
        let quote = "<div>Your verification code is 482913</div><div class=\"gmail_quote\">On Monday A wrote:"
            + "<blockquote>The verification code 771205 failed</blockquote></div>"
        XCTAssertNil(findCode(subject: "Sign in", in: try codePreview(quote, html: true)))
        let layout = "<p>Your access code is 77120534</p><blockquote>Your verification code is 482913</blockquote>"
        XCTAssertNil(findCode(subject: "Sign in", in: try codePreview(layout, html: true)))
        let signature = "<div>Your verification code is 482913</div><div class=\"gmail_signature\">Example Team</div>"
        XCTAssertEqual(findCode(subject: "Sign in", in: try codePreview(signature, html: true)), "482913")
    }

    func testQuotedMailIsNotTheSendersText() throws {
        let quotes = [
            "De\u{00A0}: Example <no-reply@example.com>\nEnvoyé : lundi\n\nYour verification code is 482913.",
            "From: Example Support\nSent: Monday\n\nYour verification code is 482913.",
            "FYI\n--- Original Message ---\nYour verification code is 482913.",
            "FYI\n===== Original Message =====\nYour verification code is 482913.",
            "Am 21.12.2026 um 10:00 schrieb no-reply@example.com:\n\nYour verification code is 482913."
        ]
        for quoted in quotes {
            XCTAssertNil(findCode(subject: subject, in: try codePreview(quoted, html: false)), quoted)
        }
        let html = "<div>Thanks!</div><blockquote>Your verification code is <b>482913</b>.</blockquote>"
        XCTAssertNil(findCode(subject: subject, in: try codePreview(html, html: true)))
        let blocks = "<center>Sign in to track your parcel</center><center>Your code: 482913</center>"
        XCTAssertNil(findCode(subject: "Example", in: try codePreview(blocks, html: true)))
        let prefixes = [
            "Not read:", "Out-of-office:", "Réponse automatique :", "Abwesenheitsnotiz:", "\u{B2F5}\u{C7A5}:"
        ]
        for prefix in prefixes {
            XCTAssertNil(findCode("\(prefix) Your verification code is 482913", nil), prefix)
        }
    }

    func testSpacedDigitsAndQuotedMailGetNoCode() throws {
        let second = "<p>If you call support, your security code is 7712.</p>"
        for digits in [
            "<span>4</span><span>8</span><span>2</span><span>9</span><span>1</span><span>3</span>",
            "<span>482</span><span>913</span>", "<strong>482</strong> <strong>913</strong>",
            "<span>482</span>-<span>913</span>", "482&nbsp;&nbsp;913"
        ] {
            let html = "<p>Enter this verification code to sign in:</p><p>\(digits)</p>"
                + "<p>This code expires in 10 minutes.</p>" + second
            XCTAssertNil(findCode(subject: subject, in: try codePreview(html, html: true)), digits)
        }
        let german = "Danke!\n\nAm Montag, 21. Dezember 2026 um 10:00 hat Example <no-reply@example.com>"
            + " Folgendes geschrieben:\n\nYour verification code is 482913.\n"
        XCTAssertNil(findCode(subject: subject, in: try codePreview(german, html: false)))
        for body in ["Your verification code is 4829\u{2013}XK.", "Your verification code is 4829 \u{2013} XKQ",
                     "Verification code: 4829 1375-AB"] {
            XCTAssertNil(findCode(subject, body), body)
        }
        let outlook = "Da: Example <no-reply@example.com>\nInviato: lunedì 21 dicembre 2026\nA: Sam\n"
            + "Oggetto: Your Example verification code\n\nYour verification code is 482913.\n"
        let samsung = "FYI\n\n-------- Original message --------\nYour verification code is 482913.\n"
        for quoted in [outlook, samsung] {
            XCTAssertNil(findCode(subject: subject, in: try codePreview(quoted, html: false)), quoted)
        }
        let details = "Your verification code is 482913.\n\nAccount: sam@example.com\nTime: 10:00"
        XCTAssertEqual(findCode(subject: subject, in: try codePreview(details, html: false)), "482913")
        let reset = "To change your password, your code is 482913."
        XCTAssertNil(findCode("Example", reset), "password alone")
        let phone = "Your verification code is 482913. If you did not ask for this code, call 5550199."
        XCTAssertEqual(findCode("Example", phone), "482913")
    }

    func testLetterCodesQuotesAndKeptLineBreaksGetNoCode() throws {
        let second = "\n\nNeed help? Log in to the help centre with your access code: 771205."
        for body in [
            "Your Example verification code is 2015.", "Enter this code on the sign-in page:\n\nXK4P9Q",
            "Here is the Example Guard code you need to login to account sam:\n\nXK4P9"
        ] {
            XCTAssertNil(findCode(subject, body + second), body)
        }
        let quoted = "<p>Your support access code is 771205.</p><blockquote><p>Your verification code is "
            + "<span>482</span><span>913</span></p></blockquote>"
        XCTAssertNil(findCode(subject: "Your verification code", in: try codePreview(quoted, html: true)))
        let banner = "Your support access code is 771205.\n\n--- Your verification code ---\n\nXK4P9Q"
        XCTAssertNil(findCode(subject: "Your verification code", in: try codePreview(banner, html: false)))
        let pre = "<div style=\"white-space:pre-wrap\">Your verification code is 4829\n1375</div>"
        XCTAssertNil(findCode(subject: "Sign-in code", in: try codePreview(pre, html: true)))
        XCTAssertNil(findCode("Example", "We sent a verification code to the email on file for account\n48291375"))
        XCTAssertNil(findCode("Example", "Text your verification code to us\n74658"))
    }

    func testFailureWordingLinksAndAttributionsGetNoCode() throws {
        for body in [
            "Customer cannot log in, the code is 4001.", "Invalid login attempt, the code is 4001.",
            "Authentication timed out, the code is 4084.", "We couldn't verify your identity, the code is 4001.",
            "Access code: 482913 - join at meet.example.com/login",
            "Access code: 482913 (questions: login-help@example.com)"
        ] {
            XCTAssertNil(findCode("Weekly sync", body), body)
        }
        XCTAssertNil(findCode("Verification code invalid", "The code is 4001."))
        XCTAssertNil(findCode("OTP-Bank: new statement", "Your access code: 482913"))
        XCTAssertNil(findCode("Weekly OTP report", "The code is 4829 for the dashboard."))
        XCTAssertEqual(findCode("Example OTP", "Your code is 482913."), "482913")
        for attribution in [
            "Codecademy <learn@codecademy.example> schrieb am Mo., 21. Dez. 2026 um 10:00:",
            "no-reply@example.com wrote:"
        ] {
            let body = "See below.\n\n\(attribution)\n\nYour verification code is 482913."
            XCTAssertNil(findCode(subject: "Sign-in help", in: try codePreview(body, html: false)), attribution)
        }
    }

    func testCommonSignInMailKeepsItsCode() throws {
        let cases = [
            ("Example account password reset", "Please use this code to reset the password for the Example account"
                + " sa*****@example.com.\n\nHere is your code: 4829137", "4829137"),
            ("Example", "Your One-Time Passcode (OTP) is 482913.", "482913"),
            ("Example", "One-Time Passcode (OTP): 482913", "482913"),
            ("Example", "It looks like you're trying to sign in from a new device. Your verification code is 482913.",
             "482913"),
            ("Example", "We got a request saying you forgot your password. Your password reset code is 482913.",
             "482913"),
            ("Example", "If you are unable to sign in with your password, use this verification code: 482913",
             "482913"),
            ("Example", "Your verification code is 482913\n\n1. Open the app\n2. Enter the code", "482913"),
            ("Example", "Your verification code is 482913\n\n24/7 support is here to help.", "482913"),
            ("Example", "Sent at 10:30 on 21.12.2026\n482913 is your Example verification code", "482913"),
            ("Example", "On the Example sign-in page for sam@example.com, enter this verification code:\n\n482913",
             "482913"),
            ("Example", "We received a request to sign in to Example as sam84@example.com. Use this one-time"
                + " password:\n\n482913", "482913")
        ]
        for (subject, body, expected) in cases {
            XCTAssertEqual(findCode(subject: subject, in: try codePreview(body, html: false)), expected, body)
        }
        XCTAssertNil(findCode("Weekly sync", "Log in to see the recording.\n\nYour access code: 482913"))
    }

    func testFailurePhrasesQuotedHeadersAndHiddenCharacters() throws {
        for body in [
            "We could not verify your identity, the code is 4001.", "You can't log in, the code is 4001.",
            "Login blocked, the code is 4001.", "Incorrect login, the code is 4001.",
            "Access code: 482913 - join at login.example.com", "Sign in to see your code.\n94103"
        ] {
            XCTAssertNil(findCode("Weekly sync", body), body)
        }
        XCTAssertNil(findCode("Verification code expired", "The code is 4001."))
        XCTAssertNil(findCode("Verification code: 482913 (invalid)", nil))
        XCTAssertFalse(VerificationCode.isReplyOrForward("Your sign-in code (re: new device) is 482913"))
        let gmail = "FYI\n\n*From:* Example <no-reply@example.com>\n*Sent:* Monday\n\nYour verification code is 482913."
        let named = "Am 21.12.2026 schrieb Example Code <no-reply@example.com>:\n\nYour verification code is 482913."
        for quoted in [gmail, named] {
            XCTAssertNil(findCode(subject: subject, in: try codePreview(quoted, html: false)), quoted)
        }
        let kept = [
            "Your verification code is 482\u{200B}913.", "Click 'Verify' and enter this verification code: 482913",
            "Your verification code is 482913, valid until December 21, 2026.",
            "Your verification code is 482913\n\n10 minutes left", "Your verification code is 482913\n1455 Market St",
            "YOUR VERIFICATION CODE IS 482913 ABCD."
        ]
        for body in kept.dropLast() {
            XCTAssertEqual(findCode("Example", body), "482913", body)
        }
        XCTAssertNil(findCode("Example", kept[kept.count - 1]), "a capital group after the code")
        XCTAssertEqual(findCode("482913 is your Booking.com verification code", nil), "482913")
        let preheader = "<div style=\"display:none\">Your verification code is 482913&#847;&zwnj;&nbsp;&#847;&zwnj;"
            + "</div><p>Your verification code is <b>482913</b>.</p>"
        let padded = try codePreview(preheader, html: true)
        XCTAssertEqual(findCode(subject: "482913 is your Example verification code", in: padded), "482913")
    }

    func testTheDisplayedPreviewKeepsItsOwnHTMLRules() throws {
        let html = "<center>Sign in to track</center><center>your parcel\ntoday</center>"
        XCTAssertEqual(try codePreview(html, html: true).text, "Sign in to trackyour parcel today")
        // A source line that starts with ">" still ends the displayed preview.
        XCTAssertEqual(try codePreview("<p>It costs\n> 5 dollars</p>", html: true).text, "It costs")
    }

    func testALineBreakInTheHTMLSourceIsASpace() throws {
        for line in ["\n", "\r\n", "\r"] {
            for html in [
                "<p>Your verification code is\(line)<b>482913</b>.</p>",
                "<p>Your verification\(line)code is 482913.</p>"
            ] {
                XCTAssertEqual(findCode(subject: "Example", in: try codePreview(html, html: true)), "482913", html)
            }
            let split = "<p>Your verification code is 4829\(line)1375 Thanks</p>"
            XCTAssertNil(findCode(subject: "Example", in: try codePreview(split, html: true)), "never 4829 alone")
        }
    }

    func testWordsInALinkAreNotSignInWording() throws {
        let code = " with this access code:\n482913"
        XCTAssertEqual(findCode("Weekly sync", "Sign in to the bridge" + code), "482913")
        XCTAssertNil(findCode("Weekly sync", "Join the bridge" + code))
        XCTAssertNil(findCode("Weekly sync", "Join at https://meet.example.com/login" + code))
        XCTAssertNil(findCode("Weekly sync", "Questions? login-help@example.com. Enter this access code:\n482913"))
        XCTAssertNil(findCode("482913 is your pickup code", "https://example.com/verification-code\n\nThanks."))
        XCTAssertEqual(findCode("482913 is your pickup code", "Your verification code\n\nThanks."), "482913")
    }

    func testALetterCodeInQuotedMailHidesEveryNumber() throws {
        let html = "<p>Your security code is 7712.</p><blockquote>Your code is XK4P9.</blockquote>"
        XCTAssertNil(findCode(subject: subject, in: try codePreview(html, html: true)))
        let plain = "<p>Your security code is 7712.</p><blockquote>Thanks for your help.</blockquote>"
        XCTAssertEqual(findCode(subject: subject, in: try codePreview(plain, html: true)), "7712")
    }

    func testATagLikeMarkAndAnApostropheDoNotHideText() throws {
        let html = "<p>This code is valid for <10 minutes. Your verification code is 482913.</p>"
            + "<p>Your backup verification code is 771205.</p>"
        XCTAssertNil(findCode(subject: "Sign in to Example", in: try codePreview(html, html: true)))
        let scam = "Beware of scams. A fake text may read \u{2018}Here\u{2019}s your Example verification code:"
            + " 482913\u{2019} and ask you to reply."
        XCTAssertNil(findCode("Example", scam))
        XCTAssertEqual(findCode("Example", "Goodreads: your verification code is 482913."), "482913")
        XCTAssertNil(findCode("Example", "The text reads: your verification code is 482913."))
    }

    func testAHostileAttributionLineStaysCheap() throws {
        let hostile = "Hi\r\n" + String(repeating: "<@", count: 2040) + ":\r\n"
        let clock = ContinuousClock()
        let time = try clock.measure { _ = try codePreview(hostile, html: false) }
        XCTAssertLessThan(time, .seconds(1))
        let bare = "This code does not work for me.\nno-reply@example.com schrieb:\nYour verification code is 482913."
        XCTAssertNil(findCode(subject: "Help with my account", in: try codePreview(bare, html: false)))
        let spaced = "<p>Your verification code is 482&ensp;913.</p><p>Your login code: 771205</p>"
        XCTAssertNil(findCode(subject: "Example", in: try codePreview(spaced, html: true)))
    }
}
