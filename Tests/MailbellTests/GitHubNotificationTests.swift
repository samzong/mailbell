@testable import mailbell
import UserNotifications
import XCTest

final class GitHubNotificationTests: XCTestCase {
    private let sample = """
    From: Reviewer <notifications@github.com>
    Subject: Re: [org/project] Follow up (PR #21)
    DKIM-Signature: v=1; d=github.com; s=example;
        h=From:From:Subject:Subject:To;
    Authentication-Results: mx.google.com;
        dkim=pass header.i=@github.com header.s=example;
        dmarc=pass (p=REJECT) header.from=github.com
    """

    @MainActor
    func testGitHubButtonUsesOnlyTheSignedTargetAndPreservesTheGmailThread() throws {
        let raw = sample.replacingOccurrences(of: "Follow up", with: "https://github.com/other/repo/issues/1")
        let message = try parse(raw + "\nList-ID: other/repo <repo.other.github.com>"
            + "\nMessage-ID: <other/repo/pull/99/c42@github.com>")
        let manager = NotificationManager.shared
        let account = MailAccount(providerID: .gmail, email: "test@example.org")
        let content = manager.request(for: message, account: account, accounts: []).content
        let link = manager.destination(for: "mailbell.openGitHubItem", in: content)
        XCTAssertEqual(link?.absoluteString, "https://github.com/org/project/pull/21")
        XCTAssertEqual(
            manager.destination(for: UNNotificationDefaultActionIdentifier, in: content),
            NotificationManager.webmailURL(for: message, account: account)
        )
    }

    func testIssueFromManagedUserRepository() throws {
        let raw = sample.replacingOccurrences(of: "Re: [org/", with: "[dev_team/")
            .replacingOccurrences(of: "(PR #21)", with: "(Issue #7)")
        XCTAssertEqual(try parse(raw).gitHubURL?.absoluteString, "https://github.com/dev_team/project/issues/7")
    }

    func testAuthenticationDoesNotDependOnMethodOrder() throws {
        let reordered = sample.replacingOccurrences(
            of: "mx.google.com;", with: "mx.google.com; spf=pass (sender domain) smtp.mailfrom=github.com;"
        ) + "; dara=pass header.i=@example.org"
        XCTAssertEqual(try parse(reordered).gitHubURL?.path, "/org/project/pull/21")
        XCTAssertNil(try parse(reordered + "; dmarc=fail header.from=github.com").gitHubURL)
    }

    func testFoldedDKIMSignatureWithTrailingSemicolonIsAccepted() throws {
        let folded = """
        From: Reviewer <notifications@github.com>
        Subject: Re: [org/project] Follow up (PR #21)
        DKIM-Signature: v=1; a=rsa-sha256; d=github.com; s=pf2026;
            h=content-transfer-encoding:content-type:content-type:date:date:
            from:from:list-unsubscribe:list-unsubscribe:list-unsubscribe-post:
            list-unsubscribe-post:mime-version:mime-version:reply-to:reply-to:
            subject:subject:to:to;
            b=signature;\u{20}
        Authentication-Results: mx.google.com;
            dkim=pass header.i=@github.com header.s=pf2026;
            dmarc=pass (p=REJECT) header.from=github.com
        """
        XCTAssertEqual(try parse(folded).gitHubURL?.absoluteString, "https://github.com/org/project/pull/21")

        let legacy = sample.replacingOccurrences(
            of: "h=From:From:Subject:Subject:To;",
            with: "h=Date:From:Reply-To:To:Cc:In-Reply-To:References:Subject:"
                + "List-ID:List-Archive:List-Post:List-Unsubscribe:List-Unsubscribe-Post:From"
        )
        XCTAssertEqual(try parse(legacy).gitHubURL?.absoluteString, "https://github.com/org/project/pull/21")
    }

    func testUntrustedOrAmbiguousHeadersKeepTheMailWithoutALink() throws {
        let changes = [
            ("notifications@", "other@"),
            ("mx.google.com", "mx.google.com.invalid"),
            ("header.i=@github.com", "header.i=@github.com.invalid"),
            ("header.i=@github.com", "header.i=@example.org; dkim=fail header.i=@github.com"),
            ("dkim=pass", "dkim=fail"),
            ("dkim=pass", "dkim=fail (dkim=pass header.i=@github.com)"),
            ("dkim=pass header.i=@github.com", "spf=pass (note; dkim=pass header.i=@github.com; ignored)"),
            ("dmarc=pass", "dmarc=fail"),
            ("header.from=github.com", "header.from=example.org"),
            ("d=github.com;", "d=example.org;"),
            ("d=github.com;", "d=github.com; ;"),
            ("d=github.com;", "d=github.com;;"),
            ("v=1;", "; v=1;"),
            ("h=From:From:Subject:Subject:To;", "h=From:From:Subject:Subject:To;;"),
            ("Subject:Subject:To", "X-Subject:To"),
            ("h=From:", "h=To; h=From:"),
            ("From:From:Subject", "To:Subject"),
            ("(PR #21)", "(Discussion #21)"),
            ("(PR #21)", "(PR #21) extra"),
            ("(PR #21)", "(PR #0)"),
            ("[org/", "[org/path/"),
            ("project", "..")
        ]
        for (from, replacement) in changes {
            XCTAssertNil(try parse(sample.replacingOccurrences(of: from, with: replacement)).gitHubURL, from)
        }
        let withoutSignature = """
        From: Reviewer <notifications@github.com>
        Subject: Re: [org/project] Follow up (PR #21)
        Authentication-Results: mx.google.com;
            dkim=pass header.i=@github.com header.s=example;
            dmarc=pass (p=REJECT) header.from=github.com
        """
        XCTAssertNil(try parse(withoutSignature).gitHubURL)

        let crlfSample = sample.replacingOccurrences(of: "\n", with: "\r\n")
        for field in ["From", "Subject", "DKIM-Signature", "Authentication-Results"] {
            let duplicate = "\(field): invalid"
            XCTAssertNil(try parse(duplicate + "\n" + sample).gitHubURL, field)
            XCTAssertNil(try parse(sample + "\n" + duplicate).gitHubURL, field)
            let spaced = try parse(sample + "\n\(field) : invalid")
            XCTAssertNil(spaced.gitHubURL, field)
            XCTAssertEqual(spaced.from, "Reviewer <notifications@github.com>", field)
            XCTAssertNil(try parseRaw("X-Note: ok\r\(duplicate)\r\n" + crlfSample).gitHubURL, "\(field)-cr")
            XCTAssertNil(try parseRaw("X-Note: ok\r\r\n\(duplicate)\r\n" + crlfSample).gitHubURL, "\(field)-crcrlf")
        }
    }

    private func parse(_ raw: String) throws -> MessageHeader {
        try parseRaw(raw.replacingOccurrences(of: "\n", with: "\r\n"))
    }

    private func parseRaw(_ raw: String) throws -> MessageHeader {
        let data = Data(raw.utf8)
        return try XCTUnwrap(IMAPParser.parseFetch(
            firstLine: "* 1 FETCH (UID 7 X-GM-THRID 123 BODY[HEADER] {\(data.count)}",
            headerBlock: data
        ))
    }
}
