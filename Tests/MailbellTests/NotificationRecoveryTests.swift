import Foundation
@testable import mailbell
import UserNotifications
import XCTest

final class NotificationRecoveryTests: XCTestCase {
    @MainActor
    func testRetryUsesTheSameRequestAndStopsAfterTwoRetries() async {
        let account = MailAccount(providerID: .gmail, email: "fixture@example.test")
        let request = NotificationManager().summaryRequest(count: 5, lastUID: 5, uidValidity: 1, account: account)
        for failures in [1, 3] {
            var attempts = 0
            let result = await NotificationManager.post(request, isCurrent: { true }, submit: { submitted in
                XCTAssertTrue(request === submitted)
                attempts += 1
                return attempts <= failures ? .failed("Fixture rejection") : .posted
            })
            XCTAssertEqual(attempts, min(failures + 1, 3))
            if failures == 3 {
                guard case .missed = result else { return XCTFail("Expected a missed notification") }
            } else {
                guard case .posted = result else { return XCTFail("Expected recovery") }
            }
        }
    }

    func testMissedSummaryAdvancesOnlyThroughThatBatch() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let account = MailAccount(providerID: .gmail, email: "fixture@example.test")
        let monitor = MailMonitor(
            account: account, config: OAuthConfig(clientID: "fixture", clientSecret: nil), userDefaults: defaults,
            notifier: { notification, _, _ in
                switch notification {
                case let .summary(count, lastUID, _):
                    XCTAssertEqual(count, 5)
                    XCTAssertEqual(lastUID, 5)
                    return .missed
                case let .message(header):
                    XCTAssertEqual(header.uid, 6)
                    return .posted
                }
            }
        )
        monitor.storedUIDValidity = 1
        let inbox = InboxTracker(mailbox: MailboxState(uidValidity: 1, uidNext: 7, exists: 6))
        for uids in [Array(1 ... 5), [6]] {
            let data = Data("Subject: Fixture\r\n\r\n".utf8)
            let lines = uids.flatMap { ["* 1 FETCH (UID \($0) BODY[HEADER.FIELDS (SUBJECT)] {\(data.count)}", ")"] }
            let connection = ScriptedIMAPConnection(
                lines: lines + ["A0001 OK done"], byteChunks: uids.map { _ in data }
            )
            try await monitor.fetchAndNotify(client: IMAPClient(connection: connection), inbox: inbox, generation: 0)
            XCTAssertEqual(monitor.lastSeenUID, uids.last)
        }
    }
}
