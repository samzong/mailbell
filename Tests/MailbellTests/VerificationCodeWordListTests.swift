@testable import mailbell
import XCTest

/// Each word list and code-only text rule decides a case here, with a few words
/// of each list. Every refusal has a twin that differs only in the word under
/// test and keeps its code.
final class VerificationCodeWordListTests: XCTestCase {
    func testAWordThatNamesAnotherKindOfCodeGivesNoCode() {
        XCTAssertEqual(findInSignInMail(subject: "Hello", body: "482913 is your Example code"), "482913")
        XCTAssertEqual(findInSignInMail(subject: "Hello", body: "482913 is your code"), "482913")
        for word in ["tracking", "order", "booking", "gift", "referral", "approval", "confirmation", "support"] {
            let body = "482913 is your \(word) code"
            XCTAssertNil(findInSignInMail(subject: "Hello", body: body), body)
        }
    }

    func testWordsThatMayFollowALabelledCode() {
        for tail in [
            "and expires soon", "which expires soon", "valid for 10 minutes", "to finish signing in",
            "if you asked for it", "please do not share it", "use it now", "never share it"
        ] {
            let body = "Your verification code is 482913 \(tail)."
            XCTAssertEqual(findCode("Example", body), "482913", body)
        }
        for tail in ["lines long", "people signed in", "points"] {
            let body = "Your verification code is 482913 \(tail)."
            XCTAssertNil(findCode("Example", body), body)
        }
    }

    func testOffersGiveNoCode() {
        let code = "Your verification code is 482913."
        XCTAssertEqual(findCode("Example", "Thanks for joining. " + code), "482913")
        for offer in [
            "Get a discount today.", "Your coupon is ready.", "New promo inside.", "A voucher for you.",
            "Finish at checkout.", "Earn cashback.", "Free shipping today.", "Half price this week.",
            "Save 20% now.", "Take $10 off.", "Now 20% off."
        ] {
            XCTAssertNil(findCode("Example", offer + " " + code), offer)
        }
        XCTAssertEqual(findCode("Example", "You are 20% offline. " + code), "482913")
    }

    func testSubjectsThatNameAnOTP() {
        for subject in ["OTP for login", "Enter OTP", "SMS OTP", "New OTP", "OTP verification", "Your OTP: 771205"] {
            let expected = subject.contains("771205") ? nil : "482913"
            XCTAssertEqual(findCode(subject, "Your code is 482913."), expected, subject)
        }
        for subject in ["OTP-Bank statement", "Weekly OTP report"] {
            XCTAssertNil(findCode(subject, "Your code is 482913."), subject)
        }
    }

    func testALetterCodeHidesEveryNumber() {
        let code = "\n\nYour verification code is 482913."
        XCTAssertEqual(findCode("Example", "Welcome back." + code), "482913")
        for letters in [
            "XK4P9 is your Example code.", "Your login code: XKPQRT", "Your code is:\nXK4 P9Q", "XK4P9Q",
            "Your code is \u{201C}XK4P9\u{201D}"
        ] {
            XCTAssertNil(findCode("Example", letters + code), letters)
        }
    }

    func testKeptLineBreaksInHTMLSplitACode() throws {
        let joined = "<div>Your verification code is 4829\n1375</div>"
        XCTAssertEqual(findCode(subject: "Example", in: try codePreview(joined, html: true)), "48291375")
        for kept in [
            "<pre>Your verification code is 4829\n1375</pre>",
            "<div style=\"white-space: pre-line\">Your verification code is 4829\n1375</div>",
            "<div style=\"white-space:pre\">Your verification code is 4829\n1375</div>"
        ] {
            XCTAssertNil(findCode(subject: "Example", in: try codePreview(kept, html: true)), kept)
        }
    }

    func testAttributionLinesStartQuotedMail() throws {
        let code = "\n\nYour verification code is 482913."
        let own = "Please confirm your address (sam@example.com) with the code below:" + code
        XCTAssertEqual(findCode(subject: "Example", in: try codePreview(own, html: false)), "482913")
        for attribution in [
            "Sam (sam@example.com) schrieb:", "Sam from Example wrote:", "Sam <sam@example.com> wrote:"
        ] {
            let preview = try codePreview("Thanks!\n\n" + attribution + code, html: false)
            XCTAssertNil(findCode(subject: "Example", in: preview), attribution)
        }
    }

    func testForwardMarkAtTheEndOfASubject() {
        XCTAssertEqual(findCode("Your sign-in code is 482913", nil), "482913")
        XCTAssertNil(findCode("Your sign-in code is 482913 (fwd)", nil))
        XCTAssertNil(findCode("\u{200B}Re: Your sign-in code is 482913", nil))
    }

    func testAWordInCapitalsIsNotALetterCode() {
        for body in [
            "HERE IS YOUR VERIFICATION CODE: 482913", "THIS IS YOUR VERIFICATION CODE\n\n482913",
            "Your verification code is 482913. Your code is ONLY valid for 10 minutes."
        ] {
            XCTAssertEqual(findCode("Example", body), "482913", body)
        }
        XCTAssertEqual(findCode("YOUR VERIFICATION CODE IS READY", "Your verification code is 482913."), "482913")
        XCTAssertNil(findCode("Example", "Your code is XKPQRT.\n\nYour verification code is 482913."))
    }

    func testFailureWordingIsNotEveryProblem() {
        let reset = "Forgot your password? No problem, your password reset code is 482913."
        XCTAssertEqual(findCode("Example", reset), "482913")
        XCTAssertNil(findCode("Example", "There was a problem signing in, the verification code is 4001."))
        let next = "Your verification code is 482913. 2-step verification keeps your account safe."
        XCTAssertEqual(findCode("Example", next), "482913")
        XCTAssertNil(findCode("Example", "Your verification code is 4829. 1375 is the rest."))
    }
}
