@testable import mailbell
import XCTest

/// Mail that could give a wrong or partial number. Every case must stay without a code.
final class VerificationCodeWrongNumberTests: XCTestCase {
    func testSecondNumbersLinksAndOtherKindsOfCodeGetNoCode() {
        let cases: [(subject: String, body: String?)] = [
            ("Code", "Your sign-in code: 4829  1375"),
            ("Code", "Your code is 4829 - 1375"),
            ("Code", "Your code is 4829\u{2009}1375"),
            ("Code", "Your code is 4829\t1375"),
            ("Code", "Your code is 48291  37"),
            ("Sign in", "Enter 482913 to sign in, or open this link:\nhttps://example.com/auth?code=771205"),
            ("News", "Unsubscribe: https://news.example.com/unsubscribe?u=771&code=4829137"),
            ("Confirm", "https://example.com/confirm?code=48291375"),
            ("Login", "Here is the code you need to login:\n\nXK4P9\n\nOr use backup code 48291375."),
            ("Login", "Your login code: XKPQRT\n\nOr use backup code 48291375."),
            ("Device", "Your device code: A4B2C9D8E\n\nSupport PIN: 4829"),
            ("Device", "Your device code is 4829 XKQP"),
            ("Sign in", "Enter your one-time passcode\n1455 Market Street\nSan Francisco, CA 94103"),
            ("Welcome", "Girls Who Code\n1250 Broadway, 17th Floor"),
            ("Order", "Order number\n482913\nUse code THANKS for your next order."),
            ("Help", "Support\n2345 6789\nHave your PIN ready."),
            ("Invoice", "Invoice number\n48291375\nCustomer code\nACME"),
            ("Stats", "Lines of code\n48291"),
            ("Ticket", "Booking\n48291375\nScan the code at the gate"),
            ("Address", "PIN: 560038"),
            ("Address", "Mumbai, Pin - 400093"),
            ("Address", "Pune PIN 411001"),
            ("Receipt", "Auth code: 048291"),
            ("Receipt", "Approval code: 482913"),
            ("Use code 5050 for 50% off today", nil),
            ("Sale", "Discount: 10%\nCode: 4829"),
            ("News", "Use code 4829 for 10% off\nOur December news"),
            ("Trip", "Your confirmation code is 48291375"),
            ("Claim", "CPT code 99213"),
            ("Build", "status=failed code=50001"),
            ("Build", "The job exited with code 1001"),
            ("Build 48291 is the first with code signing enabled.", nil),
            ("Code", "Your code was sent to: **7651"),
            ("Code", "Your code is **4821"),
            ("Login", "Your login code: XK4P9\n\nBackup code: 48291375"),
            ("Login", "Your code is:\n\nXK4P9\n\nBackup code: 48291375"),
            ("Help", "Call 555 0199 for your code\n4829"),
            ("Step", "Code 2 is 482913"),
            ("Code", "Your code expires soon\n482913")
        ]
        for item in cases {
            let code = findInSignInMail(subject: item.subject, body: item.body)
            XCTAssertNil(code, "\(item.subject) | \(item.body ?? "")")
        }
    }

    func testSplitCodesYearsAndLabelsFromTheLineAboveGetNoCode() {
        let cases: [(subject: String, body: String?)] = [
            ("Code", "Your code is  482913  10 min"),
            ("Code", "Your verification code is 4829 1600 Main Street, Springfield"),
            ("Code", "Enter this code to sign in\n4829\n1375"),
            ("Code", "Your backup code\n482913\n771205"),
            ("2026 is the year of no-code", nil),
            ("2024 is the year of low code", nil),
            ("Learn to code: 2026 roadmap", nil),
            ("Cursor vs Claude Code: 2026 comparison", nil),
            ("The code is 10000 lines long - how to refactor?", nil),
            ("Ticket 482913 is the reference for your code.", nil),
            ("Call", "Please mention your confirmation\ncode: 48291375 when you call."),
            ("Order", "Please quote your order\ncode: 482913"),
            ("Order", "Order\ncode:\n482913"),
            ("Parcel", "Your tracking\ncode\n48291375"),
            ("Re: 482913 is your Example code", "Thanks, got it."),
            ("Fwd: Your code", "Your code is 482913"),
            ("Address", "City\nMumbai\nPIN\n400093"),
            ("Code", "Your code is 4829 · 1375"),
            ("Code", "Your code is 4829 / 1375"),
            ("Code", "Your code is 4829 | 1375"),
            ("Code", "Your code is 4829 \u{2010} 1375"),
            ("Code", "Your code is 4829 \u{2012} 1375"),
            ("Code", "Your code is 4829 (1375)"),
            ("Code", "Your code is 4829|1375"),
            ("Code", "Your code is 4829;1375"),
            ("Code", "Your code is 4829)1375"),
            ("Code", "Your code is 4829…1375"),
            ("Code", "Your code is 482913 · 771205"),
            ("Bank", "Chargeback reason code: 4853"),
            ("Bank", "Merchant category code: 5812"),
            ("Bank", "Failure code: 1001"),
            ("Bank", "Error\nCode: 1045\nMessage: Failed"),
            ("Bank", "BSB code: 062-000"),
            ("Ship", "HS code: 85171300"),
            ("Shop", "Free shipping today. Use code: 4829 at checkout"),
            ("Shop", "Half price with code: 5050"),
            ("Code", "We sent a code to the phone number ending in\n4821"),
            ("Code", "Your previous code was 771205 and has expired."),
            ("Code", "Code: 482913 PIN: 7712"),
            ("Code", "XK4P9 is your Example code.\n\nAccount PIN: 4829"),
            ("Code", "Your code is XK4 P9Q\n\nAccount PIN: 4829"),
            ("Code", "Your code is “XK4P9”\n\nAccount PIN: 4829"),
            ("Code", "Your code is 4829 137")
        ]
        for item in cases {
            let code = findInSignInMail(subject: item.subject, body: item.body)
            XCTAssertNil(code, "\(item.subject) | \(item.body ?? "")")
        }
    }

    func testReferenceCodesErrorCodesAndTablesGetNoCode() {
        let cases: [(subject: String, body: String?)] = [
            ("Code", "Use 482913 to verify your account.\n\nMember code: 771205"),
            ("Code", "Your OTP for transaction of INR 4,829.00 is 482913. Ref code: 771205"),
            ("Code", "Your verification code for Example is 482913.\nClient code: 1000"),
            ("Meeting", "Meeting ID: 824 1234 5678\nPasscode: 482913"),
            ("Bill", "Biller Code: 48291"),
            ("Job", "Job nightly-backup failed (code: 1603)"),
            ("Deploy failed (code: 1603)", nil),
            ("Error", "Error: Request failed\nCode: 4001"),
            ("Tencent Holdings Ltd (Stock Code: 0700) – Announcement", nil),
            ("Sale", "Save 25% sitewide.\nCode: 4829"),
            ("Card", "Gift card PIN: 4829"),
            ("Your order", "Code: 482913"),
            ("Code", "Your sign-in code is 4829\n1375. It expires in 10 minutes."),
            ("Code", "Your verification code is 4829-\n1375"),
            ("Code", "4829\n1375 is your Example code"),
            ("Code", "Enter this code to sign in\n4829\n-\n1375"),
            ("Licence", "Order #\nProduct\nActivation code\n482913\nExample Pro\nXXXX-YYYY-ZZZZ"),
            ("Ticket", "Ticket\nEvent\nEntry code\n48291375\nConcert\nQX7-PL2"),
            ("Invoice", "Use the code below to pay invoice\n482913\nfor Example Ltd."),
            ("PIN", "560038 is your PIN"),
            ("Order", "Order 482913 is your first using this code."),
            ("RE[2]: Your code is 482913", nil),
            ("[EXT] Re: Your code is 482913", nil),
            ("Fwd : Your code is 482913", nil),
            ("Antw: Your code is 482913", nil),
            ("Code", "Your code is:\nXK4 P9Q\n\nAccount PIN: 4829"),
            ("Code", "Your code is:\nXK4 P9Q\n\nYour PIN: 4829"),
            ("Code", "Keep your account secure.\nCode: 482913"),
            ("Code", "Your code is 2026 2027"),
            ("Code", "Your code is 482913%")
        ]
        for item in cases {
            let code = findInSignInMail(subject: item.subject, body: item.body)
            XCTAssertNil(code, "\(item.subject) | \(item.body ?? "")")
        }
    }

    func testNumbersBelowTheCodeAndLongIntroductionsGetNoCode() {
        let table = "Request\nDevice\nVerification code\n77120534\nChrome on Mac\n482913"
        XCTAssertNil(findCode("Sign in", table, html: true))
        let cases = [
            table,
            "Sync failed: unable to sign in\nCode: 4001",
            "Need help with your code?\n2345 6789",
            "Your verification code is 482 913\n750. It expires soon.",
            "Your code is 4829 1375\n2222",
            "Enter this code to sign in\n482913\n771205",
            "Your verification code is 482913.\n\nBackup codes\n4829\n1375",
            "Enter your PIN below\n560038",
            "482913 is your one two three four five six code",
            "Enter this code to sign in to your account on any of your many devices\n482913"
        ]
        for body in cases {
            XCTAssertNil(findInSignInMail(subject: "Sign in", body: body), body)
        }
        let wrapped = "Enter your\ncode below to sign in\n482913"
        XCTAssertEqual(findInSignInMail(subject: "Sign in", body: wrapped), "482913")
        XCTAssertEqual(findInSignInMail(subject: "Sign in", body: "Your code:\n\n482913"), "482913")
    }

    func testOffersFailedSignInsAndUndecodedSubjectsGetNoCode() {
        let cases: [(subject: String, body: String?)] = [
            ("Deal", "Here's $10 off your next order. Your code is 482913. Sign in to use it."),
            ("Deal", "Save 20% this weekend. Sign in and use your code: 482913"),
            ("App", "We could not log you in. Code: 4001\nPlease update your password."),
            ("App", "Unable to sign in. Code: 4001"),
            ("App", "Mail sync failed: unable to sign in (code: 4001). Update your password in Settings."),
            ("Alert: authentication", "Event: Login\nCode: 4001\nMessage: Invalid credentials"),
            ("Your verification code is 4829 =?UTF-8?Q?13_don=E2=80?= =?UTF-8?Q?=99t_share_it?=", nil),
            ("Sign in: your code is XK4P9", "Your verification code is 482913")
        ]
        for item in cases {
            let code = findCode(item.subject, item.body)
            XCTAssertNil(code, "\(item.subject) | \(item.body ?? "")")
        }
        for body in ["Your PIN is 560038", "Your code is 482913 XKQP"] {
            XCTAssertNil(findInSignInMail(subject: "Code", body: body), body)
        }
    }
}
