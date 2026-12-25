@testable import mailbell
import XCTest

/// Subjects that never give a code, and how much of a subject is read.
final class VerificationCodeSubjectTests: XCTestCase {
    func testRepliesAndForwardsGetNoCode() {
        for prefix in ["Re: ", "RE[2]: ", "[EXT] Fwd : ", "Antw: ", "AW: "] {
            let subject = prefix + "Your sign-in code is 482913"
            XCTAssertNil(findCode(subject, nil), prefix)
        }
        XCTAssertEqual(
            findCode("Your sign-in code is 482913", nil), "482913"
        )
    }

    func testTaggedRepliesAndAutomaticRepliesGetNoCode() {
        let prefixes = [
            "EXTERNAL: Re:", "(External) Fwd:", "*EXT* Re:", "Re(2):", "RES:", "ENC:", "VS:", "Automatic reply:",
            "R:", "I:", "Fwd.:", "[Fwd:", "Doorst:", "**EXTERNAL** Re:", "EXTERNAL - Re:", "External Email: Re:",
            "<EXTERNAL> Re:", "EXT | Re:", "Example Support - Re:", "FW -", "Fwd", "Out of Office:", "Undeliverable:",
            "Auto:", "Read:", "\u{8EE2}\u{9001}:", "\u{FF32}\u{FF25}:"
        ]
        for kept in ["Your code: 482913 is your verification code", "Re-verify: your verification code is 482913"] {
            XCTAssertFalse(VerificationCode.isReplyOrForward(kept), kept)
        }
        for prefix in prefixes {
            let tagged = "\(prefix) Your verification code is 482913"
            XCTAssertNil(findCode(tagged, nil), tagged)
        }
    }

    func testReadsOnlyTheStartOfAVeryLongSubject() {
        let filler = String(repeating: "x ", count: VerificationCode.subjectLimit)
        let late = filler + "Your code is 482913." + String(repeating: " Thanks.", count: 20)
        XCTAssertNil(findCode(late, "Your sign-in code is below."))
        let cut = String(repeating: "x", count: VerificationCode.subjectLimit - 18) + " Your code is 4829" + "13"
        XCTAssertNil(findCode(cut, "Your sign-in code is below."))
        XCTAssertEqual(
            findCode("Your login code is 482913. " + filler, nil),
            "482913"
        )
    }
}
