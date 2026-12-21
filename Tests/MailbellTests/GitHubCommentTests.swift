@testable import mailbell
import UserNotifications
import XCTest

final class GitHubCommentTests: XCTestCase {
    private let headers = """
    From: Team <notifications@github.com>
    Subject: Re: [org/project] Update (PR #21)
    MIME-Version: 1.0
    Content-Type: multipart/alternative; boundary="sample"
    Content-Transfer-Encoding: 7bit
    DKIM-Signature: v=1; d=github.com; bh=sample;
        h=From:Subject:Mime-Version:Content-Type:Content-Transfer-Encoding;
    Authentication-Results: mx.google.com; dkim=pass header.i=@github.com; dmarc=pass header.from=github.com
    Message-ID: <org/project/pull/21/c999@github.com>
    """

    private func footer(_ id: String, _ fragment: String, item: String = "pull/21") -> String {
        [
            "-- ",
            "Reply to this email directly or view it on GitHub: "
                + "https://github.com/org/project/\(item)?ref=test#\(fragment)",
            "Unsubscribe: https://example.org/",
            "You are receiving this because you subscribed.",
            "",
            "Message ID: <org/project/\(item)/\(id)@github.com>"
        ].joined(separator: "\r\n")
    }

    func testOnlyTheFinalSignedFooterSelectsTheComment() async throws {
        let copied = footer("c1", "issuecomment-1")
        let reply = copied + "\r\n" + footer("c42", "issuecomment-42")
        try await check(reply, expected: "pull/21#issuecomment-42")
        try await check(reply, enabled: false)
        let review = footer("review/72", "pullrequestreview-72")
        try await check(review, encoding: "BASE64", expected: "pull/21#pullrequestreview-72")
        let issue = footer("44", "issuecomment-44", item: "issues/21")
            .replacingOccurrences(of: "=test", with: "=3Dt=\r\nest")
        try await check(
            issue, header: headers.replacingOccurrences(of: "PR #", with: "Issue #"),
            encoding: "QUOTED-PRINTABLE", expected: "issues/21#issuecomment-44"
        )
    }

    func testUnverifiedOrAmbiguousCommentsKeepThePageAndPreview() async throws {
        let valid = footer("c42", "issuecomment-42")
        for header in [
            headers.replacingOccurrences(of: "bh=", with: "l=128; bh="),
            headers.replacingOccurrences(of: ":Content-Type:", with: ":"),
            headers + "\nContent-Type: multipart/alternative; boundary=second"
        ] {
            try await check(valid, header: header)
        }
        try await check(valid, extraBytes: 1)
        let malformed = "--\r\n=ZZ\r\n" + valid.replacingOccurrences(of: "=test", with: "=3Dtest")
        try await check(malformed, encoding: "QUOTED-PRINTABLE")
        let padding = MessagePreview.byteLimit - "Looks good\r\n\r\n\(valid)\r\n".utf8.count - 2
        try await check("--\r\n" + String(repeating: "a", count: padding - 4) + "\r\n" + valid)
        try await check(valid, charset: "UNKNOWN")
        try await check("--\r\ncafé\r\n" + valid, encoding: "8BIT", charset: "US-ASCII")
        try await check(valid, subtype: "MIXED")
        try await check(valid + "\r\nmore")
        try await check(valid.replacingOccurrences(of: "github.com/", with: "github.com.evil.test/"))
        try await check(footer("c42", "issuecomment-43"))
        try await check(footer("review/72", "pullrequestreview-73"))
        try await check(footer("review/72", "discussion_r72"))
        try await check(footer("c42", "issuecomment-42", item: "pull/22"))
    }

    private func check(
        _ footer: String, header: String? = nil, enabled: Bool = true, encoding: String = "7BIT",
        extraBytes: Int = 0, charset: String = "UTF-8", subtype: String = "ALTERNATIVE", expected: String = "pull/21"
    ) async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(enabled, forKey: MessagePreview.preferenceKey)
        let block = Data(((header ?? headers) + "\n\n").replacingOccurrences(of: "\n", with: "\r\n").utf8)
        let plain = Data("Looks good\r\n\r\n\(footer)\r\n".utf8)
        let data = encoding == "BASE64" ? plain.base64EncodedData() : plain
        let structure = #"("TEXT" "PLAIN" ("CHARSET" "\#(charset)") NIL NIL "\#(encoding)" "#
            + "\(data.count + extraBytes) 9)"
            + #"("TEXT" "HTML" NIL NIL NIL "7BIT" 900 20) "\#(subtype)""#
        let connection = ScriptedIMAPConnection(lines: [
            "* 1 FETCH (UID 1 BODY[HEADER.FIELDS (SUBJECT)] {\(block.count)}", ")", "A0001 OK done",
            "* 1 FETCH (UID 1 BODYSTRUCTURE (\(structure)))", "A0002 OK done",
            "* 1 FETCH (UID 1 BODY[1]<0> {\(data.count)}", ")", "A0003 OK done"
        ], byteChunks: [block, data])
        let monitor = MailMonitor(
            account: MailAccount(providerID: .gmail, email: "test@example.org"),
            config: OAuthConfig(clientID: "test", clientSecret: nil), userDefaults: defaults,
            canSubmitNotification: { true },
            notifier: { @MainActor message, account in
                guard let settings = UserDefaults(suiteName: suite) else { return .muted }
                let manager = NotificationManager.shared
                let action = "mailbell.openGitHubItem"
                @MainActor func request() -> UNNotificationContent {
                    manager.request(for: message, account: account, accounts: [], preferences: settings).content
                }
                let content = request()
                XCTAssertEqual(content.body, enabled ? "Looks good" : message.subject)
                let link = manager.destination(for: action, in: content)
                XCTAssertEqual(link?.absoluteString, "https://github.com/org/project/\(expected)")

                settings.set(false, forKey: MessagePreview.preferenceKey)
                let hidden = request()
                XCTAssertEqual(hidden.body, message.subject)
                let page = expected.prefix { $0 != "#" }
                let hiddenLink = manager.destination(for: action, in: hidden)
                XCTAssertEqual(hiddenLink?.absoluteString, "https://github.com/org/project/\(page)")
                return .posted
            }
        )
        monitor.storedUIDValidity = 1
        try await monitor.fetchAndNotify(
            client: IMAPClient(connection: connection),
            inbox: InboxTracker(mailbox: MailboxState(uidValidity: 1, uidNext: 2, exists: 1)),
            generation: monitor.currentRunGeneration
        )
        XCTAssertEqual(monitor.lastSeenUID, 1)
        XCTAssertEqual(connection.sentLines.count, enabled ? 3 : 1)
    }
}
