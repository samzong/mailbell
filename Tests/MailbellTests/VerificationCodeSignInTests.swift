@testable import mailbell
import XCTest

/// A code counts only near sign-in wording, or under a subject that names a sign-in code.
final class VerificationCodeSignInTests: XCTestCase {
    func testFindsCodesWhoseOwnSentenceSignsIn() {
        let cases: [CodeCase] = [
            CodeCase(
                "Microsoft account security code",
                "Please use the following security code for the Microsoft account.\n\nSecurity code: 7712054",
                "7712054"
            ),
            CodeCase("Example", "Your verification code is 482913. It expires soon.", "482913"),
            CodeCase("Example", "Use this code to sign in.\n\n482913", "482913"),
            CodeCase("Example", "Sign in at example.com with your code: 482913", "482913"),
            CodeCase("Your Slack security code is 966455", "Finish signing in.", "966455"),
            CodeCase("366492 is your Example code", "Verification code\n\nThanks.", "366492")
        ]
        for item in cases {
            XCTAssertEqual(
                findCode(item.subject, item.body), item.code,
                item.subject
            )
        }
    }

    func testSubjectsThatNameASignInCode() {
        for subject in ["Example OTP", "Your one-time code", "Your sign-in code", "Example verification code"] {
            XCTAssertEqual(
                findCode(subject, "Your code is 482913."), "482913",
                subject
            )
        }
        for body in [
            "We could not complete the verification\nCode: 4001", "The server rejected your new password\nCode: 1326"
        ] {
            XCTAssertNil(findInSignInMail(subject: "Alert", body: body), body)
        }
    }

    func testSignInWordsMustBeNearTheCode() {
        let cases: [(subject: String, body: String?)] = [
            ("Your stay", "The key is in the lockbox. The code is 4829.\n\nLog in to message the host."),
            ("Weekly sync", "Dial-in: (605) 313-5111\nAccess code: 482913\n\nLog in to see the recording."),
            ("Your gift card", "Card number: 6035 7148 2913 7712\nSecurity code: 48291375\n\nSign in to add it."),
            ("Pickup", "482913 is your pickup code.\n\nManage delivery: https://www.example.com/account/settings"),
            ("Pool", "The lifeguard left the key in the box. The code is 4829."),
            ("Weekly", "Footprint report\nYour code is 4829"),
            ("Your account access code is 482913", nil)
        ]
        for item in cases {
            let code = findCode(item.subject, item.body)
            XCTAssertNil(code, "\(item.subject) | \(item.body ?? "")")
        }
        let leaning = findCode("482913 is your Example code", "Your verification code\n\nThanks.")
        XCTAssertEqual(leaning, "482913")
        let above = findCode("Example", "Use this code to sign in to Example\n482913")
        XCTAssertEqual(above, "482913")
    }

    func testSkipsMailThatDoesNotTalkAboutSigningIn() {
        let cases: [(subject: String, body: String?)] = [
            ("Weekly sync", "Dial-in: 1-866-555-0199\nAccess code: 4829137"),
            ("Your gift card", "Card number: 6035 7148 2913 7712\nSecurity code: 48291375"),
            ("Your stay", "The key is in the lockbox. The code is 4829."),
            ("Your stay", "Your check-in code is 482913."),
            ("Thanks", "Here's $10 off your next order. Your code is 482913."),
            ("1234 is your worst choice for a PIN", nil),
            ("Help", "Need help with your code?\n2345 6789")
        ]
        for item in cases {
            let code = findCode(item.subject, item.body)
            XCTAssertNil(code, "\(item.subject) | \(item.body ?? "")")
        }
        XCTAssertEqual(findInSignInMail(subject: "Your stay", body: "Your check-in code is 482913."), "482913")
    }

    /// Without sign-in wording in the code's sentence or a subject that names a
    /// sign-in code, these real layouts get no button: a miss, never a wrong number.
    func testMissesCodesWithoutSignInWordingNearby() {
        let misses: [(subject: String, body: String?)] = [
            ("Example login", "Enter this passcode: 48291375"),
            ("Sign-in attempt [482 913]", "Temporary code: 482 913\nhttps://example.com/2fa-AB-482913"),
            ("482913 is your Instagram code", nil),
            ("Example", "Sign in to Example\nYour code: 482913")
        ]
        for item in misses {
            XCTAssertNil(findCode(item.subject, item.body))
        }
    }

    func testSignInWordsElsewhereInTheMailDoNotCount() {
        let cases: [(subject: String, body: String?)] = [
            ("Your stay", "Log in to message the host.\n\nThe key is in the lockbox. The code is 4829."),
            ("Weekly sync", "Log in to see the recording.\n\nAccess code: 482913\nDial-in: (605) 313-5111"),
            ("Your gift card", "Sign in to add it.\nSecurity code: 48291375\nCard number: 6035 7148 2913 7712"),
            ("Check-in details", "The lockbox is left of the door, the code is 4829. Wifi password: sunny2026."),
            ("Online check-in is open", "Your check-in code is 482913. Log in to manage your booking."),
            ("Ticket #48291: cannot log in", "Customer cannot log in. The code is 4001."),
            ("Alert", "Event: Failed authentication\nCode: 4001"),
            ("Example", "Your verification code is 482913.\n\nIf that fails use this.\nYour code is 771205")
        ]
        for item in cases {
            let code = findCode(item.subject, item.body)
            XCTAssertNil(code, "\(item.subject) | \(item.body ?? "")")
        }
    }

    func testEverydayCodesAndFailedSignInsGetNoCode() {
        let cases: [(subject: String, body: String?)] = [
            ("Your stay", "Hi Sam! The lockbox is by the door, the code is 4829, and the wifi password is sunny2026."),
            ("Door code and wifi password", "The code is 4829."),
            ("Webinar login details and access code", "Dial-in: +1 605 313 5111\nAccess code: 482913"),
            ("Call at 3", "Zoom link is below, the passcode is 482913 if it asks for a password."),
            ("Verify your booking", "Your check-in code is 482913."),
            ("[Sentry] AuthenticationError: invalid password", "AuthenticationError: invalid password\nCode: 4001"),
            ("Password change failed", "The server rejected your new password\nCode: 1326"),
            ("Verification failed", "We could not complete the verification\nCode: 4001"),
            ("Your verification code is 4829…", nil),
            ("Messages", "From 22395: Your verification code is 4829..."),
            ("Your eGift from Sam", "Number: 6035 7148 2913 7712\nSecurity code: 48291375"),
            ("Sign-in code", "Your code is 4829 and 1375"),
            ("Sign-in code", "Text your verification code to\n74658")
        ]
        for item in cases {
            let code = findCode(item.subject, item.body)
            XCTAssertNil(code, "\(item.subject) | \(item.body ?? "")")
        }
        XCTAssertEqual(
            findCode("Reset your password", "Your password reset code is 482913."),
            "482913"
        )
    }

    func testTheFirstLineNamesACodeOnlyForTheSubject() {
        XCTAssertNil(findCode("Hello", "Verification code\nThe code is 4829."))
        XCTAssertEqual(findCode("482913 is your Example code", "Verification code\nThanks."), "482913")
        XCTAssertEqual(findCode("Verification code", "The code is 4829."), "4829")
        for brand in ["Example", "Epic Games"] {
            let text = "Your \(brand) security code is 482913."
            XCTAssertEqual(findCode(text, text), "482913", brand)
        }
        XCTAssertNil(findCode("Hello", "Your new front gate security code is 482913."))
        // A short header above a number is a table header, not an introduction.
        XCTAssertNil(findCode("Hello", "Verification code\n482913\nSign in to Example"))
    }
}
