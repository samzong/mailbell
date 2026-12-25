import Foundation
@testable import mailbell
import XCTest

final class MailMonitorDeliveryAndAuthTests: XCTestCase {
    func testClassifyAuthFailureSeparatesTemporaryErrorsFromCredentialErrors() {
        XCTAssertEqual(
            IMAPClient.classifyAuthFailure(
                tag: "A0001",
                line: "A0001 NO [UNAVAILABLE] Temporary System Error",
                sawSASLErrorChallenge: false
            ),
            .authUnavailable("A0001 NO [UNAVAILABLE] Temporary System Error")
        )
        XCTAssertEqual(
            IMAPClient.classifyAuthFailure(
                tag: "A0001",
                line: "A0001 NO [SERVERBUG] Internal error",
                sawSASLErrorChallenge: true
            ),
            .authUnavailable("A0001 NO [SERVERBUG] Internal error")
        )
        XCTAssertEqual(
            IMAPClient.classifyAuthFailure(
                tag: "A0001",
                line: "A0001 NO [AUTHENTICATIONFAILED] Invalid credentials",
                sawSASLErrorChallenge: false
            ),
            .authFailed("A0001 NO [AUTHENTICATIONFAILED] Invalid credentials")
        )
        XCTAssertEqual(
            IMAPClient.classifyAuthFailure(
                tag: "A0001",
                line: "A0001 NO [EXPIRED] Token expired",
                sawSASLErrorChallenge: false
            ),
            .authFailed("A0001 NO [EXPIRED] Token expired")
        )
    }

    func testTemporaryAuthUnavailableRetriesWithBackoffInsteadOfReauthRequired() async throws {
        let (defaults, cleanup) = makeIsolatedDefaults()
        defer { cleanup() }

        let account = MailAccount(providerID: .gmail, email: "temp-fail@example.com")
        let refreshCalls = AtomicCounter()
        let provider = try makeValidTokenProvider(account: account, refreshCounter: refreshCalls)

        let attemptCounter = AtomicCounter()
        let connected = expectation(description: "monitor connects on third attempt")
        let recorder = StatusHistoryRecorder { status in
            if status == .connected { connected.fulfill() }
        }

        let monitor = MailMonitor(
            account: account,
            config: OAuthConfig(clientID: "cid", clientSecret: nil),
            userDefaults: defaults,
            tokenProvider: provider,
            clientFactory: {
                let attempt = attemptCounter.next()
                return IMAPClient(connection: HoldingScriptedConnection(
                    lines: attempt <= 2 ? Self.unavailableAuthLines : Self.emptyIdleLines
                ))
            },
            idleTimeoutProvider: { 300 },
            backoffDelayProvider: { _ in 0.01 }
        )
        monitor.delegate = recorder

        monitor.start()
        defer { monitor.stop() }

        await fulfillment(of: [connected], timeout: 3)
        XCTAssertEqual(refreshCalls.value, 0, "Temporary [UNAVAILABLE] must not trigger forced token refresh")
        XCTAssertFalse(recorder.statuses.contains(.reauthRequired))
        XCTAssertTrue(recorder.statuses.contains(.reconnecting))
        withExtendedLifetime(recorder) {}
    }

    func testSleepDuringNotificationDeliveryAdvancesCheckpointAndPreventsDuplicateOnWake() async throws {
        let (defaults, cleanup) = makeIsolatedDefaults()
        defer { cleanup() }

        let account = MailAccount(providerID: .gmail, email: "sleep-notify@example.com")
        seedCheckpoint(accountID: account.id, defaults: defaults, uidValidity: 10, lastSeenUID: 8)

        let firstConn = HoldingScriptedConnection(lines: Self.uid9FetchLines)
        let secondConn = HoldingScriptedConnection(lines: Self.uid9AlreadySeenLines)
        let attemptCounter = AtomicCounter()
        let notifyGate = AsyncGate()
        let deliveredUIDs = DeliveredUIDRecorder()
        let wakeConnected = expectation(description: "wake run connects")
        let recorder = StatusHistoryRecorder { status in
            if status == .connected, attemptCounter.value >= 2 { wakeConnected.fulfill() }
        }

        let monitor = MailMonitor(
            account: account,
            config: OAuthConfig(clientID: "cid", clientSecret: nil),
            userDefaults: defaults,
            tokenProvider: try makeValidTokenProvider(account: account),
            clientFactory: { IMAPClient(connection: attemptCounter.next() == 1 ? firstConn : secondConn) },
            idleTimeoutProvider: { 300 },
            notifier: { notification, _, _ in
                guard case let .message(header) = notification else { return .muted }
                deliveredUIDs.record(header.uid)
                if header.uid == 9 { await notifyGate.wait() }
                return .posted
            }
        )
        monitor.delegate = recorder

        monitor.start()
        defer { monitor.stop() }

        await notifyGate.waitUntilEntered()
        monitor.suspendForSleep()
        await notifyGate.release()

        await waitUntil { CheckpointStore(accountID: account.id, userDefaults: defaults).lastSeenUID == 9 }
        XCTAssertEqual(CheckpointStore(accountID: account.id, userDefaults: defaults).lastSeenUID, 9)

        monitor.start()
        await fulfillment(of: [wakeConnected], timeout: 3)
        await waitUntil { secondConn.sentLines.contains(where: { $0.contains("UID FETCH") }) }

        XCTAssertTrue(secondConn.sentLines.contains(where: { $0.contains("UID FETCH 10:*") }))
        XCTAssertEqual(deliveredUIDs.uids, [9], "UID 9 must not be notified twice across sleep/wake")
        withExtendedLifetime(recorder) {}
    }

    func testClearSessionDuringNotificationDeliveryDoesNotResurrectCheckpoint() async throws {
        let (defaults, cleanup) = makeIsolatedDefaults()
        defer { cleanup() }

        let account = MailAccount(providerID: .gmail, email: "clear-notify@example.com")
        seedCheckpoint(accountID: account.id, defaults: defaults, uidValidity: 10, lastSeenUID: 8)

        let conn = HoldingScriptedConnection(lines: Self.uid9FetchLines)
        let notifyGate = AsyncGate()
        let monitor = MailMonitor(
            account: account,
            config: OAuthConfig(clientID: "cid", clientSecret: nil),
            userDefaults: defaults,
            tokenProvider: try makeValidTokenProvider(account: account),
            clientFactory: { IMAPClient(connection: conn) },
            idleTimeoutProvider: { 300 },
            notifier: { _, _, _ in
                await notifyGate.wait()
                return .posted
            }
        )

        monitor.start()
        await notifyGate.waitUntilEntered()
        monitor.stop(clearSession: true)
        await notifyGate.release()
        try await Task.sleep(nanoseconds: 50_000_000)

        let updated = CheckpointStore(accountID: account.id, userDefaults: defaults)
        XCTAssertEqual(updated.storedUIDValidity, 0)
        XCTAssertEqual(updated.lastSeenUID, 0)
    }

    func testArrivalBeforeIdleContinuationIsFetched() async throws {
        let (defaults, cleanup) = makeIsolatedDefaults()
        defer { cleanup() }
        let account = MailAccount(providerID: .gmail, email: "early@example.com")
        seedCheckpoint(accountID: account.id, defaults: defaults, uidValidity: 10, lastSeenUID: 9)
        let connection = HoldingScriptedConnection(
            lines: Self.uid9AlreadySeenLines.dropLast() + ["* 10 EXISTS", "+ idling"]
        )
        let monitor = MailMonitor(
            account: account,
            config: OAuthConfig(clientID: "cid", clientSecret: nil),
            userDefaults: defaults,
            tokenProvider: try makeValidTokenProvider(account: account),
            clientFactory: { IMAPClient(connection: connection) },
            idleTimeoutProvider: { 300 },
            backoffDelayProvider: { _ in 0.01 },
            notifier: { _, _, _ in .posted }
        )
        monitor.start()
        defer { monitor.stop() }

        await waitUntil { connection.sentLines.contains("DONE\r\n") }
        connection.pushLine("A0004 OK IDLE terminated")
        await waitUntil { connection.sentLines.contains { $0.hasPrefix("A0005 UID FETCH 10:*") } }

        XCTAssertEqual(
            connection.sentLines.dropFirst(3).map { String($0.prefix(20)) },
            ["A0004 IDLE", "DONE\r\n", "A0005 UID FETCH 10:*"]
        )
    }

    func testBackoffGrowsUntilServerAcceptsIdle() async throws {
        let refused = Array(Self.uid9AlreadySeenLines.prefix(6)) + ["A0003 NO [OVERQUOTA] Bandwidth limit exceeded"]
        let refusedCaps = try await backoffCaps(count: 3, lines: refused)
        XCTAssertEqual(refusedCaps, [1, 2, 4])

        let refusedIdle = Array(Self.uid9AlreadySeenLines.dropLast()) + ["A0004 NO IDLE refused"]
        let refusedIdleCaps = try await backoffCaps(count: 3, lines: refusedIdle)
        XCTAssertEqual(refusedIdleCaps, [1, 2, 4])

        let droppedCaps = try await backoffCaps(count: 3, lines: Self.uid9AlreadySeenLines + ["A0004 NO dropped"])
        XCTAssertEqual(droppedCaps, [1, 1, 1])
    }
}

private extension MailMonitorDeliveryAndAuthTests {
    static let unavailableAuthLines = [
        "* OK Gimap ready",
        "A0001 NO [UNAVAILABLE] Temporary System Error"
    ]

    static let emptyIdleLines = [
        "* OK Gimap ready",
        "A0001 OK authenticated",
        "* 1 EXISTS",
        "* OK [UIDVALIDITY 10] UIDs valid",
        "* OK [UIDNEXT 2] Predicted next UID",
        "A0002 OK [READ-ONLY] EXAMINE completed",
        "A0003 OK UID FETCH completed",
        "+ idling"
    ]

    static let uid9FetchLines = [
        "* OK Gimap ready",
        "A0001 OK authenticated",
        "* 9 EXISTS",
        "* OK [UIDVALIDITY 10] UIDs valid",
        "* OK [UIDNEXT 10] Predicted next UID",
        "A0002 OK [READ-ONLY] EXAMINE completed",
        "* 9 FETCH (UID 9 X-GM-THRID 100 BODY[HEADER.FIELDS (FROM SUBJECT MESSAGE-ID)] {44}",
        "From: a@example.com\r\nSubject: Hi\r\n\r\n)",
        "A0003 OK UID FETCH completed",
        "+ idling"
    ]

    static let uid9AlreadySeenLines = [
        "* OK Gimap ready",
        "A0001 OK authenticated",
        "* 9 EXISTS",
        "* OK [UIDVALIDITY 10] UIDs valid",
        "* OK [UIDNEXT 10] Predicted next UID",
        "A0002 OK [READ-ONLY] EXAMINE completed",
        "A0003 OK UID FETCH completed",
        "+ idling"
    ]

    /// The first `count` backoff caps when every connection replays `lines`.
    func backoffCaps(count: Int, lines: [String]) async throws -> [TimeInterval] {
        let (defaults, cleanup) = makeIsolatedDefaults()
        defer { cleanup() }
        let account = MailAccount(providerID: .gmail, email: "backoff@example.com")
        seedCheckpoint(accountID: account.id, defaults: defaults, uidValidity: 10, lastSeenUID: 8)
        let caps = BackoffCapRecorder()
        let monitor = MailMonitor(
            account: account,
            config: OAuthConfig(clientID: "cid", clientSecret: nil),
            userDefaults: defaults,
            tokenProvider: try makeValidTokenProvider(account: account),
            clientFactory: { IMAPClient(connection: HoldingScriptedConnection(lines: lines)) },
            idleTimeoutProvider: { 300 },
            backoffDelayProvider: { cap in
                caps.record(cap)
                return 0.001
            },
            notifier: { _, _, _ in .posted }
        )
        monitor.start()
        defer { monitor.stop() }
        await waitUntil { caps.values.count >= count }
        return Array(caps.values.prefix(count))
    }

    func makeIsolatedDefaults() -> (UserDefaults, () -> Void) {
        let suiteName = "mailbell.MailMonitorDeliveryAndAuthTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        return (defaults, { defaults.removePersistentDomain(forName: suiteName) })
    }

    func seedCheckpoint(accountID: UUID, defaults: UserDefaults, uidValidity: Int, lastSeenUID: Int) {
        var checkpoint = CheckpointStore(accountID: accountID, userDefaults: defaults)
        checkpoint.storedUIDValidity = uidValidity
        checkpoint.lastSeenUID = lastSeenUID
    }

    func makeValidTokenProvider(
        account: MailAccount,
        refreshCounter: AtomicCounter? = nil
    ) throws -> AccountTokenProvider {
        let backend = TestMemoryKeychain()
        let store = TokenStore(accountID: account.id, keychain: backend.client)
        try store.save(tokens: GoogleTokens(
            accessToken: "valid-access",
            refreshToken: "durable-refresh",
            expiresAt: Date().addingTimeInterval(3600)
        ))
        return AccountTokenProvider(
            accountID: account.id,
            providerID: .gmail,
            config: OAuthConfig(clientID: "cid", clientSecret: nil),
            tokenStore: store,
            refreshOperation: { refreshToken in
                refreshCounter?.increment()
                return GoogleTokens(
                    accessToken: "refreshed-access",
                    refreshToken: refreshToken,
                    expiresAt: Date().addingTimeInterval(3600)
                )
            }
        )
    }

    func waitUntil(timeout: TimeInterval = 2, condition: @escaping () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
    }
}

private extension AtomicCounter {
    func next() -> Int {
        increment()
        return value
    }
}

private final class DeliveredUIDRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Int] = []

    var uids: [Int] {
        lock.withLock { values }
    }

    func record(_ uid: Int) {
        lock.withLock { values.append(uid) }
    }
}

private final class BackoffCapRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [TimeInterval] = []

    var values: [TimeInterval] {
        lock.withLock { recorded }
    }

    func record(_ cap: TimeInterval) {
        lock.withLock { recorded.append(cap) }
    }
}
