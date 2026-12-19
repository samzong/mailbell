import XCTest
@testable import mailbell

final class MIMEHeaderDecoderTests: XCTestCase {
    func testDecodesBase64EncodedWord() {
        XCTAssertEqual(MIMEHeaderDecoder.decode("=?UTF-8?B?SGVsbG8=?="), "Hello")
    }

    func testDecodesQuotedPrintableEncodedWord() {
        XCTAssertEqual(MIMEHeaderDecoder.decode("=?UTF-8?Q?Hello_World=21?="), "Hello World!")
    }

    func testLeavesPlainTextUnchanged() {
        XCTAssertEqual(MIMEHeaderDecoder.decode("Plain subject"), "Plain subject")
    }

    func testDecodesQuotedPrintableWordStartingWithEscapedByte() {
        XCTAssertEqual(MIMEHeaderDecoder.decode("=?UTF-8?Q?=C3=89t=C3=A9?="), "Été")
        XCTAssertEqual(MIMEHeaderDecoder.decode("=?utf-8?Q?=F0=9F=8E=89_Big_Sale?="), "🎉 Big Sale")
    }

    func testDropsWhitespaceOnlyBetweenAdjacentEncodedWords() {
        XCTAssertEqual(MIMEHeaderDecoder.decode("=?UTF-8?B?5L2g5aW9?= =?UTF-8?B?5LiW55WM?="), "你好世界")
        XCTAssertEqual(MIMEHeaderDecoder.decode("Re: =?UTF-8?Q?Caf=C3=A9?= menu"), "Re: Café menu")
    }

    func testDecodesOtherCharsets() {
        XCTAssertEqual(MIMEHeaderDecoder.decode("=?windows-1252?Q?Caf=E9?="), "Café")
        XCTAssertEqual(MIMEHeaderDecoder.decode("=?ISO-8859-15?Q?10_=A4?="), "10 €")
        XCTAssertEqual(MIMEHeaderDecoder.decode("=?GB2312?B?xOO6ww==?="), "你好")
        XCTAssertEqual(MIMEHeaderDecoder.decode("=?ISO-2022-JP?B?GyRCJDMkcyRLJEEkTxsoQg==?="), "こんにちは")
    }

    func testReadsUnknownCharsetAsUTF8() {
        XCTAssertEqual(MIMEHeaderDecoder.decode("=?unknown-8bit?B?w4l0w6k=?="), "Été")
        XCTAssertEqual(MIMEHeaderDecoder.decode("=?unknown-8bit?Q?Caf=E9?="), "=?unknown-8bit?Q?Caf=E9?=")
    }

    func testIgnoresLanguageSuffixInCharset() {
        XCTAssertEqual(MIMEHeaderDecoder.decode("=?ISO-8859-1*en?Q?Caf=E9?="), "Café")
        XCTAssertEqual(MIMEHeaderDecoder.decode("=?GB2312*zh?B?xOO6ww==?="), "你好")
    }

    func testKeepsWhitespaceBeforeWordItCannotDecode() {
        XCTAssertEqual(
            MIMEHeaderDecoder.decode("=?UTF-8?B?SGVsbG8=?= =?X-UNKNOWN?Z?abc?="),
            "Hello =?X-UNKNOWN?Z?abc?="
        )
    }

    func testLiteralMarkerDoesNotHideLaterEncodedWord() {
        XCTAssertEqual(
            MIMEHeaderDecoder.decode("Really=? Yes?= =?UTF-8?B?SGVsbG8=?="),
            "Really=? Yes?= Hello"
        )
    }

    func testUnterminatedEncodedWordsDecodeInLinearTime() {
        let subject = String(repeating: "=?x", count: 16_000)
        let start = Date()
        XCTAssertEqual(MIMEHeaderDecoder.decode(subject), subject)
        XCTAssertLessThan(Date().timeIntervalSince(start), 1)
    }
}
