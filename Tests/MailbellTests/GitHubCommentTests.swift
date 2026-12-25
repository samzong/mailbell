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

        let pf2026Headers = """
        From: Team <notifications@github.com>
        Subject: Re: [org/project] Update (PR #21)
        Mime-Version: 1.0
        Content-Type: multipart/alternative; boundary="sample"
        Content-Transfer-Encoding: 7bit
        DKIM-Signature: v=1; a=rsa-sha256; c=relaxed/relaxed; d=github.com;
            s=pf2026; bh=sample;
            h=content-transfer-encoding:content-type:content-type:date:date:
            from:from:list-unsubscribe:list-unsubscribe:list-unsubscribe-post:
            list-unsubscribe-post:mime-version:mime-version:reply-to:reply-to:
            subject:subject:to:to;
            b=signature
        Authentication-Results: mx.google.com;
            dkim=pass header.i=@github.com header.s=pf2026;
            dmarc=pass header.from=github.com
        """
        let cleanLink = footer("c42", "issuecomment-42").replacingOccurrences(of: "?ref=test", with: "")
        try await check(cleanLink, header: pf2026Headers, expected: "pull/21#issuecomment-42")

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
        let legacyHeaders = headers.replacingOccurrences(
            of: "h=From:Subject:Mime-Version:Content-Type:Content-Transfer-Encoding;",
            with: "h=Date:From:Reply-To:To:Cc:In-Reply-To:References:Subject:"
                + "List-ID:List-Archive:List-Post:List-Unsubscribe:List-Unsubscribe-Post:From;"
        )
        for header in [
            headers.replacingOccurrences(of: "Subject: Re: ", with: "Subject: "),
            headers.replacingOccurrences(of: "bh=sample;", with: "bh=;"),
            headers.replacingOccurrences(of: "bh=", with: "l=128; bh="),
            headers.replacingOccurrences(of: ":Content-Type:", with: ":"),
            legacyHeaders,
            headers + "\nContent-Type: multipart/alternative; boundary=second",
            headers + "\nContent-Type : multipart/alternative; boundary=second",
            headers + "\nMIME-Version : 1.0",
            headers + "\nContent-Transfer-Encoding : 7bit"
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
    }

    func testAmbiguousFootersKeepThePageAndPreview() async throws {
        let valid = footer("c42", "issuecomment-42")
        for candidate in [
            valid + "\r\nmore",
            "--\r\n" + valid.replacingOccurrences(of: "-- \r\n", with: "---\r\n"),
            valid.replacingOccurrences(of: "Reply to this email directly or view it on GitHub: ", with: ""),
            valid.replacingOccurrences(of: "Unsubscribe:", with: "Manage:"),
            valid.replacingOccurrences(of: "You are receiving this because ", with: "Sent because "),
            valid.replacingOccurrences(of: "\r\n\r\nMessage ID:", with: "\r\nextra\r\nMessage ID:"),
            valid.replacingOccurrences(of: "pull/21?ref=test", with: "pull/210?ref=test"),
            valid.replacingOccurrences(of: "github.com/", with: "github.com.evil.test/"),
            footer("c042", "issuecomment-042"),
            footer("review/072", "pullrequestreview-072"),
            footer("42", "issuecomment-42"),
            footer("c42", "issuecomment-43"),
            footer("review/72", "pullrequestreview-73"),
            footer("review/72", "discussion_r72"),
            footer("c42", "issuecomment-42", item: "pull/22")
        ] {
            try await check(candidate)
        }
        try await check(
            footer("c42", "issuecomment-42", item: "issues/21"),
            header: headers.replacingOccurrences(of: "PR #", with: "Issue #"),
            expected: "issues/21"
        )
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
            notifier: { @MainActor notification, account, _ in
                guard case let .message(message) = notification else { return .muted }
                guard let settings = UserDefaults(suiteName: suite) else { return .muted }
                return Self.verifyDelivery(
                    message: message, account: account, settings: settings, enabled: enabled, expected: expected
                )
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
        let fetch = try XCTUnwrap(connection.sentLines.first)
        for header in ["CONTENT-TYPE", "MIME-VERSION", "CONTENT-TRANSFER-ENCODING"] {
            XCTAssertEqual(fetch.contains(header), enabled, header)
        }
    }

    @MainActor
    private static func verifyDelivery(
        message: MessageHeader, account: MailAccount, settings: UserDefaults, enabled: Bool, expected: String
    ) -> NotificationPostResult {
        let manager = NotificationManager.shared
        let action = "mailbell.openGitHubItem"
        let content = manager.request(for: message, account: account, accounts: [], preferences: settings).content
        XCTAssertEqual(content.body, enabled ? "Looks good" : message.subject)
        XCTAssertEqual(
            manager.destination(for: action, in: content)?.absoluteString,
            "https://github.com/org/project/\(expected)"
        )

        settings.set(false, forKey: MessagePreview.preferenceKey)
        let hidden = manager.request(for: message, account: account, accounts: [], preferences: settings).content
        XCTAssertEqual(hidden.body, message.subject)
        let page = expected.prefix { $0 != "#" }
        XCTAssertEqual(
            manager.destination(for: action, in: hidden)?.absoluteString,
            "https://github.com/org/project/\(page)"
        )
        return .posted
    }
}
