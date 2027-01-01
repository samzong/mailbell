@testable import mailbell
import XCTest

final class VerificationCodeSubjectTests: XCTestCase {
    func testUnrelatedSubjectNumberIsNeverTheCode() {
        let subjects = [
            "Your Office 2024 security code", "Your security code for account ending 4829",
            "Flight 4829 is your connection to JFK", "Your Windows 2025 sign-in code", "Login code requested at 1430",
            "Your Amex card 1005 one-time passcode", "Your verification code request #771205",
            "Room 4821 is your room for Friday", "2026 security code changes", "Your code review 4829 is ready"
        ]
        for subject in subjects {
            XCTAssertNil(VerificationCode.extract(subject: subject), subject)
            XCTAssertNil(VerificationCode.extract(subject: subject, body: "Open the Example app to continue."), subject)
        }
        for subject in ["Your security code for account ending 4829", "Your Windows 2025 sign-in code"] {
            let code = VerificationCode.extract(subject: subject, body: "Your security code is 482913.")
            XCTAssertEqual(code, "482913", subject)
        }
    }

    func testPartOfAJoinedSubjectCodeIsNeverTheCode() {
        let subjects = [
            "4829-AB3F is your Example code", "WDJB-4829 is your Example code", "Your code is WDJB-4829",
            "Your verification code: 4829-AB3F", "Your verification code: WDJB–4829"
        ]
        for subject in subjects {
            XCTAssertNil(VerificationCode.extract(subject: subject), subject)
        }
        XCTAssertEqual(VerificationCode.extract(subject: "Your verification code: 482913-Example"), "482913")
    }

    func testSubjectNumberNextToCodeWordingIsTheCode() {
        let subjects = [
            ("482913 is your Example verification code", "482913"), ("G-482913 is your Example code", "482913"),
            ("Example: 482913 is your login code", "482913"), ("482913 – your Example code", "482913"),
            ("Your Example code is 4829", "4829"), ("Your verification code: 482 913", "482913"),
            ("[Example] Sign-in code: A4K9P2", "A4K9P2"), ("Your Office 2024 security code is 482913", "482913"),
            ("Tu código de verificación es 482913", "482913"), ("Код подтверждения: 482913", "482913"),
            ("您的验证码是482913", "482913"), ("【Example】認証コード：482913", "482913")
        ]
        for (subject, code) in subjects {
            XCTAssertEqual(VerificationCode.extract(subject: subject), code, subject)
        }
    }
}
