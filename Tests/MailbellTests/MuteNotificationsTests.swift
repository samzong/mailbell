import Foundation
@testable import mailbell
import XCTest

final class MuteNotificationsTests: XCTestCase {
    /// The second message is stamped just before the unmute, as with a fast local clock.
    func testOnlyMailReceivedAfterOfflineUnmuteNotifiesOnNextLaunch() async throws {
        let fixture = try makeFixture()
        let offline = fixture.makeMonitor(muted: true, connection: HoldingScriptedConnection(lines: []))
        offline.updatePreferences(badgeMode: .off, muteNotifications: false)

        let idle = expectation(description: "caught up")
        let connection = HoldingScriptedConnection(
            lines: Self.examineLines(uidNext: 103)
                + Self.fetchLines(uid: 101, receivedAt: Date().addingTimeInterval(-60))
                + Self.fetchLines(uid: 102, receivedAt: Date().addingTimeInterval(-5))
                + ["A0003 OK UID FETCH completed", "+ idling"],
            onSend: { if $0.hasSuffix(" IDLE") { idle.fulfill() } }
        )
        let relaunched = fixture.makeMonitor(muted: false, connection: connection)
        relaunched.start()
        defer { relaunched.stop() }
        await fulfillment(of: [idle], timeout: 3)

        XCTAssertEqual(fixture.notified.values, [102])
        XCTAssertEqual(relaunched.lastSeenUID, 102)
    }

    /// Signing in again gives the account its stored id and checkpoint back.
    @MainActor
    func testUnmutingCoversAccountThisBuildCannotRead() async throws {
        let fixture = try makeFixture()
        let store = AccountStore(userDefaults: fixture.defaults, migrateLegacySecrets: false)
        store.saveAccounts([fixture.account])
        let data = try XCTUnwrap(fixture.defaults.data(forKey: "mailbell.accounts"))
        var stored = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        stored[0]["createdAt"] = "not a date"
        try fixture.defaults.set(JSONSerialization.data(withJSONObject: stored), forKey: "mailbell.accounts")
        let supervisor = AccountSupervisor(
            configProvider: { OAuthConfig(clientID: "cid", clientSecret: nil) },
            accountStore: store,
            userDefaults: fixture.defaults,
            muteNotifications: true
        )
        defer { supervisor.reconnectAllTask?.cancel() }
        XCTAssertEqual(supervisor.accounts, [])

        supervisor.updatePreferences(badgeMode: .off, muteNotifications: false)

        XCTAssertEqual(store.unreadableAccountID(providerID: .gmail, email: fixture.account.email), fixture.account.id)
        let idle = expectation(description: "caught up")
        let connection = HoldingScriptedConnection(
            lines: Self.examineLines(uidNext: 103)
                + Self.fetchLines(uid: 101, receivedAt: Date().addingTimeInterval(-60))
                + Self.fetchLines(uid: 102, receivedAt: Date().addingTimeInterval(60))
                + ["A0003 OK UID FETCH completed", "+ idling"],
            onSend: { if $0.hasSuffix(" IDLE") { idle.fulfill() } }
        )
        let recovered = fixture.makeMonitor(muted: false, connection: connection)
        recovered.start()
        defer { recovered.stop() }
        await fulfillment(of: [idle], timeout: 3)

        XCTAssertEqual(fixture.notified.values, [102])
    }

    func testMutedPeriodEndsAfterFirstFetch() async throws {
        let fixture = try makeFixture()
        let mutedIdle = expectation(description: "muted IDLE")
        let secondIdle = expectation(description: "IDLE after fetch")
        let thirdIdle = expectation(description: "IDLE after an old message is moved to the inbox")
        let idles = AtomicCounter()
        let connection = HoldingScriptedConnection(
            lines: Self.examineLines(uidNext: 101) + ["+ idling"],
            onSend: { line in
                guard line.hasSuffix(" IDLE") else { return }
                idles.increment()
                [mutedIdle, secondIdle, thirdIdle][idles.value - 1].fulfill()
            }
        )
        let monitor = fixture.makeMonitor(muted: true, connection: connection)
        monitor.start()
        defer { monitor.stop() }
        await fulfillment(of: [mutedIdle], timeout: 3)

        connection.pushLine("* 3 EXISTS")
        monitor.updatePreferences(badgeMode: .off, muteNotifications: false)
        let arrival = ["* 4 EXISTS", "A0003 OK IDLE completed"]
            + Self.fetchLines(uid: 101, receivedAt: Date().addingTimeInterval(-60))
            + Self.fetchLines(uid: 102, receivedAt: Date().addingTimeInterval(60))
            + ["A0004 OK UID FETCH completed", "+ idling"]
        arrival.forEach(connection.pushLine)
        await fulfillment(of: [secondIdle], timeout: 3)

        XCTAssertEqual(fixture.notified.values, [102])

        (["* 5 EXISTS", "A0005 OK IDLE completed"]
            + Self.fetchLines(uid: 103, receivedAt: Date().addingTimeInterval(-3600))
            + ["A0006 OK UID FETCH completed", "+ idling"]).forEach(connection.pushLine)
        await fulfillment(of: [thirdIdle], timeout: 3)

        XCTAssertEqual(fixture.notified.values, [102, 103])
    }

    func testConnectingWhileMutedSkipsWaitingMail() async throws {
        let fixture = try makeFixture()
        let idle = expectation(description: "muted IDLE")
        let connection = HoldingScriptedConnection(
            lines: Self.examineLines(uidNext: 104) + ["+ idling"],
            onSend: { if $0.hasSuffix(" IDLE") { idle.fulfill() } }
        )
        let monitor = fixture.makeMonitor(muted: true, connection: connection)
        monitor.start()
        defer { monitor.stop() }
        await fulfillment(of: [idle], timeout: 3)

        XCTAssertEqual(monitor.lastSeenUID, 103)
    }

    func testMutingDuringBacklogStopsRemainingNotifications() async throws {
        let fixture = try makeFixture()
        let idle = expectation(description: "caught up")
        let connection = HoldingScriptedConnection(
            lines: Self.examineLines(uidNext: 104)
                + (101 ... 103).flatMap { Self.fetchLines(uid: $0, receivedAt: Date()) }
                + ["A0003 OK UID FETCH completed", "+ idling"],
            onSend: { if $0.hasSuffix(" IDLE") { idle.fulfill() } }
        )
        let monitor = fixture.makeMonitor(muted: false, connection: connection)
        fixture.onNotify = { [weak monitor] in
            monitor?.updatePreferences(badgeMode: .off, muteNotifications: true)
        }
        monitor.start()
        defer { monitor.stop() }
        await fulfillment(of: [idle], timeout: 3)

        XCTAssertEqual(fixture.notified.values, [101])
    }
}

private extension MuteNotificationsTests {
    final class UIDRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var uids: [Int] = []
        var values: [Int] { lock.withLock { uids } }
        func append(_ uid: Int) { lock.withLock { uids.append(uid) } }
    }

    final class Fixture: @unchecked Sendable {
        let account: MailAccount
        let defaults: UserDefaults
        let tokenStore: TokenStore
        let notified = UIDRecorder()
        var onNotify: (() -> Void)?

        init(account: MailAccount, defaults: UserDefaults, tokenStore: TokenStore) {
            self.account = account
            self.defaults = defaults
            self.tokenStore = tokenStore
        }

        func makeMonitor(muted: Bool, connection: HoldingScriptedConnection) -> MailMonitor {
            let config = OAuthConfig(clientID: "cid", clientSecret: nil)
            return MailMonitor(
                account: account,
                config: config,
                userDefaults: defaults,
                muteNotifications: muted,
                tokenProvider: AccountTokenProvider(
                    accountID: account.id, providerID: .gmail, config: config, tokenStore: tokenStore),
                clientFactory: { IMAPClient(connection: connection) },
                idleTimeoutProvider: { 300 },
                notifier: { [self] notification, _, _ in
                    guard case let .message(header) = notification else { return .muted }
                    notified.append(header.uid)
                    onNotify?()
                    return .posted
                }
            )
        }
    }

    /// An account that has already seen UID 100.
    func makeFixture() throws -> Fixture {
        let suiteName = "mailbell.MuteNotificationsTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: suiteName) }
        let account = MailAccount(providerID: .gmail, email: "mute@example.com")
        var checkpoint = CheckpointStore(accountID: account.id, userDefaults: defaults)
        checkpoint.storedUIDValidity = 20
        checkpoint.lastSeenUID = 100
        let tokenStore = TokenStore(accountID: account.id, keychain: TestMemoryKeychain().client)
        try tokenStore.save(tokens: GoogleTokens(
            accessToken: "valid-token", refreshToken: "refresh-1", expiresAt: Date().addingTimeInterval(3600)))
        return Fixture(account: account, defaults: defaults, tokenStore: tokenStore)
    }

    static func examineLines(uidNext: Int) -> [String] {
        [
            "* OK Gimap ready", "A0001 OK authenticated",
            "* 2 EXISTS", "* OK [UIDVALIDITY 20] UIDs valid", "* OK [UIDNEXT \(uidNext)] Predicted next UID",
            "A0002 OK [READ-ONLY] EXAMINE completed"
        ]
    }

    static func fetchLines(uid: Int, receivedAt: Date) -> [String] {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "dd-MMM-yyyy HH:mm:ss Z"
        let date = formatter.string(from: receivedAt)
        return [
            "* 1 FETCH (X-GM-THRID 7 UID \(uid) INTERNALDATE \"\(date)\" BODY[HEADER.FIELDS (FROM SUBJECT DATE)] {0}",
            ")"
        ]
    }
}
