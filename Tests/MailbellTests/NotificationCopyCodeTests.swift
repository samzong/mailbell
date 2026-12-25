import Foundation
@testable import mailbell
import OSLog
import UserNotifications
import XCTest

@MainActor
final class NotificationCopyCodeTests: XCTestCase {
    private let account = MailAccount(providerID: .gmail, email: "copy-probe@example.com")

    func testCodeAddsTheButtonAndTheClickCopiesItWithoutOpeningAnything() async throws {
        let manager = NotificationManager()
        var copied: [String] = []
        var opened: [URL] = []
        manager.copyCodeHandler = { copied.append($0) }
        manager.openLinkHandler = { _, url in opened.append(url) }
        let content = try mutableContent(manager.request(
            for: header(subject: "Sign-in code", body: "Use this code to sign in:\n\n482913\n"),
            account: account, accounts: [], preferences: preferences(previews: true)
        ))

        XCTAssertEqual(content.categoryIdentifier, NotificationManager.copyCodeIdentifier)
        XCTAssertEqual(content.body, "Use this code to sign in: 482913")
        let button = try XCTUnwrap(NotificationManager.copyCodeCategory.actions.first)
        XCTAssertEqual(button.title, "Copy Code")
        XCTAssertFalse(button.options.contains(.foreground))
        XCTAssertTrue(button.options.contains(.authenticationRequired), "No copy from a locked screen")

        await manager.open(action: UNNotificationDismissActionIdentifier, content: content)
        XCTAssertEqual(copied, [])
        await manager.open(action: button.identifier, content: content)
        XCTAssertEqual(copied, ["482913"])
        XCTAssertEqual(opened, [])
        await manager.open(action: UNNotificationDefaultActionIdentifier, content: content)
        XCTAssertEqual(opened.count, 1, "A click on the notification still opens Gmail")
        XCTAssertEqual(copied, ["482913"])
    }

    func testPreviewsOffSearchesOnlyTheSubject() throws {
        let manager = NotificationManager()
        let off = preferences(previews: false)
        let mail = header(subject: "Sign in to Example", body: "Your verification code is 482913.")
        let previewsOn = try mutableContent(manager.request(
            for: mail, account: account, accounts: [], preferences: preferences(previews: true)
        ))
        XCTAssertEqual(previewsOn.userInfo[NotificationManager.copyCodeIdentifier] as? String, "482913")
        let bodyOnly = try mutableContent(manager.request(
            for: mail, account: account, accounts: [], preferences: off
        ))
        XCTAssertTrue(bodyOnly.categoryIdentifier.isEmpty)
        XCTAssertNil(bodyOnly.userInfo[NotificationManager.copyCodeIdentifier])

        let inSubject = try mutableContent(manager.request(
            for: header(subject: "482913 is your Example verification code", body: nil),
            account: account, accounts: [], preferences: off
        ))
        XCTAssertEqual(inSubject.userInfo[NotificationManager.copyCodeIdentifier] as? String, "482913")
    }

    func testAmbiguousOrNoCodeAddsNoButton() throws {
        let manager = NotificationManager()
        for (subject, body) in [
            ("Your code is 482913", "Your new code is 771205."),
            ("Your order #482913 has shipped", "Order 482913 is on its way."),
            ("Re: hello", "Thanks!\n\nOn Mon, Dec 21, 2026 at 10:00 AM A <a@example.com> wrote:\n> Code: 482913"),
            ("Re: hello", "Thanks!\n\nFrom: A <a@example.com>\nSent: Monday\nTo: B\n\nYour code is 482913")
        ] {
            let content = try mutableContent(manager.request(
                for: header(subject: subject, body: body), account: account, accounts: [],
                preferences: preferences(previews: true)
            ))
            XCTAssertTrue(content.categoryIdentifier.isEmpty, subject)
            XCTAssertNil(content.userInfo[NotificationManager.copyCodeIdentifier], subject)
        }
    }

    func testOpenInGitHubKeepsItsButton() throws {
        let link = try XCTUnwrap(URL(string: "https://example.org/topic"))
        let action = NotificationLinkAction(
            identifier: "sample", title: "Open Example", host: "example.org", destination: { _ in link }
        )
        let content = try mutableContent(NotificationManager(linkAction: action).request(
            for: header(subject: "Your sign-in code is 482913", body: nil), account: account, accounts: []
        ))
        XCTAssertEqual(content.categoryIdentifier, "sample")
        XCTAssertNil(content.userInfo[NotificationManager.copyCodeIdentifier])
    }

    func testDeliveredNotificationsCopyOnlyAValidCodeFromTheirOwnCategory() async {
        let manager = NotificationManager()
        var copied: [String] = []
        manager.copyCodeHandler = { copied.append($0) }
        for (category, value) in [
            (NotificationManager.copyCodeIdentifier, "48 2913" as Any),
            (NotificationManager.copyCodeIdentifier, "4829137500" as Any),
            (NotificationManager.copyCodeIdentifier, 482_913 as Any),
            ("other", "482913" as Any)
        ] {
            let content = UNMutableNotificationContent()
            content.categoryIdentifier = category
            content.userInfo[NotificationManager.copyCodeIdentifier] = value
            await manager.open(action: NotificationManager.copyCodeIdentifier, content: content)
        }
        XCTAssertEqual(copied, [])
    }

    func testFetchLimitCanHideACodeButNeverCutsOne() throws {
        let part = PreviewPart(section: "1", subtype: "HTML", charset: "UTF-8", encoding: "8BIT", octets: 9000)
        // The limit falls inside the code: the text ends "Your code is 4829".
        let padding = "<p>" + String(repeating: "x", count: MessagePreview.byteLimit - 27) + "</p>"
        let cut = Data((padding + "<p>Your code is 482913</p>").utf8.prefix(MessagePreview.byteLimit))
        XCTAssertEqual(cut.count, MessagePreview.byteLimit)
        XCTAssertTrue(String(bytes: cut, encoding: .utf8)?.hasSuffix("Your code is 4829") == true)
        let preview = try XCTUnwrap(MessagePreview(data: cut, part: part))
        XCTAssertFalse(preview.codeText.isComplete)
        var message = MessageHeader(uid: 1, from: "", subject: "Sign-in code", date: "", gmThreadId: nil)
        message.applyPreview(preview)
        XCTAssertNil(message.preview?.verificationCode)
    }

    func testAPartLargerThanTheFetchIsIncomplete() throws {
        let text = "Your verification code is 482913"
        let part = PreviewPart(
            section: "1", subtype: "PLAIN", charset: "UTF-8", encoding: "8BIT", octets: text.utf8.count + 10
        )
        let preview = try XCTUnwrap(MessagePreview(data: Data(text.utf8), part: part))
        XCTAssertFalse(preview.codeText.isComplete)
        var message = MessageHeader(uid: 1, from: "", subject: "Sign-in code", date: "", gmThreadId: nil)
        message.applyPreview(preview)
        XCTAssertNil(message.preview?.verificationCode)
    }

    func testHTMLReadsACodeOnlyOnTheLineOfItsLabel() throws {
        var message = MessageHeader(uid: 1, from: "", subject: "Sign-in code", date: "", gmThreadId: nil)
        // In HTML a code alone below its introduction may be a table cell, so it is not read.
        let ownLine = "<style>p{}</style><p>Your verification code is</p><p><b>482913</b></p>"
        message.applyPreview(try htmlPreview(ownLine))
        XCTAssertNil(message.preview?.verificationCode)
        message.applyPreview(try htmlPreview("<p>Your verification code is <b>482913</b>.</p>"))
        XCTAssertEqual(message.preview?.verificationCode, "482913")
        let text = "Your verification code is\n482913"
        let plain = PreviewPart(
            section: "1", subtype: "PLAIN", charset: "UTF-8", encoding: "8BIT", octets: text.utf8.count
        )
        message.applyPreview(try XCTUnwrap(MessagePreview(data: Data(text.utf8), part: plain)))
        XCTAssertEqual(message.preview?.verificationCode, "482913")
    }

    private func htmlPreview(_ html: String) throws -> MessagePreview {
        let whole = PreviewPart(
            section: "1", subtype: "HTML", charset: "UTF-8", encoding: "8BIT", octets: html.utf8.count
        )
        return try XCTUnwrap(MessagePreview(data: Data(html.utf8), part: whole))
    }

    func testCodeAfterTheDisplayedPreviewIsFound() throws {
        let manager = NotificationManager()
        let intro = String(repeating: "Thanks for signing in to Example. ", count: 4)
        let content = try mutableContent(manager.request(
            for: header(subject: "Sign-in code", body: intro + "\nYour code is 482913"), account: account, accounts: [],
            preferences: preferences(previews: true)
        ))
        XCTAssertFalse(content.body.contains("482913"), "The code is past the 100-character preview")
        XCTAssertEqual(content.userInfo[NotificationManager.copyCodeIdentifier] as? String, "482913")
    }

    func testCopyCodeCategoryIsRegistered() {
        XCTAssertTrue(NotificationManager.categories(linkAction: nil).contains(NotificationManager.copyCodeCategory))
        let link = NotificationLinkAction(
            identifier: "link", title: "Link", host: "github.com", destination: \.gitHubURL
        )
        let categories = NotificationManager.categories(linkAction: link)
        XCTAssertEqual(categories.map(\.identifier).sorted(), ["link", NotificationManager.copyCodeIdentifier].sorted())
    }

    func testCodesAreNeverLogged() async throws {
        let manager = NotificationManager()
        var copied: [String] = []
        manager.copyCodeHandler = { copied.append($0) }
        let mail = header(subject: "Sign-in code", body: "Your verification code is 905117.")
        let content = try mutableContent(manager.request(
            for: mail, account: account, accounts: [], preferences: preferences(previews: true)
        ))
        XCTAssertEqual(content.categoryIdentifier, NotificationManager.copyCodeIdentifier)
        _ = await manager.notify(.message(mail), account: account)
        await manager.open(action: NotificationManager.copyCodeIdentifier, content: content)
        XCTAssertEqual(copied, ["905117"], "The copy path must run for this test to mean anything")

        let lines = try OSLogStore(scope: .currentProcessIdentifier).getEntries()
            .compactMap { ($0 as? OSLogEntryLog)?.composedMessage }
        XCTAssertFalse(lines.contains { $0.contains("905117") })
    }

    func testTextAfterTheReplyCutAndAVetoingBodyRemoveTheButton() throws {
        let manager = NotificationManager()
        for (subject, body) in [
            ("Sign-in code", "Your verification code is 482913.\n--\nYour verification code is 771205."),
            ("Your verification code is 482913", "Your verification code is 771205.")
        ] {
            let content = try mutableContent(manager.request(
                for: header(subject: subject, body: body), account: account, accounts: [],
                preferences: preferences(previews: true)
            ))
            XCTAssertNil(content.userInfo[NotificationManager.copyCodeIdentifier], body)
        }
    }

    private func header(subject: String, body: String?) -> MessageHeader {
        var header = MessageHeader(
            uid: 9, from: "Example <no-reply@example.com>", subject: subject, date: "", gmThreadId: nil
        )
        if let body {
            let part = PreviewPart(
                section: "1", subtype: "PLAIN", charset: "UTF-8", encoding: "8BIT", octets: body.utf8.count
            )
            if let preview = MessagePreview(data: Data(body.utf8), part: part) { header.applyPreview(preview) }
        }
        return header
    }

    private func preferences(previews: Bool) -> UserDefaults {
        let suite = "mailbell.NotificationCopyCodeTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: suite) }
        defaults.set(previews, forKey: MessagePreview.preferenceKey)
        return defaults
    }

    private func mutableContent(_ request: UNNotificationRequest) throws -> UNMutableNotificationContent {
        try XCTUnwrap(request.content.mutableCopy() as? UNMutableNotificationContent)
    }
}
