import AppKit
import Foundation
@testable import mailbell
import UserNotifications
import XCTest

@MainActor
final class NotificationCopyCodeTests: XCTestCase {
    private struct PositiveCase {
        let subject: String
        let from: String
        let body: String
        let isHTML: Bool
        let expected: String
    }

    private struct TrapCase {
        let subject: String
        let from: String
        let body: String
        let isHTML: Bool
        let truncated: Bool
    }

    private let account = MailAccount(providerID: .gmail, email: "copy-probe@example.com")

    func testCopyCodeActionCopiesWithoutOpeningBrowserAndPreservesBannerTap() async throws {
        let manager = NotificationManager()
        var copied: [String] = []
        var opened: [URL] = []
        manager.copyCodeHandler = { copied.append($0) }
        manager.openLinkHandler = { _, url in opened.append(url) }

        let mail = header(
            subject: "Sign-in verification code",
            from: "Auth <noreply@example.com>",
            body: "Use this code to sign in:\n\n482913\n"
        )
        let content = try mutableContent(manager.request(
            for: mail, account: account, accounts: [], preferences: preferences(previews: true)
        ))

        XCTAssertEqual(content.categoryIdentifier, NotificationManager.copyCodeIdentifier)
        XCTAssertEqual(content.userInfo[NotificationManager.copyCodeIdentifier] as? String, "482913")
        let button = try XCTUnwrap(NotificationManager.copyCodeCategory.actions.first)
        XCTAssertEqual(button.title, "Copy Code")
        XCTAssertFalse(button.options.contains(.foreground))
        XCTAssertTrue(button.options.contains(.authenticationRequired))

        await manager.open(action: UNNotificationDismissActionIdentifier, content: content)
        XCTAssertEqual(copied, [])
        await manager.open(action: button.identifier, content: content)
        XCTAssertEqual(copied, ["482913"])
        XCTAssertEqual(opened, [])
        await manager.open(action: UNNotificationDefaultActionIdentifier, content: content)
        XCTAssertEqual(opened.count, 1)
        XCTAssertEqual(copied, ["482913"])
    }

    func testLargeHTMLHeadStyleMultilingualAlnumAndLeadingZeroCodesExtractCleanly() throws {
        let manager = NotificationManager()
        let prefs = preferences(previews: true)
        let stylePadding = String(repeating: ".pad { margin: 0; padding: 0; }\n", count: 180)
        let largeHTML = """
        <!DOCTYPE html><html><head><style>\(stylePadding)</style></head>
        <body><table><tr><td>Your verification code</td></tr>
        <tr><td style="font-size:28px;font-weight:bold;letter-spacing:4px">482913</td></tr></table></body></html>
        """
        XCTAssertGreaterThan(largeHTML.utf8.count, 4096)
        XCTAssertLessThan(largeHTML.utf8.count, MessagePreview.byteLimit)

        let cases = [
            PositiveCase(
                subject: "Your login code",
                from: "Security <noreply@example.com>",
                body: largeHTML,
                isHTML: true,
                expected: "482913"
            ),
            PositiveCase(
                subject: "登录验证码",
                from: "Security <noreply@example.com>",
                body: "您的登录验证码是 482913，5分钟内有效。",
                isHTML: false,
                expected: "482913"
            ),
            PositiveCase(
                subject: "Atlassian verification code",
                from: "Auth <noreply@example.com>",
                body: "Enter code A4K9P2 to sign in.",
                isHTML: false,
                expected: "A4K9P2"
            ),
            PositiveCase(
                subject: "Security code",
                from: "Auth <noreply@example.com>",
                body: "Your one-time verification code is 004829.",
                isHTML: false,
                expected: "004829"
            )
        ]

        for item in cases {
            let mail = header(subject: item.subject, from: item.from, body: item.body, isHTML: item.isHTML)
            let content = try mutableContent(manager.request(
                for: mail, account: account, accounts: [], preferences: prefs
            ))
            XCTAssertEqual(content.categoryIdentifier, NotificationManager.copyCodeIdentifier, item.subject)
            let extracted = content.userInfo[NotificationManager.copyCodeIdentifier] as? String
            XCTAssertEqual(extracted, item.expected, item.subject)
        }
    }

    func testCounterfactualTrapsAndTruncatedBoundaryAbstain() throws {
        let manager = NotificationManager()
        let prefs = preferences(previews: true)
        let traps = [
            TrapCase(
                subject: "Invitation: Zoom sync",
                from: "Zoom <noreply@zoom.us>",
                body: "Join Zoom Meeting\nMeeting ID: 845 9201 3341\nPasscode: 440918",
                isHTML: false,
                truncated: false
            ),
            TrapCase(
                subject: "Refund confirmation #605391",
                from: "Billing <billing@shop.example>",
                body: "Your refund of $49.99 is complete. Reference code: 605391.",
                isHTML: false,
                truncated: false
            ),
            TrapCase(
                subject: "安全提醒",
                from: "Security <noreply@example.com>",
                body: "系统检测到登录尝试，本次操作无需输入验证码。参考编号 492807。",
                isHTML: false,
                truncated: false
            ),
            TrapCase(
                subject: "Backup recovery codes",
                from: "Security <noreply@example.com>",
                body: "Store these recovery codes safely:\n112233\n445566\n778899\n223344\n556677",
                isHTML: false,
                truncated: false
            ),
            TrapCase(
                subject: "Sign-in code",
                from: "Auth <noreply@example.com>",
                body: "Your verification code is 4829",
                isHTML: false,
                truncated: true
            )
        ]

        for trap in traps {
            let mail = header(
                subject: trap.subject, from: trap.from, body: trap.body,
                isHTML: trap.isHTML, forceTruncated: trap.truncated
            )
            let content = try mutableContent(manager.request(
                for: mail, account: account, accounts: [], preferences: prefs
            ))
            XCTAssertTrue(content.categoryIdentifier.isEmpty, trap.subject)
            XCTAssertNil(content.userInfo[NotificationManager.copyCodeIdentifier], trap.subject)
        }
    }

    func testPreviewsOffUsesSubjectOnlyAndGitHubActionKeepsPrecedence() throws {
        let manager = NotificationManager()
        let off = preferences(previews: false)
        let bodyOnlyMail = header(
            subject: "Sign in to Example",
            from: "Auth <noreply@example.com>",
            body: "Your verification code is 482913."
        )
        let bodyOnlyContent = try mutableContent(manager.request(
            for: bodyOnlyMail, account: account, accounts: [], preferences: off
        ))
        XCTAssertTrue(bodyOnlyContent.categoryIdentifier.isEmpty)
        XCTAssertNil(bodyOnlyContent.userInfo[NotificationManager.copyCodeIdentifier])

        let subjectMail = header(
            subject: "482913 is your Example verification code",
            from: "Auth <noreply@example.com>",
            body: nil
        )
        let subjectContent = try mutableContent(manager.request(
            for: subjectMail, account: account, accounts: [], preferences: off
        ))
        XCTAssertEqual(subjectContent.categoryIdentifier, NotificationManager.copyCodeIdentifier)
        XCTAssertEqual(subjectContent.userInfo[NotificationManager.copyCodeIdentifier] as? String, "482913")

        let link = try XCTUnwrap(URL(string: "https://example.org/topic"))
        let linkAction = NotificationLinkAction(
            identifier: "sample", title: "Open Example", host: "example.org", destination: { _ in link }
        )
        let ghContent = try mutableContent(NotificationManager(linkAction: linkAction).request(
            for: subjectMail, account: account, accounts: [], preferences: off
        ))
        XCTAssertEqual(ghContent.categoryIdentifier, "sample")
        XCTAssertNil(ghContent.userInfo[NotificationManager.copyCodeIdentifier])
    }

    func testTamperedPayloadsRejectedAndPasteboardWritesConcealedValue() async {
        let manager = NotificationManager()
        var copied: [String] = []
        manager.copyCodeHandler = { copied.append($0) }
        for (category, value) in [
            (NotificationManager.copyCodeIdentifier, "48 2913" as Any),
            (NotificationManager.copyCodeIdentifier, "123" as Any),
            (NotificationManager.copyCodeIdentifier, "1234567890123" as Any),
            (NotificationManager.copyCodeIdentifier, 482_913 as Any),
            ("other", "482913" as Any)
        ] {
            let content = UNMutableNotificationContent()
            content.categoryIdentifier = category
            content.userInfo[NotificationManager.copyCodeIdentifier] = value
            await manager.open(action: NotificationManager.copyCodeIdentifier, content: content)
        }
        XCTAssertEqual(copied, [])

        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        VerificationCode.copy("004829", to: pasteboard)
        XCTAssertEqual(pasteboard.string(forType: .string), "004829")
        XCTAssertEqual(pasteboard.string(forType: VerificationCode.concealedType), "")
    }

    private func header(
        subject: String,
        from: String,
        body: String?,
        isHTML: Bool = false,
        forceTruncated: Bool = false
    ) -> MessageHeader {
        var result = MessageHeader(uid: 7, from: from, subject: subject, date: "", gmThreadId: "123")
        if let body {
            let data = Data(body.utf8)
            let part = PreviewPart(
                section: "1",
                subtype: isHTML ? "HTML" : "PLAIN",
                charset: "UTF-8",
                encoding: "8BIT",
                octets: forceTruncated ? data.count + 20 : data.count
            )
            if let preview = MessagePreview(data: data, part: part) {
                result.applyPreview(preview)
            }
        }
        return result
    }

    private func preferences(previews: Bool) -> UserDefaults {
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite) ?? .standard
        defaults.set(previews, forKey: MessagePreview.preferenceKey)
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return defaults
    }

    private func mutableContent(_ request: UNNotificationRequest) throws -> UNMutableNotificationContent {
        try XCTUnwrap(request.content.mutableCopy() as? UNMutableNotificationContent)
    }
}
