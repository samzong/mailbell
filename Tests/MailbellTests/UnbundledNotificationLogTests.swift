import Foundation
@testable import mailbell
import OSLog
import XCTest

@MainActor
final class UnbundledNotificationLogTests: XCTestCase {
    func testUnbundledNotificationLogsNoMailDetails() async throws {
        let account = MailAccount(providerID: .gmail, email: "log-probe-account@example.com")
        var header = MessageHeader(
            uid: 4242,
            from: "Log Probe Sender <log-probe-sender@example.com>",
            subject: "Log probe subject 7f3a",
            date: "",
            gmThreadId: "1278455344230334865"
        )
        header.senderAddress = "log-probe-sender@example.com"
        let url = NotificationManager.webmailURL(for: header, account: account)
        XCTAssertTrue(url.absoluteString.contains("11bdfc5cae0c8191"), "The probe should produce a conversation link")

        let result = await NotificationManager().notify(.message(header), account: account)

        guard case .unavailable = result else { return XCTFail("Expected the unbundled path, got \(result)") }
        // The in-process store ignores a start position, so the test selects its own
        // line by the account id and checks every entry of the process for details.
        let store = try OSLogStore(scope: .currentProcessIdentifier)
        let lines = try store.getEntries()
            .compactMap { $0 as? OSLogEntryLog }
            .map(\.composedMessage)
        let ownLines = lines.filter { $0.contains(account.id.uuidString) }
        XCTAssertEqual(ownLines, [
            "[notify] New message UID 4242 for account \(account.id.uuidString); run the packaged app to see it."
        ])
        for detail in ["log-probe", "Log Probe", "Log probe", "7f3a", "11bdfc5cae0c8191", "1278455344230334865"] {
            XCTAssertFalse(lines.contains { $0.contains(detail) }, "The log contains \(detail)")
        }
    }
}
