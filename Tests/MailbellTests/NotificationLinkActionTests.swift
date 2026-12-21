@testable import mailbell
import UserNotifications
import XCTest

final class NotificationLinkActionTests: XCTestCase {
    @MainActor
    func testOnlyTheRegisteredActionOpensItsOwnHTTPSLink() async throws {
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
        var opened: [URL] = []
        manager.openLinkHandler = { id, url in
            XCTAssertEqual(id, account.id)
            opened.append(url)
        }

        await manager.open(action: button.identifier, content: content)
        await manager.open(action: UNNotificationDismissActionIdentifier, content: content)
        await manager.open(action: "unknown", content: content)
        await manager.open(action: UNNotificationDefaultActionIdentifier, content: content)
        XCTAssertEqual(opened, [link, NotificationManager.webmailURL(for: header, account: account)])

        content.categoryIdentifier = ""
        XCTAssertNil(manager.destination(for: button.identifier, in: content))
        content.userInfo["webmailURL"] = "https://example.org/https://mail.google.com/"
        XCTAssertNil(manager.destination(for: UNNotificationDefaultActionIdentifier, in: content))
    }

    @MainActor
    func testInvalidLinksNeitherAddAButtonNorOpenFromDeliveredNotifications() throws {
        let header = MessageHeader(uid: 7, from: "", subject: "", date: "", gmThreadId: nil)
        for value in [
            "http://example.org/", "https://example.org.invalid/", "https://evilexample.org/",
            "https://user@example.org/", "https://:@example.org/", "https://example.org:443/",
            "file:///tmp/sample"
        ] {
            let url = try XCTUnwrap(URL(string: value))
            let action = NotificationLinkAction(
                identifier: "sample", title: "Open Example", host: "example.org", destination: { _ in url }
            )
            let content = UNMutableNotificationContent()
            action.apply(to: content, for: header)
            XCTAssertTrue(content.categoryIdentifier.isEmpty, value)
            XCTAssertNil(content.userInfo[action.identifier], value)

            content.categoryIdentifier = action.identifier
            content.userInfo[action.identifier] = value
            XCTAssertNil(action.url(for: action.identifier, in: content), value)
        }
    }
}
