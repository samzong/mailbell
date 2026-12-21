@testable import mailbell
import UserNotifications
import XCTest

final class NotificationLinkActionTests: XCTestCase {
    @MainActor
    func testOnlyTheRegisteredActionOpensItsOwnHTTPSLink() throws {
        let link = try XCTUnwrap(URL(string: "https://example.org/topic"))
        let action = NotificationLinkAction(
            identifier: "sample", title: "Open Example", host: "example.org", destination: { _ in link }
        )
        let manager = NotificationManager(linkAction: action)
        let account = MailAccount(providerID: .gmail, email: "test@example.org")
        let header = MessageHeader(uid: 7, from: "", subject: "", date: "", gmThreadId: "123")
        let request = manager.request(for: header, account: account, accounts: [])
        let content = try XCTUnwrap(request.content.mutableCopy() as? UNMutableNotificationContent)
        let button = try XCTUnwrap(action.category.actions.first)
        XCTAssertEqual(manager.destination(for: button.identifier, in: content), link)
        XCTAssertNil(manager.destination(for: UNNotificationDismissActionIdentifier, in: content))
        XCTAssertNil(manager.destination(for: "unknown", in: content))

        for invalid in ["http://example.org/", "https://example.org.invalid/", "file:///tmp/sample"] {
            content.userInfo[button.identifier] = invalid
            XCTAssertNil(manager.destination(for: button.identifier, in: content))
        }
        content.userInfo[button.identifier] = link.absoluteString
        content.categoryIdentifier = ""
        XCTAssertNil(manager.destination(for: button.identifier, in: content))
        XCTAssertEqual(
            manager.destination(for: UNNotificationDefaultActionIdentifier, in: content),
            NotificationManager.webmailURL(for: header, account: account)
        )
        content.userInfo["webmailURL"] = link.absoluteString
        XCTAssertNil(manager.destination(for: UNNotificationDefaultActionIdentifier, in: content))
    }
}
