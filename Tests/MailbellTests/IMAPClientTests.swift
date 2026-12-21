import Foundation
@testable import mailbell
import XCTest

final class IMAPClientTests: XCTestCase {
    func testSelectInboxUsesReadOnlyExamineCommand() async throws {
        let connection = ScriptedIMAPConnection(lines: [
            "* 7 EXISTS",
            "* OK [UIDVALIDITY 101] UIDs valid",
            "* OK [UIDNEXT 202] Predicted next UID",
            "A0001 OK [READ-ONLY] EXAMINE completed"
        ])
        let client = IMAPClient(connection: connection)

        let state = try await client.selectInbox()

        XCTAssertEqual(connection.sentLines, ["A0001 EXAMINE INBOX"])
        XCTAssertEqual(state.exists, 7)
        XCTAssertEqual(state.uidValidity, 101)
        XCTAssertEqual(state.uidNext, 202)
    }

    func testIdlePreservesExistsCount() async throws {
        let connection = ScriptedIMAPConnection(lines: [
            "+ idling",
            "* 14 EXISTS",
            "A0001 OK IDLE completed"
        ])
        let client = IMAPClient(connection: connection)

        let event = try await client.idle(timeout: 60)

        XCTAssertEqual(event, .newMessages(exists: 14))
        XCTAssertEqual(connection.sentLines, ["A0001 IDLE", "DONE\r\n"])
    }

    func testIdleReturnsExpungedSequenceNumber() async throws {
        let connection = ScriptedIMAPConnection(lines: [
            "+ idling",
            "* 5 EXPUNGE",
            "A0001 OK IDLE completed"
        ])
        let client = IMAPClient(connection: connection)

        let event = try await client.idle(timeout: 60)

        XCTAssertEqual(event, .expunged(sequenceNumber: 5))
        XCTAssertEqual(connection.sentLines, ["A0001 IDLE", "DONE\r\n"])
    }

    func testIdleReturnsMailboxChangedOnFlagUpdate() async throws {
        let connection = ScriptedIMAPConnection(lines: [
            "+ idling",
            "* 23 FETCH (FLAGS (\\Seen))",
            "A0001 OK IDLE completed"
        ])
        let client = IMAPClient(connection: connection)

        let event = try await client.idle(timeout: 60)

        XCTAssertEqual(event, .mailboxChanged)
        XCTAssertEqual(connection.sentLines, ["A0001 IDLE", "DONE\r\n"])
    }

    func testUnreadSearchAsksOnlyForCount() async throws {
        let connection = ScriptedIMAPConnection(lines: [
            "* ESEARCH (TAG \"A0001\") UID COUNT 4213",
            "A0001 OK SEARCH completed"
        ])
        let client = IMAPClient(connection: connection)

        let count = try await client.searchUnreadCount()

        XCTAssertEqual(count, 4213)
        XCTAssertEqual(connection.sentLines, ["A0001 UID SEARCH RETURN (COUNT) UNSEEN"])
    }

    func testIdleAcceptsUntaggedResponseBeforeContinuation() async throws {
        let connection = ScriptedIMAPConnection(lines: [
            "* 15 EXISTS",
            "+ idling",
            "A0001 OK IDLE terminated"
        ])
        let client = IMAPClient(connection: connection)

        let event = try await client.idle(timeout: 60)

        XCTAssertEqual(event, .newMessages(exists: 15))
        XCTAssertEqual(connection.sentLines, ["A0001 IDLE", "DONE\r\n"])
    }

    func testIdleFailsOnByeBeforeContinuation() async {
        let client = IMAPClient(connection: ScriptedIMAPConnection(lines: ["* BYE shutting down", "+ idling"]))

        do {
            _ = try await client.idle(timeout: 60)
            XCTFail("Expected idle to fail")
        } catch {
            XCTAssertEqual(error as? IMAPClient.IMAPError, .unexpected("* BYE shutting down"))
        }
    }

    func testIdleTimesOutWhenDoneResponseNeverArrives() async {
        let connection = StallingIMAPConnection(initialLines: ["+ idling"])
        let client = IMAPClient(
            connection: connection,
            commandTimeout: 5,
            doneResponseTimeout: 0.1
        )

        do {
            _ = try await client.idle(timeout: 0.05)
            XCTFail("Expected IDLE to throw timedOut when server ignores DONE")
        } catch let error as IMAPClient.IMAPError {
            XCTAssertEqual(error, .timedOut)
            XCTAssertTrue(connection.wasCancelled)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testConnectTimesOutWhenServerNeverSendsGreeting() async {
        let connection = StallingIMAPConnection(initialLines: [])
        let client = IMAPClient(connection: connection, commandTimeout: 0.1)

        do {
            try await client.connect()
            XCTFail("Expected connect to throw timedOut")
        } catch let error as IMAPClient.IMAPError {
            XCTAssertEqual(error, .timedOut)
            XCTAssertTrue(connection.wasCancelled)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testFetchHeadersParsesAttributesOnTrailingLine() async throws {
        let raw = "From: Alice <alice@example.com>\r\nSubject: Hi\r\nDate: Tue, 02 Jun 2026 12:00:00 +0000\r\n\r\n"
        let block = Data(raw.utf8)
        let connection = ScriptedIMAPConnection(
            lines: [
                "* 1 FETCH (BODY[HEADER.FIELDS (FROM SUBJECT DATE)] {\(block.count)}",
                " UID 99 X-GM-THRID 987654321)",
                "A0001 OK FETCH completed"
            ],
            byteChunks: [block]
        )
        let client = IMAPClient(connection: connection)

        let headers = try await client.fetchHeaders(fromUID: 99)

        XCTAssertEqual(connection.sentLines, [
            "A0001 UID FETCH 99:* (UID X-GM-THRID INTERNALDATE "
                + "BODY.PEEK[HEADER.FIELDS (FROM SUBJECT DATE AUTHENTICATION-RESULTS DKIM-SIGNATURE)])"
        ])
        XCTAssertEqual(headers.count, 1)
        XCTAssertEqual(headers.first?.uid, 99)
        XCTAssertEqual(headers.first?.gmThreadId, "987654321")
        XCTAssertEqual(headers.first?.subject, "Hi")
    }

    func testFetchHeadersRequestsMIMEHeadersOnlyWhenRequested() async throws {
        let connection = ScriptedIMAPConnection(lines: ["A0001 OK FETCH completed"])
        let client = IMAPClient(connection: connection)

        _ = try await client.fetchHeaders(fromUID: 99, includeMIMEHeaders: true)

        XCTAssertEqual(connection.sentLines, [
            "A0001 UID FETCH 99:* (UID X-GM-THRID INTERNALDATE "
                + "BODY.PEEK[HEADER.FIELDS (FROM SUBJECT DATE AUTHENTICATION-RESULTS DKIM-SIGNATURE "
                + "CONTENT-TYPE MIME-VERSION CONTENT-TRANSFER-ENCODING)])"
        ])
    }

    func testUIDSequenceCompressesAndBatches() {
        XCTAssertEqual(IMAPUIDSequence.uidSequenceSet(for: [12, 10, 11, 7, 7, 3, 0, -2]), "3,7,10:12")
        XCTAssertEqual(IMAPUIDSequence.uidSequenceSet(for: [0, -1]), "")

        let batches = IMAPUIDSequence.uidFetchBatches(for: Array(1 ... 105))
        XCTAssertEqual(batches.count, 2)
        XCTAssertEqual(batches[0].count, 100)
        XCTAssertEqual(batches[1].count, 5)
    }

    func testFetchHeadersResetsInactivityDeadlineOnProgress() async throws {
        let raw = "From: Alice <alice@example.com>\r\nSubject: Slow\r\nDate: Tue, 02 Jun 2026 12:00:00 +0000\r\n\r\n"
        let block = Data(raw.utf8)
        let lines = (1 ... 3).flatMap { index in
            [
                "* \(index) FETCH (UID \(index) X-GM-THRID 100 "
                    + "BODY[HEADER.FIELDS (FROM SUBJECT DATE)] {\(block.count)}",
                ")"
            ]
        } + ["A0001 OK FETCH completed"]
        // Total duration ~9 * 0.05s = 0.45s > commandTimeout (0.15s), but each read progresses within 0.05s.
        let connection = SlowProgressIMAPConnection(
            lines: lines,
            byteChunks: [block, block, block],
            delayPerRead: 0.05
        )
        let client = IMAPClient(connection: connection, commandTimeout: 0.15)

        let headers = try await client.fetchHeaders(fromUID: 1)

        XCTAssertEqual(headers.map(\.uid), [1, 2, 3])
    }
}

final class SlowProgressIMAPConnection: IMAPClientTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String]
    private var byteChunks: [Data]
    private let delayPerRead: TimeInterval

    init(lines: [String], byteChunks: [Data], delayPerRead: TimeInterval) {
        self.lines = lines
        self.byteChunks = byteChunks
        self.delayPerRead = delayPerRead
    }

    func connect() async throws {}
    func cancel() {}
    func send(_: String) async throws {}
    func sendRaw(_: String) async throws {}

    func readLine() async throws -> String {
        try await Task.sleep(nanoseconds: UInt64(delayPerRead * 1_000_000_000))
        return try lock.withLock {
            guard !lines.isEmpty else { throw IMAPConnection.ConnectionError.closed }
            return lines.removeFirst()
        }
    }

    func readBytes(_: Int) async throws -> Data {
        try await Task.sleep(nanoseconds: UInt64(delayPerRead * 1_000_000_000))
        return lock.withLock {
            guard !byteChunks.isEmpty else { return Data() }
            return byteChunks.removeFirst()
        }
    }
}

final class ScriptedIMAPConnection: IMAPClientTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String]
    private var byteChunks: [Data]
    private var _sentLines: [String] = []

    var sentLines: [String] {
        lock.lock()
        defer { lock.unlock() }
        return _sentLines
    }

    init(lines: [String], byteChunks: [Data] = []) {
        self.lines = lines
        self.byteChunks = byteChunks
    }

    func connect() async throws {}
    func cancel() {}

    func send(_ line: String) async throws {
        lock.withLock { _sentLines.append(line) }
    }

    func sendRaw(_ text: String) async throws {
        lock.withLock { _sentLines.append(text) }
    }

    func readLine() async throws -> String {
        try lock.withLock {
            guard !lines.isEmpty else {
                throw IMAPConnection.ConnectionError.closed
            }
            return lines.removeFirst()
        }
    }

    func readBytes(_: Int) async throws -> Data {
        lock.withLock {
            guard !byteChunks.isEmpty else { return Data() }
            return byteChunks.removeFirst()
        }
    }
}

/// Yields `initialLines` and then stalls `readLine()` until `cancel()` fires.
final class StallingIMAPConnection: IMAPClientTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String]
    private var pendingRead: CheckedContinuation<String, Error>?
    private var cancelled = false

    var wasCancelled: Bool {
        lock.withLock { cancelled }
    }

    init(initialLines: [String]) {
        lines = initialLines
    }

    func connect() async throws {}

    func cancel() {
        let cont: CheckedContinuation<String, Error>? = lock.withLock {
            cancelled = true
            let pending = pendingRead
            pendingRead = nil
            return pending
        }
        cont?.resume(throwing: IMAPConnection.ConnectionError.closed)
    }

    func send(_: String) async throws {}
    func sendRaw(_: String) async throws {}

    func readLine() async throws -> String {
        if let immediate = try nextLineOrCancel() {
            return immediate
        }

        return try await withCheckedThrowingContinuation { cont in
            let shouldFailImmediately: Bool = lock.withLock {
                if cancelled {
                    return true
                }
                pendingRead = cont
                return false
            }
            if shouldFailImmediately {
                cont.resume(throwing: IMAPConnection.ConnectionError.closed)
            }
        }
    }

    private func nextLineOrCancel() throws -> String? {
        try lock.withLock {
            if !lines.isEmpty {
                return lines.removeFirst()
            }
            if cancelled {
                throw IMAPConnection.ConnectionError.closed
            }
            return nil
        }
    }

    func readBytes(_: Int) async throws -> Data {
        Data()
    }
}
