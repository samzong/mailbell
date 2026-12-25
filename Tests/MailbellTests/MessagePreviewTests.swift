@testable import mailbell
import XCTest

final class MessagePreviewTests: XCTestCase {
    private let plain = #"("TEXT" "PLAIN" ("CHARSET" "UTF-8") NIL NIL "BASE64" 100 2 NIL NIL NIL)"#
    private let html = #"("TEXT" "HTML" NIL NIL NIL "QUOTED-PRINTABLE" 300 5 NIL NIL NIL)"#
    private let file = #"("TEXT" "PLAIN" NIL NIL NIL "7BIT" 30 1 NIL ("ATTACHMENT" ("FILENAME" "note.txt")) NIL)"#

    func testOptOutPreventsBodyFetchEvenAfterStructureArrives() async throws {
        let connection = ScriptedIMAPConnection(lines: structure(plain))
        let client = IMAPClient(connection: connection)
        let disabled = try await client.fetchPreview(uid: 7, isEnabled: { false }, onPush: { _ in })
        XCTAssertNil(disabled)
        XCTAssertTrue(connection.sentLines.isEmpty)

        let stopped = try await client.fetchPreview(
            uid: 7, isEnabled: { connection.sentLines.isEmpty }, onPush: { _ in }
        )
        XCTAssertNil(stopped)
        XCTAssertEqual(connection.sentLines.count, 1)
    }

    func testAttachmentAndUnrelatedMessageNeverTriggerTextFetch() async throws {
        let named = #"("TEXT" "PLAIN" ("NAME" "note.txt") NIL NIL "7BIT" 30 1 NIL NIL NIL)"#
        for body in [file, named, "(\(file)\(named) \"MIXED\")", "(\(plain) \"MIXED\" NIL (\"ATTACHMENT\" NIL))"] {
            let connection = ScriptedIMAPConnection(lines: structure(body))
            let result = try await preview(connection)
            XCTAssertNil(result)
            XCTAssertEqual(connection.sentLines.count, 1)
        }
        let other = ScriptedIMAPConnection(lines: structure(plain, uid: 8))
        let result = try await preview(other)
        XCTAssertNil(result)
        XCTAssertEqual(other.sentLines.count, 1)
    }

    func testNestedAlternativeUsesOneBoundedReadAndPreservesPushes() async throws {
        let body = "((\(html)\(plain) \"ALTERNATIVE\")\(file) \"MIXED\")"
        let data = Data("Thanks! ☕\r\nOn Tuesday, Alex wrote:\r\n> Older reply".utf8).base64EncodedData()
        let connection = ScriptedIMAPConnection(lines: structure(body) + [
            "* 4 EXISTS", "* 1 FETCH (BODY[1.2]<0> {\(data.count)}", " UID 7)", "A0002 OK done"
        ], byteChunks: [data])
        var pushes: [IMAPClient.IdleEvent] = []
        let client = IMAPClient(connection: connection)
        let result = try await client.fetchPreview(uid: 7, isEnabled: { true }, onPush: { pushes.append($0) })
        XCTAssertEqual(result?.text, "Thanks! ☕")
        XCTAssertEqual(pushes, [.newMessages(exists: 4)])
        XCTAssertEqual(connection.sentLines.last, "A0002 UID FETCH 7 (UID BODY.PEEK[1.2]<0.4096>)")
    }

    func testHTMLPreviewExcludesCodeLinksSignatureAndQuotedHistory() async throws {
        let data = Data("""
        <style>hidden</style><p>Meet at <b>three</b> &amp; bring the no=\r
        tes.</p><img src=3D"https://example.test/pixel"><div class=3D"gmail_signature">Private</div>
        """.utf8)
        let connection = ScriptedIMAPConnection(lines: structure(html) + [
            "* 1 FETCH (UID 7 BODY[1]<0> {\(data.count)}", ")", "A0002 OK done"
        ], byteChunks: [data])
        let result = try await preview(connection)
        XCTAssertEqual(result, "Meet at three & bring the notes.")
    }

    func testHTMLNeverShowsQuotedAttributesOrOutlookHistory() {
        let part = PreviewPart(section: "1", subtype: "HTML", charset: "UTF-8", encoding: "8BIT")
        let link = #"<a title="2 > 1" href="https://example.test/hidden">Read</a>"#
        for suffix in [#"<div id="divRplyFwdMsg">Old</div>"#, "<p>&#62; Old</p>", #"<a title="incomplete > secret"#] {
            XCTAssertEqual(MessagePreview(data: Data((link + suffix).utf8), part: part)?.text, "Read")
        }
    }

    func testHeaderLikeLinesInOrdinaryMailKeepThePreview() {
        let text = PreviewPart(section: "1", subtype: "PLAIN", charset: "UTF-8", encoding: "8BIT")
        let payment = "You received a payment\nFrom: John Smith\nDate: Dec 21, 2026\nAmount: $50.00"
        XCTAssertEqual(
            MessagePreview(data: Data(payment.utf8), part: text)?.text,
            "You received a payment From: John Smith Date: Dec 21, 2026 Amount: $50.00"
        )
        for fields in [
            "You have a new voicemail.\nFrom: +1 555 123 4567\nDate: Dec 21, 2026\nTo: Main line\nDuration: 0:42",
            "New fax\nFrom: +1 555 123 4567\nSent: 12/21/2026 10:30\nTo: Front desk\nPages: 4",
            "Contact form\nFrom: jane@example.com\nDate: Dec 21, 2026\nSubject: Quote\nHello",
            "Website form\nFrom: jane@example.com\nSent: Dec 21, 2026\nMessage: Hello",
            "Shared mailbox\nFrom: customer@example.com\nSent: 22 Dec 2026\nSubject: Help with order\nHi, I need help",
            "##- Please type your reply above this line -##\nYour request was updated.",
            "Am Montag schrieb ich dir schon:\nHallo",
            "Comme Victor Hugo a écrit :\nLa vie"
        ] {
            let lines = fields.split(separator: "\n").joined(separator: " ")
            let expected = lines.count > 100 ? String(lines.prefix(99)) + "…" : lines
            XCTAssertEqual(MessagePreview(data: Data(fields.utf8), part: text)?.text, expected, fields)
        }
        let request = "From: Jane Doe\nDate: 2026-12-21\nMessage: Hello"
        XCTAssertEqual(
            MessagePreview(data: Data(request.utf8), part: text)?.text, "From: Jane Doe Date: 2026-12-21 Message: Hello"
        )
    }

    func testHTMLTagsAreGapsForCodesButNotForThePreview() throws {
        let part = PreviewPart(section: "1", subtype: "HTML", charset: "UTF-8", encoding: "8BIT")
        let html = "<p>Your code is <span>482913</span><span>10 min</span></p>"
        let preview = try XCTUnwrap(MessagePreview(data: Data(html.utf8), part: part))
        XCTAssertEqual(preview.text, "Your code is 48291310 min")
        XCTAssertEqual(preview.codeText.text.split(separator: " "), ["Your", "code", "is", "482913", "10", "min"])
    }

    func testAttachmentMetadataCannotChangeThePreviewSection() async throws {
        let name = Data("résumé.txt".utf8)
        let connection = ScriptedIMAPConnection(lines: [
            #"* 1 FETCH (BODYSTRUCTURE (("TEXT" "PLAIN" ("NAME" {\#(name.count)}"#,
            #") NIL "Report \"Q1\"" "7BIT" 30 1 NIL ("ATTACHMENT" NIL) NIL)\#(plain) "MIXED") UID 7)"#,
            "A0001 OK done", "* 1 FETCH (UID 7 BODY[2]<0> {8}", ")", "A0002 OK done"
        ], byteChunks: [name, Data("Reply".utf8).base64EncodedData()])
        let result = try await preview(connection)
        XCTAssertEqual(result, "Reply")
        XCTAssertTrue(connection.sentLines.last?.contains("BODY.PEEK[2]") == true)
    }

    func testFoldedAttributionAndCommentsStayOutOfPreviews() {
        let text = PreviewPart(section: "1", subtype: "PLAIN", charset: "UTF-8", encoding: "8BIT")
        for marker in [
            "On Monday, Alex <dev@example.test>\r\nwrote:",
            "Alex <dev@example.test>\nwrote:",
            "---------- Forwarded message ---------",
            "-------- Forwarded Message --------",
            "Begin forwarded message:",
            "Le lun. 21 déc. 2026, Alex <dev@example.test> a écrit :",
            "Am Mo., 21. Dez. 2026 um 10:00 Uhr schrieb Alex <dev@example.test>:"
        ] {
            XCTAssertEqual(MessagePreview(data: Data("Yes\n\n\(marker)\n> Old".utf8), part: text)?.text, "Yes")
        }
        let part = PreviewPart(section: "1", subtype: "HTML", charset: "UTF-8", encoding: "8BIT")
        let html = #"<img alt="<!--"><!-- note --><a title="2 > 1" href="https://example.test/hidden">Read</a>"#
        XCTAssertEqual(MessagePreview(data: Data(html.utf8), part: part)?.text, "Read")
    }

    func testInvalidFilenameDoesNotConsumeTheNextMessage() async throws {
        let connection = ScriptedIMAPConnection(lines: [
            #"* 1 FETCH (UID 7 BODYSTRUCTURE ("TEXT" "PLAIN" ("NAME" {1}"#,
            #" "OTHER" {1}"#, #") NIL NIL "7BIT" 10 1))"#, "A0001 OK done",
            "* 2 FETCH (UID 8 BODYSTRUCTURE \(plain))", "A0002 OK done",
            "* 2 FETCH (UID 8 BODY[1]<0> {4}", ")", "A0003 OK done"
        ], byteChunks: [Data([0xE9]), Data([65]), Data("Yes".utf8).base64EncodedData()])
        let client = IMAPClient(connection: connection)
        let first: MessagePreview?
        do {
            first = try await client.fetchPreview(uid: 7, isEnabled: { true }, onPush: { _ in })
        } catch {
            return XCTFail("Invalid filename interrupted the batch: \(error)")
        }
        let next = try await client.fetchPreview(uid: 8, isEnabled: { true }, onPush: { _ in })
        XCTAssertNil(first)
        XCTAssertEqual(next?.text, "Yes")
    }

    func testDeniedNotificationsPreventPreviewRequests() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let account = MailAccount(providerID: .gmail, email: "preview@example.test")
        defaults.set(true, forKey: MessagePreview.preferenceKey)
        let monitor = MailMonitor(
            account: account, config: OAuthConfig(clientID: "test", clientSecret: nil), userDefaults: defaults,
            canSubmitNotification: { false },
            notifier: { _, _, _ in .notAuthorized(.init(isBundled: true, status: .denied)) }
        )
        let data = Data("Subject: Private\r\n\r\n".utf8)
        let connection = ScriptedIMAPConnection(
            lines: ["* 1 FETCH (UID 1 BODY[HEADER.FIELDS (SUBJECT)] {\(data.count)}", ")", "A0001 OK done"],
            byteChunks: [data]
        )
        monitor.storedUIDValidity = 1
        try await monitor.fetchAndNotify(
            client: IMAPClient(connection: connection),
            inbox: InboxTracker(mailbox: MailboxState(uidValidity: 1, uidNext: 2, exists: 1)),
            generation: monitor.currentRunGeneration
        )
        XCTAssertEqual(connection.sentLines.count, 1)
    }

    func testMonitorRespectsOptOutAndDeliversSubjectsBeforeReconnect() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let account = MailAccount(providerID: .gmail, email: "preview@example.test")
        let attempts = AtomicCounter()
        let monitor = MailMonitor(
            account: account, config: OAuthConfig(clientID: "test", clientSecret: nil), userDefaults: defaults,
            canSubmitNotification: { true },
            notifier: { notification, _, _ in
                guard case let .message(header) = notification else { return .muted }
                attempts.increment()
                XCTAssertEqual(header.uid, attempts.value)
                XCTAssertNil(header.preview)
                XCTAssertEqual(header.subject, "Message \(header.uid)")
                return header.uid == 4 ? .muted : .posted
            }
        )
        monitor.storedUIDValidity = 1
        let inbox = InboxTracker(mailbox: MailboxState(uidValidity: 1, uidNext: 5, exists: 4))
        func deliver(_ ids: [Int]) async throws -> [String] {
            let headers = ids.map { Data("Subject: Message \($0)\r\n\r\n".utf8) }
            var lines = zip(ids, headers).flatMap { uid, data in
                ["* 1 FETCH (UID \(uid) BODY[HEADER.FIELDS (SUBJECT)] {\(data.count)}", ")"]
            }
            lines.append("A0001 OK done")
            let connection = ScriptedIMAPConnection(lines: lines, byteChunks: headers)
            try await monitor.fetchAndNotify(
                client: IMAPClient(connection: connection), inbox: inbox, generation: monitor.currentRunGeneration
            )
            return connection.sentLines
        }

        let commands = try await deliver([1])
        XCTAssertEqual(commands.count, 1)
        XCTAssertFalse(commands[0].contains("CONTENT-TYPE"))
        XCTAssertEqual(monitor.lastSeenUID, 1)
        defaults.set(true, forKey: MessagePreview.preferenceKey)
        do {
            _ = try await deliver([2, 3])
            XCTFail("The disconnected transport must be retired")
        } catch IMAPConnection.ConnectionError.closed {
            XCTAssertEqual(monitor.lastSeenUID, 3)
        }
        defaults.set(false, forKey: MessagePreview.preferenceKey)
        let afterOptOut = try await deliver([4])
        XCTAssertEqual(afterOptOut.count, 1)
        XCTAssertFalse(afterOptOut[0].contains("CONTENT-TYPE"))
        XCTAssertEqual(attempts.value, 4)
        XCTAssertEqual(monitor.lastSeenUID, 3)
    }

    private func structure(_ part: String, uid: Int = 7) -> [String] {
        ["* 1 FETCH (UID \(uid) BODYSTRUCTURE \(part))", "A0001 OK done"]
    }

    private func preview(_ connection: ScriptedIMAPConnection) async throws -> String? {
        try await IMAPClient(connection: connection).fetchPreview(uid: 7, isEnabled: { true }, onPush: { _ in })?.text
    }
}
