import Foundation
@testable import mailbell
import XCTest

final class InboxCountTests: XCTestCase {
    func testTotalUpdatesInPlaceWhileMuted() async throws {
        let session = try await runSession(
            mode: .totalMessages, muted: true, lines: Self.examineLines(exists: 3) + ["+ idling"])
        defer { session.monitor.stop() }

        ["* 4 EXISTS", "* 2 EXPUNGE", "* 1 EXPUNGE"].forEach(session.connection.pushLine)
        await waitUntil { session.recorder.counts.count == 4 }

        XCTAssertEqual(session.recorder.counts, [3, 4, 3, 2])
        XCTAssertFalse(session.connection.sentLines.contains { $0.contains("DONE") || $0.contains("FETCH") })
    }

    func testArchivingDoesNotInterruptIdle() async throws {
        let session = try await runSession(mode: .totalMessages, lines: Self.examineLines(exists: 2) + [
            "A0003 OK UID FETCH completed", "+ idling"
        ])
        defer { session.monitor.stop() }

        ["* 1 EXPUNGE", "* 1 EXISTS"].forEach(session.connection.pushLine)
        await waitUntil { session.recorder.counts.count == 3 }

        XCTAssertEqual(session.recorder.counts, [2, 1, 1])
        XCTAssertFalse(session.connection.sentLines.contains("DONE\r\n"))
    }

    func testMutingDuringIdleSkipsHeaderFetch() async throws {
        let session = try await runSession(mode: .totalMessages, lines: Self.examineLines(exists: 2) + [
            "A0003 OK UID FETCH completed", "+ idling"
        ])
        defer { session.monitor.stop() }

        session.monitor.updatePreferences(badgeMode: .totalMessages, muteNotifications: true)
        session.connection.pushLine("* 3 EXISTS")
        await waitUntil { session.recorder.counts.count == 2 }

        XCTAssertEqual(session.recorder.counts, [2, 3])
        XCTAssertFalse(session.connection.sentLines.contains("DONE\r\n"))
    }

    func testExpungeDuringHeaderFetchUpdatesTotal() async throws {
        let session = try await runSession(mode: .totalMessages, lines: Self.examineLines(exists: 3) + [
            "* 1 EXPUNGE", "A0003 OK UID FETCH completed", "+ idling"
        ])
        defer { session.monitor.stop() }

        XCTAssertEqual(session.recorder.counts.last, 2)
    }

    func testUnreadRecountsOnFlagChangeAndRearm() async throws {
        let session = try await runSession(
            mode: .unread, muted: true, idles: 3, lines: Self.examineLines(exists: 10) + [
                "* ESEARCH (TAG \"A0003\") UID COUNT 3", "A0003 OK SEARCH completed",
                "+ idling", "* 1 FETCH (FLAGS (\\Seen))", "A0004 OK IDLE completed",
                "* ESEARCH (TAG \"A0005\") UID COUNT 2", "A0005 OK SEARCH completed",
                "+ idling", "A0006 OK IDLE completed",
                "* ESEARCH (TAG \"A0007\") UID COUNT 1", "A0007 OK SEARCH completed",
                "+ idling"
            ])
        defer { session.monitor.stop() }

        XCTAssertEqual(session.recorder.counts, [3, 2, 1], "sent=\(session.connection.sentLines)")
    }

    func testArrivalDuringUnreadSearchIsFetchedAndRecounted() async throws {
        let session = try await runSession(mode: .unread, idles: 2, lines: Self.examineLines(exists: 3) + [
            "A0003 OK UID FETCH completed",
            "* ESEARCH (TAG \"A0004\") UID COUNT 1", "A0004 OK SEARCH completed",
            "+ idling", "* 4 EXISTS", "A0005 OK IDLE completed",
            "A0006 OK UID FETCH completed",
            "* ESEARCH (TAG \"A0007\") UID COUNT 2", "* 5 EXISTS", "A0007 OK SEARCH completed",
            "A0008 OK UID FETCH completed",
            "* ESEARCH (TAG \"A0009\") UID COUNT 3", "A0009 OK SEARCH completed",
            "+ idling"
        ])
        defer { session.monitor.stop() }

        XCTAssertEqual(session.headerFetchCount, 3, "sent=\(session.connection.sentLines)")
        XCTAssertEqual(session.recorder.counts.last, 3)
    }

    func testFlagChangeDuringUnreadSearchIsRecounted() async throws {
        let session = try await runSession(mode: .unread, muted: true, lines: Self.examineLines(exists: 3) + [
            "* ESEARCH (TAG \"A0003\") UID COUNT 2", "* 1 FETCH (FLAGS (\\Seen))", "A0003 OK SEARCH completed",
            "* ESEARCH (TAG \"A0004\") UID COUNT 1", "A0004 OK SEARCH completed",
            "+ idling"
        ])
        defer { session.monitor.stop() }

        XCTAssertEqual(session.recorder.counts.last, 1, "sent=\(session.connection.sentLines)")
    }

    func testUnreadAndTotalUpdateTogether() async throws {
        let session = try await runSession(
            mode: .unreadAndTotal, muted: true, idles: 3, lines: Self.examineLines(exists: 10) + [
                "* ESEARCH (TAG \"A0003\") UID COUNT 3", "A0003 OK SEARCH completed",
                "+ idling", "* 1 EXPUNGE", "A0004 OK IDLE completed",
                "* ESEARCH (TAG \"A0005\") UID COUNT 3", "A0005 OK SEARCH completed",
                "+ idling", "* 1 FETCH (FLAGS (\\Seen))", "A0006 OK IDLE completed",
                "* ESEARCH (TAG \"A0007\") UID COUNT 2", "A0007 OK SEARCH completed",
                "+ idling"
            ])
        defer { session.monitor.stop() }

        XCTAssertEqual(
            session.recorder.readings,
            [InboxCount(3, total: 10), InboxCount(3, total: 9), InboxCount(2, total: 9)],
            "sent=\(session.connection.sentLines)"
        )
    }

    func testNewMailIsFetchedBeforeCountAndSurvivesItsRejection() async throws {
        let session = try await runSession(mode: .unread, lines: Self.examineLines(exists: 3) + [
            "A0003 OK UID FETCH completed",
            "A0004 NO [UNAVAILABLE] Try again later",
            "+ idling"
        ])
        defer { session.monitor.stop() }

        XCTAssertEqual(session.headerFetchCount, 1, "sent=\(session.connection.sentLines)")
        XCTAssertEqual(session.recorder.counts, [])
    }
}

@MainActor
final class InboxCountStateTests: XCTestCase {
    private struct Fixture {
        let appState: AppState
        let supervisor: AccountSupervisor
        let defaults: UserDefaults
    }

    func testBadgeSumsAccountsAndHidesAtZero() async {
        let fixture = makeAppState()
        let (appState, supervisor) = (fixture.appState, fixture.supervisor)
        for state in appState.accounts {
            supervisor.monitor(state.id, didChangeStatus: .connected, error: nil)
            supervisor.monitor(state.id, didUpdateInboxCount: InboxCount(4), mode: .totalMessages)
        }
        await Task.yield()
        XCTAssertEqual(appState.menuBarBadgeText, "8")
        XCTAssertEqual(MenuContent.accountRowTitle(for: appState.accounts[0]), "a@example.com (4)")

        for state in appState.accounts {
            supervisor.monitor(state.id, didUpdateInboxCount: InboxCount(0), mode: .totalMessages)
        }
        await Task.yield()
        XCTAssertNil(appState.menuBarBadgeText)

        let relaunched = AppState(userDefaults: fixture.defaults, supervisor: supervisor)
        XCTAssertEqual(relaunched.badgeMode, .totalMessages)
        XCTAssertTrue(relaunched.muteNotifications)
    }

    func testUnreadAndTotalStaysVisibleUntilInboxesAreEmpty() async {
        let fixture = makeAppState()
        let (appState, supervisor) = (fixture.appState, fixture.supervisor)
        appState.badgeMode = .unreadAndTotal
        supervisor.reconnectAllTask?.cancel()
        let ids = appState.accounts.map(\.id)
        func update(_ counts: [InboxCount]) async {
            for (id, count) in zip(ids, counts) {
                supervisor.monitor(id, didChangeStatus: .connected, error: nil)
                supervisor.monitor(id, didUpdateInboxCount: count, mode: .unreadAndTotal)
            }
            await Task.yield()
        }

        await update([InboxCount(3, total: 40), InboxCount(0, total: 7)])
        XCTAssertEqual(appState.menuBarBadgeText, "3 (47)")
        XCTAssertEqual(
            appState.accounts.inMenuOrder.map { MenuContent.accountRowTitle(for: $0) },
            ["a@example.com · 3 (40)", "b@example.com · 0 (7)"]
        )

        await update([InboxCount(0, total: 40), InboxCount(0, total: 7)])
        XCTAssertEqual(appState.menuBarBadgeText, "0 (47)")

        await update([InboxCount(0, total: 0), InboxCount(0, total: 0)])
        XCTAssertNil(appState.menuBarBadgeText)

        let relaunched = AppState(userDefaults: fixture.defaults, supervisor: supervisor)
        XCTAssertEqual(relaunched.badgeMode, .unreadAndTotal)
    }

    func testCountFromPreviousModeOrDisabledAccountIsDiscarded() async {
        let fixture = makeAppState()
        let (appState, supervisor) = (fixture.appState, fixture.supervisor)
        let (first, second) = (appState.accounts[0].id, appState.accounts[1].id)
        supervisor.monitor(first, didChangeStatus: .connected, error: nil)
        supervisor.monitor(first, didUpdateInboxCount: InboxCount(50), mode: .totalMessages)
        appState.badgeMode = .unread
        supervisor.setEnabled(false, accountID: second)
        supervisor.monitor(second, didUpdateInboxCount: InboxCount(9), mode: .unread)
        await Task.yield()

        XCTAssertEqual(supervisor.accountStates.map(\.inboxCount), [nil, nil])
    }

    func testTurningCounterOffClearsCountsWithoutReconnecting() async {
        let fixture = makeAppState()
        let (appState, supervisor) = (fixture.appState, fixture.supervisor)
        let id = appState.accounts[0].id
        supervisor.monitor(id, didChangeStatus: .connected, error: nil)
        supervisor.monitor(id, didUpdateInboxCount: InboxCount(7), mode: .totalMessages)
        await Task.yield()
        XCTAssertEqual(appState.menuBarBadgeText, "7")

        appState.badgeMode = .off

        XCTAssertNil(appState.menuBarBadgeText)
        XCTAssertNil(supervisor.reconnectAllTask)
    }

    func testSwitchingCounterReconnects() {
        let fixture = makeAppState()
        defer { fixture.supervisor.reconnectAllTask?.cancel() }

        fixture.appState.badgeMode = .unread

        XCTAssertNotNil(fixture.supervisor.reconnectAllTask)
    }

    /// The next fetch ends the muted period, so it must not wait for new mail.
    func testUnmutingReconnects() {
        let fixture = makeAppState()
        defer { fixture.supervisor.reconnectAllTask?.cancel() }

        fixture.appState.muteNotifications = false

        XCTAssertNotNil(fixture.supervisor.reconnectAllTask)
    }

    func testCountIsHiddenUnlessAccountIsWatching() {
        var state = AccountRuntimeState(
            account: MailAccount(providerID: .gmail, email: "a@example.com"),
            status: .connected,
            inboxCount: InboxCount(3)
        )
        XCTAssertEqual(state.visibleInboxCount, InboxCount(3))

        state.status = .signedOut
        XCTAssertNil(state.visibleInboxCount)

        state.status = .connected
        state.account.isEnabled = false
        XCTAssertNil(state.visibleInboxCount)
    }

    func testCountDoesNotReturnAfterSignInFailure() async {
        let fixture = makeAppState()
        let (appState, supervisor) = (fixture.appState, fixture.supervisor)
        let id = appState.accounts[0].id
        supervisor.monitor(id, didChangeStatus: .connected, error: nil)
        supervisor.monitor(id, didUpdateInboxCount: InboxCount(50), mode: .totalMessages)
        await Task.yield()
        XCTAssertEqual(appState.menuBarBadgeText, "50")

        supervisor.monitor(id, didChangeStatus: .reauthRequired, error: "revoked")
        await Task.yield()
        XCTAssertNil(appState.menuBarBadgeText)

        supervisor.monitor(id, didChangeStatus: .connecting, error: nil)
        await Task.yield()
        XCTAssertNil(appState.menuBarBadgeText)
    }

    func testUnmutingMarksDisabledAccounts() {
        let account = MailAccount(providerID: .gmail, email: "off@example.com", isEnabled: false)
        let fixture = makeAppState(accounts: [account])

        fixture.appState.muteNotifications = false

        XCTAssertNotNil(CheckpointStore(accountID: account.id, userDefaults: fixture.defaults).mutedUntil)
    }

    private func makeAppState(
        accounts: [MailAccount] = ["a@example.com", "b@example.com"].map { MailAccount(providerID: .gmail, email: $0) }
    ) -> Fixture {
        let suiteName = "mailbell.InboxCountStateTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: suiteName) }
        let store = AccountStore(userDefaults: defaults, migrateLegacySecrets: false)
        store.saveAccounts(accounts)
        let supervisor = AccountSupervisor(
            configProvider: { OAuthConfig(clientID: "cid", clientSecret: nil) },
            accountStore: store,
            userDefaults: defaults
        )
        let appState = AppState(userDefaults: defaults, supervisor: supervisor)
        appState.badgeMode = .totalMessages
        appState.muteNotifications = true
        supervisor.reconnectAllTask?.cancel()
        supervisor.reconnectAllTask = nil
        return Fixture(appState: appState, supervisor: supervisor, defaults: defaults)
    }
}

private extension InboxCountTests {
    struct Session {
        let connection: HoldingScriptedConnection
        let recorder: InboxCountRecorder
        let monitor: MailMonitor

        var headerFetchCount: Int {
            connection.sentLines.filter { $0.contains("UID FETCH") }.count
        }
    }

    static func examineLines(exists: Int) -> [String] {
        [
            "* OK Gimap ready", "A0001 OK authenticated",
            "* \(exists) EXISTS", "* OK [UIDVALIDITY 20] UIDs valid", "* OK [UIDNEXT 50] Predicted next UID",
            "A0002 OK [READ-ONLY] EXAMINE completed"
        ]
    }

    /// Runs a scripted session until the monitor has entered IDLE `idles` times.
    func runSession(
        mode: MenuBarBadgeMode, muted: Bool = false, idles: Int = 1, lines: [String]
    ) async throws -> Session {
        let suiteName = "mailbell.InboxCountTests.\(UUID().uuidString)"
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: suiteName) }
        let config = OAuthConfig(clientID: "cid", clientSecret: nil)
        let account = MailAccount(providerID: .gmail, email: "count@example.com")
        let store = TokenStore(accountID: account.id, keychain: TestMemoryKeychain().client)
        try store.save(tokens: GoogleTokens(
            accessToken: "valid-token", refreshToken: "refresh-1", expiresAt: Date().addingTimeInterval(3600)))

        let idled = expectation(description: "entered IDLE \(idles)x")
        idled.expectedFulfillmentCount = idles
        idled.assertForOverFulfill = false
        let connection = HoldingScriptedConnection(lines: lines, onSend: { line in
            if line.hasSuffix(" IDLE") { idled.fulfill() }
        })
        let recorder = InboxCountRecorder()
        let monitor = MailMonitor(
            account: account,
            config: config,
            userDefaults: UserDefaults(suiteName: suiteName)!,
            badgeMode: mode,
            muteNotifications: muted,
            tokenProvider: AccountTokenProvider(
                accountID: account.id, providerID: .gmail, config: config, tokenStore: store),
            clientFactory: { IMAPClient(connection: connection) },
            idleTimeoutProvider: { 300 },
            notifier: { _, _, _ in .posted }
        )
        monitor.delegate = recorder
        monitor.start()
        await fulfillment(of: [idled], timeout: 3)
        return Session(connection: connection, recorder: recorder, monitor: monitor)
    }

    func waitUntil(timeout: TimeInterval = 2, condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
    }
}

private final class InboxCountRecorder: MailMonitorDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [InboxCount] = []

    var counts: [Int] {
        readings.map(\.value)
    }

    var readings: [InboxCount] {
        lock.withLock { recorded }
    }

    func monitor(_: UUID, didChangeStatus _: MonitorStatus, error _: String?) {}

    func monitor(_: UUID, didUpdateInboxCount count: InboxCount?, mode _: MenuBarBadgeMode) {
        guard let count else { return }
        lock.withLock { recorded.append(count) }
    }
}
