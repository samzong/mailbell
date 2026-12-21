@testable import mailbell
import UserNotifications
import XCTest

final class GitHubNotificationTests: XCTestCase {
    private let sample = """
    From: Reviewer <notifications@github.com>
    Subject: Re: [org/project] Follow up (PR #21)
    List-ID: org/project <project.org.github.com>
    Message-ID: <org/project/pull/21/c42@github.com>
    Authentication-Results: mx.google.com;
        dkim=pass header.i=@github.com header.s=example;
        dmarc=pass (p=REJECT) header.from=github.com
    """

    @MainActor
    func testCommentActionPreservesTheGmailThreadAndIgnoresLinksInTheSubject() throws {
        let raw = sample.replacingOccurrences(of: "Follow up", with: "https://github.com/other/repo/issues/1")
        let message = try parse(raw)
        let manager = NotificationManager.shared
        let account = MailAccount(providerID: .gmail, email: "test@example.org")
        let content = manager.request(for: message, account: account, accounts: []).content
        let link = manager.destination(for: "mailbell.openGitHub", in: content)
        XCTAssertEqual(link?.absoluteString, "https://github.com/org/project/pull/21#issuecomment-42")
        XCTAssertEqual(
            manager.destination(for: UNNotificationDefaultActionIdentifier, in: content),
            NotificationManager.webmailURL(for: message, account: account)
        )
    }

    func testAuthenticationDoesNotDependOnMethodOrder() throws {
        let reordered = sample.replacingOccurrences(
            of: "mx.google.com;", with: "mx.google.com; spf=pass (sender domain) smtp.mailfrom=github.com;"
        ) + "; dara=pass header.i=@example.org"
        XCTAssertEqual(try parse(reordered).gitHubURL?.fragment, "issuecomment-42")
        XCTAssertNil(try parse(reordered + "; dmarc=fail header.from=github.com").gitHubURL)
    }

    func testUntrustedOrAmbiguousHeadersKeepTheMailWithoutALink() throws {
        let changes = [
            ("notifications@", "other@"),
            ("mx.google.com", "mx.google.com.invalid"),
            ("header.i=@github.com", "header.i=@github.com.invalid"),
            ("header.i=@github.com", "header.i=@example.org; dkim=fail header.i=@github.com"),
            ("dkim=pass", "dkim=fail (dkim=pass header.i=@github.com)"),
            ("dkim=pass header.i=@github.com", "spf=pass (note; dkim=pass header.i=@github.com; ignored)"),
            ("dmarc=pass", "dmarc=fail"),
            ("header.from=github.com", "header.from=example.org"),
            ("project.org.github.com", "other.org.github.com"),
            ("project", ".."),
            ("pull/21", "pull/21?redirect"),
            ("c42@github.com>", "c42@github.com.invalid>")
        ]
        for (from, replacement) in changes {
            XCTAssertNil(try parse(sample.replacingOccurrences(of: from, with: replacement)).gitHubURL, from)
        }
        for field in ["From", "List-ID", "Message-ID", "Authentication-Results"] {
            XCTAssertNil(try parse("\(field): invalid\n" + sample).gitHubURL, field)
        }
    }

    private func parse(_ raw: String) throws -> MessageHeader {
        let data = Data(raw.replacingOccurrences(of: "\n", with: "\r\n").utf8)
        return try XCTUnwrap(IMAPParser.parseFetch(
            firstLine: "* 1 FETCH (UID 7 X-GM-THRID 123 BODY[HEADER] {\(data.count)}",
            headerBlock: data
        ))
    }
}
