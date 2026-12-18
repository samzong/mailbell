@testable import mailbell
import XCTest

final class MailProviderTests: XCTestCase {
    func testGmailProviderUsesGenericWebmailURL() {
        let provider = MailProviderRegistry.provider(for: .gmail)

        XCTAssertEqual(provider.webmailURL.absoluteString, "https://mail.google.com/")
        XCTAssertEqual(provider.capabilities.supportsThreadLink, true)
    }

    func testGmailProviderUsesThreadURLWhenThreadIDIsAvailable() {
        let provider = MailProviderRegistry.provider(for: .gmail)
        let header = MessageHeader(
            uid: 1,
            from: "sender@example.com",
            subject: "Subject",
            date: "",
            gmThreadId: "123456789"
        )

        XCTAssertEqual(
            provider.webmailURL(for: header, account: nil).absoluteString,
            "https://mail.google.com/mail/u/0/#inbox/75bcd15"
        )
    }

    func testGmailProviderFallsBackToGenericURLWithoutThreadID() {
        let provider = MailProviderRegistry.provider(for: .gmail)
        let header = MessageHeader(
            uid: 1,
            from: "sender@example.com",
            subject: "Subject",
            date: "",
            gmThreadId: nil
        )

        XCTAssertEqual(provider.webmailURL(for: header, account: nil), provider.webmailURL)
    }

    func testGmailProviderFallsBackToGenericURLWithInvalidThreadID() {
        let provider = MailProviderRegistry.provider(for: .gmail)
        let header = MessageHeader(
            uid: 1,
            from: "sender@example.com",
            subject: "Subject",
            date: "",
            gmThreadId: "not-a-thread-id"
        )

        XCTAssertEqual(provider.webmailURL(for: header, account: nil), provider.webmailURL)
    }

    func testNotificationWebmailURLUsesAccountScopedThreadURL() {
        let account = MailAccount(providerID: .gmail, email: "user@example.com")
        let header = MessageHeader(
            uid: 1,
            from: "sender@example.com",
            subject: "Subject",
            date: "",
            gmThreadId: "123456789"
        )

        XCTAssertEqual(
            NotificationManager.webmailURL(for: header, account: account).absoluteString,
            "https://mail.google.com/mail/u/0/?authuser=user%40example.com#inbox/75bcd15"
        )
    }

    func testNotificationWithoutThreadIDOpensAccountInbox() {
        let account = MailAccount(providerID: .gmail, email: "user@example.com")
        let header = MessageHeader(uid: 1, from: "", subject: "", date: "", gmThreadId: nil)

        XCTAssertEqual(
            NotificationManager.webmailURL(for: header, account: account).absoluteString,
            "https://mail.google.com/mail/u/0/?authuser=user%40example.com#inbox"
        )
    }

    func testGmailProviderBuildsSafeAccountInboxURLWithEncodedAlias() {
        let provider = MailProviderRegistry.provider(for: .gmail)
        let account = MailAccount(providerID: .gmail, email: "alice+work@example.com")

        XCTAssertEqual(
            provider.webmailURL(for: account).absoluteString,
            "https://mail.google.com/mail/u/0/?authuser=alice%2Bwork%40example.com#inbox"
        )
    }

    func testGmailProviderFallsBackToGenericURLForBlankEmail() {
        let provider = MailProviderRegistry.provider(for: .gmail)
        let blankAccount = MailAccount(providerID: .gmail, email: "   ")

        XCTAssertEqual(provider.webmailURL(for: blankAccount), provider.webmailURL)
    }
}
