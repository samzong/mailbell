@testable import mailbell
import XCTest

final class IMAPParserTests: XCTestCase {
    func testParsesUntaggedCount() {
        XCTAssertEqual(IMAPParser.parseUntagged("* 12 EXISTS", suffix: "EXISTS"), 12)
        XCTAssertEqual(IMAPParser.parseUntagged("* 3 RECENT", suffix: "RECENT"), 3)
        XCTAssertNil(IMAPParser.parseUntagged("A0001 OK", suffix: "EXISTS"))
    }

    func testParsesBracketValues() {
        XCTAssertEqual(IMAPParser.parseBracket("* OK [UIDVALIDITY 12345] UIDs valid", key: "UIDVALIDITY"), 12345)
        XCTAssertEqual(IMAPParser.parseBracket("* OK [UIDNEXT 67890] Predicted next UID", key: "UIDNEXT"), 67890)
        XCTAssertNil(IMAPParser.parseBracket("* OK [PERMANENTFLAGS (\\Seen)]", key: "UIDVALIDITY"))
    }

    func testParsesHeaderFields() {
        let raw = "From: Sender <sender@example.com>\r\n"
            + "Subject: Hello\r\n"
            + "\tWorld\r\n"
            + "Date: Tue, 02 Jun 2026 12:00:00 +0000\r\n\r\n"
        let fields = IMAPParser.parseHeaderFields(raw)

        XCTAssertEqual(fields["from"], ["Sender <sender@example.com>"])
        XCTAssertEqual(fields["subject"], ["Hello World"])
        XCTAssertEqual(fields["date"], ["Tue, 02 Jun 2026 12:00:00 +0000"])
    }

    func testBareCRAndCRCRLFSplitHeaderFields() {
        let bareCR = "Subject: First\rSubject: Second\r\n\r\n"
        XCTAssertEqual(IMAPParser.parseHeaderFields(bareCR)["subject"], ["First", "Second"])

        let crcrlf = "Subject: First\r\r\nSubject: Second\r\n\r\n"
        XCTAssertEqual(IMAPParser.parseHeaderFields(crcrlf)["subject"], ["First", "Second"])
    }

    func testWhitespaceBeforeColonDoesNotChangeDisplayedSender() {
        let raw = "From: Alice <alice@example.com>\r\n"
            + "From : Spoof <spoof@example.com>\r\n"
            + "Subject: Hello\r\n\r\n"
        let block = Data(raw.utf8)

        let header = IMAPParser.parseFetch(
            firstLine: "* 1 FETCH (UID 7 BODY[HEADER.FIELDS (FROM SUBJECT)] {\(block.count)}",
            headerBlock: block
        )

        XCTAssertEqual(header?.from, "Alice <alice@example.com>")
        XCTAssertEqual(header?.senderAddress, "alice@example.com")
    }

    func testParsesFetchHeader() {
        let raw = "From: =?UTF-8?B?SmFuZQ==?=\r\n"
            + "Subject: =?UTF-8?Q?Hello_World=21?=\r\n"
            + "Date: Tue, 02 Jun 2026 12:00:00 +0000\r\n\r\n"
        let block = Data(raw.utf8)

        let header = IMAPParser.parseFetch(
            firstLine: "* 23 FETCH (UID 456 X-GM-THRID 123456789 BODY[HEADER.FIELDS (FROM SUBJECT DATE)] {118}",
            headerBlock: block
        )

        XCTAssertEqual(header?.uid, 456)
        XCTAssertEqual(header?.from, "Jane")
        XCTAssertEqual(header?.subject, "Hello World!")
        XCTAssertEqual(header?.date, "Tue, 02 Jun 2026 12:00:00 +0000")
        XCTAssertEqual(header?.gmThreadId, "123456789")
    }

    func testFetchWithoutLiteralIsIgnored() {
        let header = IMAPParser.parseFetch(
            firstLine: "* 23 FETCH (UID 456 X-GM-THRID 123456789)",
            headerBlock: Data()
        )

        XCTAssertNil(header)
    }

    func testParsesExpungeAndSearchUIDs() {
        XCTAssertEqual(IMAPParser.parseExpunge("* 7 EXPUNGE"), 7)
        XCTAssertNil(IMAPParser.parseExpunge("* 7 EXISTS"))
        XCTAssertEqual(IMAPParser.parseSearchUIDs("* SEARCH 12 15 42"), [12, 15, 42])
        XCTAssertEqual(IMAPParser.parseSearchUIDs("* SEARCH"), [])
        XCTAssertNil(IMAPParser.parseSearchUIDs("A0001 OK SEARCH completed"))
    }

    func testParsesFetchAttributesOnTrailingLine() {
        let raw = "From: Bob <bob@example.com>\r\nSubject: Trailing\r\nDate: Tue, 02 Jun 2026 12:00:00 +0000\r\n\r\n"
        let header = IMAPParser.parseFetch(
            firstLine: "* 4 FETCH (BODY[HEADER.FIELDS (FROM SUBJECT DATE)] {\(raw.utf8.count)}",
            trailingLine: " UID 777 X-GM-THRID 999888)",
            headerBlock: Data(raw.utf8)
        )

        XCTAssertEqual(header?.uid, 777)
        XCTAssertEqual(header?.gmThreadId, "999888")
        XCTAssertEqual(header?.subject, "Trailing")
    }

    func testNonUTF8HeaderBytesKeepSenderAndSubject() {
        var block = Data("From: Jos".utf8)
        block.append(0xE9)
        block.append(Data(" <jose@example.com>\r\nSubject: Café 42\r\n\r\n".utf8))
        let header = IMAPParser.parseFetch(
            firstLine: "* 1 FETCH (UID 7 BODY[HEADER.FIELDS (FROM SUBJECT DATE)] {\(block.count)}",
            headerBlock: block
        )

        XCTAssertEqual(header?.subject, "Café 42")
        XCTAssertEqual(header?.from, "Jos\u{FFFD} <jose@example.com>")
    }

    func testTruncatedUTF8KeepsTheRestOfTheLine() {
        var block = Data("Subject: ☕ café".utf8)
        block.append(contentsOf: [0xE2, 0x98])
        block.append(Data("\r\n\r\n".utf8))
        let header = IMAPParser.parseFetch(
            firstLine: "* 1 FETCH (UID 7 BODY[HEADER.FIELDS (FROM SUBJECT DATE)] {\(block.count)}",
            headerBlock: block
        )

        XCTAssertEqual(header?.subject, "☕ café\u{FFFD}")
    }
}
