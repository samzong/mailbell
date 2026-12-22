import AppKit
@testable import mailbell
import XCTest

/// The three layouts, the fetch limit, and the clipboard.
final class VerificationCodeTests: XCTestCase {
    func testFindsOneClearCode() throws {
        let cases: [CodeCase] = [
            CodeCase("Your verification code", "Your verification code is 482913. It expires in 10 minutes.", "482913"),
            CodeCase("G-482913 is your Example verification code", nil, "482913"),
            CodeCase("Sign in to Example", "Use this code to sign in:\n\n482913\n\nNot you? Ignore it.", "482913"),
            CodeCase("Your one-time password", "Your one-time password (OTP) is 4829. Do not share it.", "4829"),
            CodeCase("Security alert: new sign-in", "Security code: 482 913", "482913"),
            CodeCase("Verify your email", "Your verification code is 4829-1375", "48291375"),
            CodeCase("482913 is your Example login code", "Your code: 482913\nEnter it in the open window.", "482913"),
            CodeCase("Code", "Your verification code\n482913\nIt expires in 15 minutes.\n© 2026 Example", "482913"),
            CodeCase("Verify", "Your verification code is 482913. It expires on 12/21/2026 at 10:30.", "482913"),
            CodeCase("Two-factor", "Your 2FA code:482913", "482913"),
            CodeCase("Sign-in code", "Enter this code\n\n4829\n\nCall 1-800-555-0199\n121 Main St, CA 95032", "4829"),
            CodeCase("Reset", "| Enclosed is your verification code. | Your verification code is: 482913. |", "482913"),
            CodeCase("Sign-in code", "Your code: 48291\nExample Inc, 1 Main St, Springfield, IL 62701", "48291"),
            CodeCase("Sign-in code", "Use this code to sign in to your account.\n\n414121\n\nIt expires.", "414121"),
            CodeCase("Sign-in code", "Your code is 482913—enter it now", "482913"),
            CodeCase("Sign-in code", "Your sign-in code is *482913*\n\nExample Inc., 2300 Harrison Street", "482913"),
            CodeCase("Sign-in code", "Your verification code is **482913**\n\nNot you? Call 2345 6789.", "482913"),
            CodeCase("Code", "Your verification code is 482913. If you did not ask, call us on 2345 6789.", "482913"),
            CodeCase("Sign-in code", "Your code is 482913. It expires in 3600 seconds.\n© 2019-2026 Example", "482913"),
            CodeCase("Sign-in code", "Request ID: 77120534\nYour code is 482913", "482913"),
            CodeCase("Sign-in code", "Enter this verification code to finish signing in:\n           482913", "482913"),
            CodeCase("Sign-in code", "Your code: 482\u{00A0}913", "482913"),
            CodeCase("YOUR ONE-TIME CODE IS 48291", nil, "48291"),
            CodeCase("Sign-in code", "Your one-time password (OTP) is 4829.", "4829"),
            CodeCase("Sign-in code", "Use the code below to sign in.\n\n482913", "482913"),
            CodeCase("Sign-in code", "This is a 100% official message.\nYour code is 482913", "482913"),
            CodeCase("Sign-in code", "Enter the 6-digit code below to verify your identity.\n\n482913", "482913"),
            CodeCase("Sign-in code", "Your  verification code  is:  482913 ", "482913"),
            CodeCase("Sign-in code", "Your code is 482913\n\nYou can turn off promotional emails.", "482913"),
            CodeCase("Sign-in code", "OTP: 482913", "482913"),
            CodeCase("Sign-in code", "Your one-time PIN is 4829", "4829"),
            CodeCase("Sign-in code", "Your verification code is 482913.\n© 2026 Example, Inc.", "482913"),
            CodeCase("Sign-in code", "Use the code below to sign in.\n\n482913\n\n© 2026 Example", "482913"),
            CodeCase("Code", "Your Apple verification code is:\n\n601238\n\nEnter this code on the page.", "601238")
        ]
        for item in cases {
            XCTAssertEqual(findCode(item.subject, item.body), item.code, item.subject)
            // The app reads the fetched part, whose lines end with CRLF.
            guard let body = item.body else { continue }
            let fetched = try codePreview(body.replacingOccurrences(of: "\n", with: "\r\n"), html: false)
            XCTAssertEqual(findCode(subject: item.subject, in: fetched), item.code, body)
        }
    }

    func testSkipsMailWithoutOneClearCode() {
        let cases: [(subject: String, body: String?)] = [
            ("Your order #482913 has shipped", "Order 482913 is on its way."),
            ("Save today", "Use promo code 4829 for 20% off."),
            ("Meeting", "Meeting at 10:30, call +1 555 123 4567"),
            ("Receipt", "Total: $1,234.56 paid with the card ending in 4821."),
            ("Address updated", "Your ZIP code 94107 has been updated."),
            ("Reset your password", "Use this link to reset your password."),
            ("Tracking", "Tracking code 1Z999AA10123456784"),
            ("Your code", "Your code is 1234567890"),
            ("Server", "Error code 5012 occurred."),
            ("Your code is 482913", "Your new code is 771205."),
            ("Weekly digest", "482913 people read this week's issue."),
            ("Sign in", "HERE'S YOUR ONE TIME CODE IZV4TE This code expires in 30 minutes. PO Box 900, CA 90213-0900"),
            ("Your receipt", "Account: #GN00032370 Payment Method: Visa **7651 Receipt Date: 12/21/2026"),
            ("Login alert", "If it was not you, please call 800-403-0864 and use code word ALPHA."),
            ("Access", "Call 555 1234 to get your access code."),
            ("Payment code", "Your code was charged $4829.00 today."),
            ("Your code", "Find your code at https://example.com/c/482913"),
            ("Your Steam Guard code", "Your Steam Guard code: XK4P9\n\nExample Corp, 10400 NE 4th St, WA 98004"),
            ("Sign in", "Your login code is XK4-P9Q. This code expires in 1800 seconds."),
            ("Your code", "Your code is shown in the app.\nExample Inc, 10400 Main Street"),
            ("Order update", "Order 482913 confirmed. Enter your PIN at pickup."),
            ("Sign in", "Your access code is ready. Call 555-0199 x 4410"),
            ("Your code", "Your code is 4829\u{202C}13"),
            ("Your code", "Your code is 4829\u{200E}13"),
            ("Your code", "Your code is 482913–552"),
            ("Your code", "Your code is 13\u{202C}4829"),
            ("Your login code", "Your login code: XK4P9\n\nOr use backup code 48291375."),
            ("Your code", "Your code is below. It expires in 1800 seconds.")
        ]
        for item in cases {
            let code = findInSignInMail(subject: item.subject, body: item.body)
            XCTAssertNil(code, item.subject)
        }
    }

    func testSkipsNumbersThatAreNotTiedToTheCodeWord() {
        let cases: [(subject: String, body: String?)] = [
            ("PIN", "The PIN for your debit card ending in 4821 was changed on 22 December 2026."),
            ("Code", "We sent a verification code by text message to the phone number ending in 4821."),
            ("Code", "Your verification code is K7X-2QF. If you did not ask for it, call us on 2345 6789."),
            ("Code", "Your code is K7X2QF. It expires in 10 minutes.\n© 2015-2026 Example Inc."),
            ("Code", "Your code is 4829-XKQP."),
            ("Re: platform/api | Fix code path for retries (!4829)", nil),
            ("How we deleted 50000 lines of code", nil),
            ("Build 48291 failed with exit code 1", nil),
            ("Your verification code for order 482913", nil),
            ("Address", "PIN code: 560038"),
            ("Order", "Order number: 482913\nUse code THANKS10 for 10% off."),
            ("Sale", "Use promo code 4829 for 20% off your order. Enter the code at checkout."),
            ("Adresse", "code postal 75002 Paris"),
            ("Code", "Your code. 4829 people use it."),
            ("Code", "Your code$4829"),
            ("Code 2026 release notes", nil),
            ("Code", "Your code4829"),
            ("Code", "Use the code below.\n\nRef 77120534"),
            ("Code", "ref#48291 is your code"),
            ("Code", "Your code is 4829-abcd")
        ]
        for item in cases {
            let code = findInSignInMail(subject: item.subject, body: item.body)
            XCTAssertNil(code, item.subject)
        }
    }

    func testSkipsLayoutsItDoesNotRead() {
        for body in [
            "Code 482913 — call us if this was not you.", "OTP-482913", "code=482913",
            "Your code for Example is 482913", "We will get you signed in.\n966455\nThis code is required",
            "Use 482913 to verify your account.", "Your verification code is 2026.", "PIN: 4829",
            "Your Example code is 2015. Never share it."
        ] {
            XCTAssertNil(findCode("Sign-in code", body), body)
        }
    }

    func testSkipsANumberThatTheFetchLimitMayHaveCut() {
        XCTAssertNil(findCode("Sign-in code", "Your code is 4829", complete: false))
        XCTAssertNil(findCode("Sign-in code", "Your code is 482913", complete: false))
        let early = "Your code is 482913.\n" + String(repeating: "Thanks. ", count: 11)
        XCTAssertEqual(findCode("Sign-in code", early, complete: false), "482913")
        XCTAssertEqual(findCode("Sign-in code", "Your code is 482913"), "482913")
    }

    func testCutNearACodeGivesNoCode() {
        for tail in ["Your code is 4829 - ", "Your code is 4829 – ", "Your device code is 4829 "] {
            let body = String(repeating: "Hello. ", count: 20) + tail
            XCTAssertNil(findCode("Sign-in code", body, complete: false), tail)
        }
        let early = "Your code is 4829.\n" + String(repeating: "Hello. ", count: 12)
        XCTAssertEqual(findCode("Sign-in code", early, complete: false), "4829")
        let short = "Your code is 4829.\nHi"
        XCTAssertNil(findCode("Sign-in code", short, complete: false))
    }

    func testOnlyDigitCodesAreValid() {
        XCTAssertTrue(VerificationCode.isValid("4829"))
        XCTAssertTrue(VerificationCode.isValid("48291375"))
        for value in ["482", "482913750", "48 29", "４８２９", "abcd", "", "4829\n"] {
            XCTAssertFalse(VerificationCode.isValid(value), value)
        }
    }

    @MainActor
    func testCopyWritesOnlyTheCodeAndMarksItConcealed() throws {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("mailbell.test.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.setString("previous", forType: .string)

        VerificationCode.copy("482913", to: pasteboard)

        XCTAssertEqual(pasteboard.string(forType: .string), "482913")
        XCTAssertEqual(Set(pasteboard.pasteboardItems?.first?.types ?? []), [.string, VerificationCode.concealedType])
        XCTAssertEqual(pasteboard.pasteboardItems?.count, 1)
    }
}
