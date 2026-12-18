@testable import mailbell
import Foundation
import XCTest

final class MailMonitorResilienceTests: XCTestCase {
    func testStoppedRunGenerationPublishesNoFurtherStatus() async throws {
        let backend = TestMemoryKeychain()
        let account = MailAccount(providerID: .gmail, email: "retired@example.com")
        let store = TokenStore(accountID: account.id, keychain: backend.client)
        try store.save(tokens: GoogleTokens(
            accessToken: "expired",
            refreshToken: "refresh-1",
            expiresAt: .distantPast
        ))

        let gate = AsyncGate()
        let provider = AccountTokenProvider(
            accountID: account.id,
            providerID: .gmail,
            config: OAuthConfig(clientID: "cid", clientSecret: nil),
            tokenStore: store,
            refreshOperation: { refreshToken in
                await gate.wait()
                return GoogleTokens(
                    accessToken: "fresh",
                    refreshToken: refreshToken,
                    expiresAt: Date().addingTimeInterval(3600)
                )
            }
        )

        let monitor = MailMonitor(
            account: account,
            config: OAuthConfig(clientID: "cid", clientSecret: nil),
            tokenProvider: provider
        )
        let recorder = StatusHistoryRecorder()
        monitor.delegate = recorder

        monitor.start()
        let firstGeneration = monitor.currentRunGeneration
        await gate.waitUntilEntered()

        monitor.stop()
        XCTAssertFalse(monitor.isCurrentRun(firstGeneration))
        let countAtStop = recorder.statuses.count
        XCTAssertEqual(recorder.statuses.last, .signedOut)

        await gate.release()
        try await Task.sleep(nanoseconds: 50_000_000)

        XCTAssertEqual(recorder.statuses.count, countAtStop)
        withExtendedLifetime(recorder) {}
    }

    func testRestartSupersedesSuspendedRunGeneration() async throws {
        let backend = TestMemoryKeychain()
        let account = MailAccount(providerID: .gmail, email: "restart@example.com")
        let store = TokenStore(accountID: account.id, keychain: backend.client)
        try store.save(tokens: GoogleTokens(
            accessToken: "expired",
            refreshToken: "refresh-1",
            expiresAt: .distantPast
        ))

        let gate = AsyncGate()
        let provider = AccountTokenProvider(
            accountID: account.id,
            providerID: .gmail,
            config: OAuthConfig(clientID: "cid", clientSecret: nil),
            tokenStore: store,
            refreshOperation: { refreshToken in
                await gate.wait()
                return GoogleTokens(
                    accessToken: "fresh",
                    refreshToken: refreshToken,
                    expiresAt: Date().addingTimeInterval(3600)
                )
            }
        )

        let monitor = MailMonitor(
            account: account,
            config: OAuthConfig(clientID: "cid", clientSecret: nil),
            tokenProvider: provider
        )
        monitor.start()
        let first = monitor.currentRunGeneration
        await gate.waitUntilEntered()

        monitor.start()
        let second = monitor.currentRunGeneration

        XCTAssertNotEqual(first, second)
        XCTAssertFalse(monitor.isCurrentRun(first))
        XCTAssertTrue(monitor.isCurrentRun(second))

        monitor.stop()
        await gate.release()
    }

    func testAuthFailedTriggersSingleRefreshAndConnectsReadOnly() async throws {
        let account = MailAccount(providerID: .gmail, email: "refresh@example.com")
        let refreshCalls = AtomicCounter()
        let provider = try makeTokenProvider(account: account, accessToken: "stale-token") { refreshToken in
            refreshCalls.increment()
            return GoogleTokens(
                accessToken: "fresh-token",
                refreshToken: refreshToken,
                expiresAt: Date().addingTimeInterval(3600)
            )
        }

        let transport = HoldingScriptedConnection(lines: [
            "* OK Gimap ready",
            "A0001 NO [AUTHENTICATIONFAILED] Invalid credentials",
            "A0002 OK authenticated",
            "* 3 EXISTS",
            "* OK [UIDVALIDITY 42] UIDs valid",
            "* OK [UIDNEXT 10] Predicted next UID",
            "A0003 OK [READ-ONLY] EXAMINE completed",
            "A0004 OK FETCH completed",
            "+ idling"
        ])

        let connected = expectation(description: "monitor connects after single forced refresh")
        let recorder = StatusHistoryRecorder { status in
            if status == .connected { connected.fulfill() }
        }
        let monitor = MailMonitor(
            account: account,
            config: OAuthConfig(clientID: "cid", clientSecret: nil),
            tokenProvider: provider,
            clientFactory: { IMAPClient(connection: transport) },
            idleTimeoutProvider: { 60 }
        )
        monitor.delegate = recorder

        monitor.start()
        defer { monitor.stop() }

        await fulfillment(of: [connected], timeout: 3)
        XCTAssertEqual(refreshCalls.value, 1)
        XCTAssertTrue(transport.sentLines.contains("A0003 EXAMINE INBOX"))
        withExtendedLifetime(recorder) {}
    }

    private func makeTokenProvider(
        account: MailAccount,
        accessToken: String,
        expiresAt: Date = Date().addingTimeInterval(3600),
        refreshOperation: @escaping AccountTokenProvider.RefreshOperation
    ) throws -> AccountTokenProvider {
        let backend = TestMemoryKeychain()
        let store = TokenStore(accountID: account.id, keychain: backend.client)
        try store.save(tokens: GoogleTokens(
            accessToken: accessToken,
            refreshToken: "refresh-1",
            expiresAt: expiresAt
        ))
        return AccountTokenProvider(
            accountID: account.id,
            providerID: .gmail,
            config: OAuthConfig(clientID: "cid", clientSecret: nil),
            tokenStore: store,
            refreshOperation: refreshOperation
        )
    }

    func testPersistentAuthFailedAfterRefreshRoutesToReauthRequired() async throws {
        let backend = TestMemoryKeychain()
        let account = MailAccount(providerID: .gmail, email: "revoked@example.com")
        let store = TokenStore(accountID: account.id, keychain: backend.client)
        try store.save(tokens: GoogleTokens(
            accessToken: "stale-token",
            refreshToken: "refresh-1",
            expiresAt: Date().addingTimeInterval(3600)
        ))

        let provider = AccountTokenProvider(
            accountID: account.id,
            providerID: .gmail,
            config: OAuthConfig(clientID: "cid", clientSecret: nil),
            tokenStore: store,
            refreshOperation: { refreshToken in
                GoogleTokens(
                    accessToken: "still-rejected",
                    refreshToken: refreshToken,
                    expiresAt: Date().addingTimeInterval(3600)
                )
            }
        )

        let transport = HoldingScriptedConnection(lines: [
            "* OK Gimap ready",
            "A0001 NO [AUTHENTICATIONFAILED] Invalid credentials",
            "A0002 NO [AUTHENTICATIONFAILED] Still rejected"
        ])

        let reauth = expectation(description: "monitor enters reauthRequired")
        let recorder = StatusHistoryRecorder { status in
            if status == .reauthRequired {
                reauth.fulfill()
            }
        }
        let monitor = MailMonitor(
            account: account,
            config: OAuthConfig(clientID: "cid", clientSecret: nil),
            tokenProvider: provider,
            clientFactory: { IMAPClient(connection: transport) }
        )
        monitor.delegate = recorder

        monitor.start()
        defer { monitor.stop() }

        await fulfillment(of: [reauth], timeout: 3)
        XCTAssertEqual(recorder.statuses.last, .reauthRequired)
        withExtendedLifetime(recorder) {}
    }

    func testDefaultIdleTimeoutRangeStaysBelowRFC2177Limit() {
        XCTAssertGreaterThanOrEqual(MailMonitor.defaultIdleTimeoutRange.lowerBound, 20 * 60)
        XCTAssertLessThan(MailMonitor.defaultIdleTimeoutRange.upperBound, 29 * 60)
    }
}

actor AsyncGate {
    private var entered = false
    private var released = false
    private var enterWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseWaiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        entered = true
        let waiters = enterWaiters
        enterWaiters.removeAll()
        for waiter in waiters { waiter.resume() }

        guard !released else { return }
        await withCheckedContinuation { cont in
            releaseWaiters.append(cont)
        }
    }

    func waitUntilEntered() async {
        guard !entered else { return }
        await withCheckedContinuation { cont in
            enterWaiters.append(cont)
        }
    }

    func release() {
        released = true
        let waiters = releaseWaiters
        releaseWaiters.removeAll()
        for waiter in waiters { waiter.resume() }
    }
}

final class StatusHistoryRecorder: MailMonitorDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [MonitorStatus] = []
    private let onStatus: (@Sendable (MonitorStatus) -> Void)?

    init(onStatus: (@Sendable (MonitorStatus) -> Void)? = nil) {
        self.onStatus = onStatus
    }

    var statuses: [MonitorStatus] {
        lock.withLock { recorded }
    }

    func monitor(_: UUID, didChangeStatus status: MonitorStatus, error _: String?) {
        lock.withLock { recorded.append(status) }
        onStatus?(status)
    }

    func monitor(_: UUID, didNotify _: MessageHeader, result _: NotificationPostResult) {}
}

/// Replays `lines`, then holds `readLine()` open until `cancel()` fires (like an active IDLE).
final class HoldingScriptedConnection: IMAPClientTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String]
    private var _sentLines: [String] = []
    private var pendingRead: CheckedContinuation<String, Error>?
    private var cancelled = false
    private let onSend: (@Sendable (String) -> Void)?

    init(lines: [String], onSend: (@Sendable (String) -> Void)? = nil) {
        self.lines = lines
        self.onSend = onSend
    }

    var sentLines: [String] {
        lock.withLock { _sentLines }
    }

    func pushLine(_ line: String) {
        let cont: CheckedContinuation<String, Error>? = lock.withLock {
            if let pending = pendingRead {
                pendingRead = nil
                return pending
            }
            lines.append(line)
            return nil
        }
        cont?.resume(returning: line)
    }

    func connect() async throws {}

    func cancel() {
        let cont: CheckedContinuation<String, Error>? = lock.withLock {
            cancelled = true
            let pending = pendingRead
            pendingRead = nil
            return pending
        }
        cont?.resume(throwing: IMAPConnection.ConnectionError.closed)
    }

    func send(_ line: String) async throws {
        lock.withLock { _sentLines.append(line) }
        onSend?(line)
    }

    func sendRaw(_ text: String) async throws {
        lock.withLock { _sentLines.append(text) }
    }

    func readLine() async throws -> String {
        if let line = try nextLine() {
            return line
        }
        return try await withCheckedThrowingContinuation { cont in
            let ready: Result<String, Error>? = lock.withLock {
                if !lines.isEmpty { return .success(lines.removeFirst()) }
                if cancelled { return .failure(IMAPConnection.ConnectionError.closed) }
                pendingRead = cont
                return nil
            }
            if let ready { cont.resume(with: ready) }
        }
    }

    private func nextLine() throws -> String? {
        try lock.withLock {
            if !lines.isEmpty { return lines.removeFirst() }
            if cancelled { throw IMAPConnection.ConnectionError.closed }
            return nil
        }
    }

    func readBytes(_: Int) async throws -> Data {
        Data()
    }
}
