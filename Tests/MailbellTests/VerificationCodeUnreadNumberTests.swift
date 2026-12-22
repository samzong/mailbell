@testable import mailbell
import XCTest

/// A number or letter code the finder does not read still counts against the code it reads.
final class VerificationCodeUnreadNumberTests: XCTestCase {
    private let subject = "Your Example verification code"

    func testANumberInAnUnreadLayoutStillCountsAsACode() {
        let html: [(subject: String, body: String)] = [
            (
                "Your verification code",
                "Your verification code is:\n482913\nNeed help? Call us and have your PIN ready. Your PIN is 4821."
            ),
            ("Sign in to Example", "Enter this code to finish signing in:\n482913\nOn the kiosk, your PIN is 4821."),
            ("Your Example security code", "482913\nConference bridge for support: access code: 7712053")
        ]
        for item in html {
            let code = findCode(item.subject, item.body, html: true)
            XCTAssertNil(code, item.body)
        }
        let plain: [(subject: String, body: String)] = [
            ("Your Uber verification code", "Your Uber code is 4829. Never share this code.\nYour PIN is 7712."),
            ("Your verification code", "Use 482913 to verify your account.\n\nYour PIN is 4821 for phone support."),
            ("Sign-in code", "Your code is 482913. Your previous code 771205 is no longer valid.")
        ]
        for item in plain {
            XCTAssertNil(findCode(item.subject, item.body), item.body)
        }
        let units = "Your verification code is 482913. This code expires in 3600 seconds."
        XCTAssertEqual(findCode("Example", units), "482913")
        let discard = "Your security code is 482913. If you did not request it, you can safely discard this email."
        XCTAssertEqual(findCode("Example", discard), "482913")
    }

    func testAnUnreadCodeStillCountsAgainstAnotherNumber() {
        let second = "\n\nIf you call us, your access code is 771205."
        for code in [
            "482913(valid for 10 minutes).", "`482913`", "_482913_", "482\u{2011}913", "482\u{202F}913", "12 34 56"
        ] {
            XCTAssertNil(findCode(subject, "Your verification code is \(code)\(second)"), code)
        }
        XCTAssertNil(findCode(subject, "Hello Sam, please enter 482913 in the app.\(second)"))
    }

    func testNoWrongNumberOrPartOfACode() {
        let bodies = [
            "Hi,\nYour Example verification code is\n482913. It expires in 10 minutes.\n\nYour PIN is 7712.",
            "Your verification code:\n\n# 482913\n\nJoining the call instead? Your passcode is 7712054.",
            "Your Example code is 482913 (10 minutes).\nYour PIN is 7712.",
            "Your verification code is 4829\u{2013}AB3F.",
            "Your verification code is 4829 - AB3F",
            "Your verification code is 4829 AB3F",
            "Your verification code is 4829 \u{2026}",
            "482 \u{2013} 9137 is your verification code",
            "Your verification code is 482913 and your reference 77120.",
            "Your verification code:\n4829\n7712",
            "You get a text: \"Your verification code is 482913\". An attacker can phish it.",
            "We are unable to process your request at this time\nCode: 4001"
        ]
        for body in bodies {
            XCTAssertNil(findCode(subject, body), body)
        }
        let spaced = "Your verification code is\n4 8 2 9 1 3\nAccess code: 7712054"
        XCTAssertNil(findCode(subject, spaced, html: true))
        let phone = "Your verification code is 482913. If you did not ask for it, call 555-0199."
        XCTAssertEqual(findCode(subject, phone), "482913")
    }

    func testAGroupWithLettersAfterTheCodeGivesNoCode() throws {
        for tail in ["/AB3F", ".AB3F", ":AB3F", " (AB3F)", " [AB3F]", "\nAB3F"] {
            XCTAssertNil(findCode(subject, "Your verification code is 4829\(tail)"), tail)
        }
        let html = "<p>Your verification code is <b>4829</b>\n<b>AB3F</b></p>"
        XCTAssertNil(findCode(subject: subject, in: try codePreview(html, html: true)))
        for body in [
            "1471 . 5827 is your Example verification code", "482-\n9137 is your Example verification code.",
            "1471=\n5827 is your Example verification code"
        ] {
            XCTAssertNil(findCode("Example", body), body)
        }
        let cut = try codePreview("Your verification code is 4829\n> 1375. It expires in 10 minutes.", html: false)
        XCTAssertNil(findCode(subject: subject, in: cut))
    }

    func testPermanentCredentialsGetNoCode() {
        let cases: [(subject: String, body: String?)] = [
            ("OTP is 0000 for all test users", nil),
            ("Welcome", "Password reset complete. Your new login PIN is 4829."),
            ("Printer", "Log in at the printer with your PIN: 4829"),
            ("Reminder: enable 2FA this week", "Your PIN is 4829."),
            ("Alarm", "Hi all, the new alarm security code is 4829."),
            ("Zoom", "Log in to Zoom first, the passcode is 482913.")
        ]
        for item in cases {
            let found = findCode(item.subject, item.body)
            XCTAssertNil(found, item.subject)
        }
        for (pin, expected) in [
            ("Your one-time PIN is 4829", "4829"), ("Your one-time PIN is 482913.", "482913"),
            ("482913 is your one-time PIN.", "482913")
        ] {
            XCTAssertEqual(findCode("Example", pin), expected, pin)
        }
        let later = "Your code is 482913, tel 5550199"
        XCTAssertNil(findCode("Sign-in code", later), later)
        let security = "Please use the following security code for the Example account.\n\nSecurity code: 7712054"
        XCTAssertEqual(
            findCode("Example account security code", security),
            "7712054"
        )
    }

    func testErrorCodesAndSampleCodesGetNoCode() {
        for body in [
            "Unable to sign in, code: 4001", "Unable to sign in - code: 4001", "Failed to log in: code: 4001",
            "Login failed with the following code: 4001", "SSO login failed: the code is 4001",
            "Unable to verify your identity at this time, code: 4001", "Login failed, the code is 1045.",
            "You may get a text saying \u{2018}Your verification code is 482913\u{2019}. Never share it.",
            "Scammers may text you: 'Your verification code is 482913'.",
            "Example: Your verification code is 771205.", "Your verification code is 123456."
        ] {
            XCTAssertNil(findCode("Sign-in alert", body), body)
        }
        XCTAssertNil(findCode("[Alert] Unable to log in - code: 4001", nil))
        XCTAssertNil(findCode("Verification code not accepted", "Sign-in failed. Report this code: 4001 to support."))
        XCTAssertNil(findCode("Weekly sync", "Access code: 482913 - join at https://meet.example.com/login"))
        XCTAssertEqual(findCode("Example", "Don't share it. Your verification code is 482913."), "482913")
    }

    func testCommonTemplatesKeepTheirCode() throws {
        XCTAssertEqual(findCode("Your single-use code", "Your single-use code is: 482913"), "482913")
        XCTAssertEqual(findCode("Example", "Your 6-digit verification code is 482913."), "482913")
        XCTAssertEqual(findCode("Example", "482913 is your verification code for Example"), "482913")
        XCTAssertEqual(findCode("Example", "**Verification code:** 482913"), "482913")
        XCTAssertEqual(findCode("Example", "Your verification code is 482913.\n\nExample Savings Bank"), "482913")
        XCTAssertNil(findCode("Example", "Your verification code is 482913. Save 20% today."))
        let wrapped = "<p>\n  Your verification code is\n  <strong>482913</strong>.\n</p>"
        XCTAssertEqual(findCode(subject: "Example", in: try codePreview(wrapped, html: true)), "482913")
        let address = "Please use the verification code below to confirm your email address (sam@example.com):"
            + "\n\n482913"
        XCTAssertEqual(findCode(subject: "Example", in: try codePreview(address, html: false)), "482913")
    }

    func testACodeWrappedBetweenItsGroupsIsNotCutShort() throws {
        for body in [
            "Your verification code is 4829\n1375 and it expires in 10 minutes.",
            "Your verification code is 4829-\n1375 and it expires in 10 minutes.",
            "Your verification code is 4829 -\n1375 Example"
        ] {
            XCTAssertNil(findCode(subject, body), body)
        }
        let html = "<p>Your verification code is 4829<br>1375 and it expires in 10 minutes.</p>"
        XCTAssertNil(findCode(subject: subject, in: try codePreview(html, html: true)))
        XCTAssertEqual(findCode(subject, "Your verification code is 4829\n1455 Market St"), "4829")
    }

    func testDigitsInTableCellsOrNestedElementsCountAgainstAnotherNumber() throws {
        let second = "<p>If you call support, your security code is 7712.</p>"
        let cell = { (digits: [String]) in digits.map { "<td>\($0)</td>" }.joined() }
        for digits in [
            "<table><tr>" + cell(["4", "8", "2", "9", "1", "3"]) + "</tr></table>",
            "<table><tr>" + cell(["482", "913"]) + "</tr></table>",
            ["4", "8", "2", "9", "1", "3"].map { "<span><font><b>\($0)</b></font></span>" }.joined(separator: "\n")
        ] {
            let html = "<p>Enter this verification code to sign in:</p>" + digits + second
            XCTAssertNil(findCode(subject: subject, in: try codePreview(html, html: true)), digits)
        }
        let alone = "<p>Enter this verification code to sign in:</p><p>Thanks.</p>" + second
        XCTAssertEqual(findCode(subject: subject, in: try codePreview(alone, html: true)), "7712")
    }

    func testAnApostropheDoesNotHideAQuotation() {
        for body in [
            "Don\u{2019}t share your codes. Scammers may text you: \u{2018}Your verification code is 482913\u{2019}.",
            "Check your users' devices. They may get a text: 'Your verification code is 482913'.",
            "You will get a text, e.g. 482913 is your Example verification code."
        ] {
            XCTAssertNil(findCode("Example", body), body)
        }
        XCTAssertEqual(findCode("Example", "Don\u{2019}t share it. Your verification code is 482913."), "482913")
    }

    func testNumbersInLinksAndWordsDoNotCountButAWrappedCodeDoes() {
        let code = "Your verification code is 482913."
        for other in [" Or sign in with this link: https://example.com/auth/77120534", " Sign in on build v77120534."] {
            XCTAssertEqual(findCode("Example", code + other), "482913", other)
        }
        XCTAssertNil(findCode("Example", code + " Or sign in with this number: 77120534"))
        let wrapped = "Hi,\nYour Example verification code is\n482913. It expires in 10 minutes.\n"
            + "If you call us to sign in, your security code is 7712."
        XCTAssertNil(findCode("Example", wrapped))
    }
}
