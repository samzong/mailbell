import Foundation
@testable import mailbell
import XCTest

final class AccountTokenProviderTests: XCTestCase {
    func testCoalescesConcurrentRefreshRequestsIntoSingleNetworkCall() async throws {
        let backend = TestMemoryKeychain()
        let accountID = UUID()
        let store = TokenStore(accountID: accountID, keychain: backend.client)
        try store.save(tokens: GoogleTokens(
            accessToken: "expired-access",
            refreshToken: "durable-refresh",
            expiresAt: .distantPast
        ))

        let refreshCalls = AtomicCounter()
        let provider = AccountTokenProvider(
            accountID: accountID,
            providerID: .gmail,
            config: OAuthConfig(clientID: "cid", clientSecret: nil),
            tokenStore: store,
            refreshOperation: { refreshToken in
                refreshCalls.increment()
                try await Task.sleep(nanoseconds: 50_000_000)
                return GoogleTokens(
                    accessToken: "fresh-access",
                    refreshToken: refreshToken,
                    expiresAt: Date().addingTimeInterval(3600)
                )
            }
        )

        let results = try await withThrowingTaskGroup(of: String.self) { group in
            for _ in 0 ..< 5 {
                group.addTask { try await provider.validAccessToken() }
            }
            var collected: [String] = []
            for try await token in group {
                collected.append(token)
            }
            return collected
        }

        XCTAssertEqual(refreshCalls.value, 1)
        XCTAssertEqual(results, Array(repeating: "fresh-access", count: 5))
    }

    func testReturnsCachedAccessTokenWithoutRefreshing() async throws {
        let backend = TestMemoryKeychain()
        let accountID = UUID()
        let store = TokenStore(accountID: accountID, keychain: backend.client)
        try store.save(tokens: GoogleTokens(
            accessToken: "valid-access",
            refreshToken: "durable-refresh",
            expiresAt: Date().addingTimeInterval(3600)
        ))

        let refreshCalls = AtomicCounter()
        let provider = AccountTokenProvider(
            accountID: accountID,
            providerID: .gmail,
            config: OAuthConfig(clientID: "cid", clientSecret: nil),
            tokenStore: store,
            refreshOperation: { _ in
                refreshCalls.increment()
                return GoogleTokens(accessToken: "unused", refreshToken: "r", expiresAt: .distantFuture)
            }
        )

        let token = try await provider.validAccessToken()

        XCTAssertEqual(token, "valid-access")
        XCTAssertEqual(refreshCalls.value, 0)
    }

    func testForceRefreshBypassesValidCachedAccessToken() async throws {
        let backend = TestMemoryKeychain()
        let accountID = UUID()
        let store = TokenStore(accountID: accountID, keychain: backend.client)
        try store.save(tokens: GoogleTokens(
            accessToken: "stale-on-server",
            refreshToken: "durable-refresh",
            expiresAt: Date().addingTimeInterval(3600)
        ))

        let provider = AccountTokenProvider(
            accountID: accountID,
            providerID: .gmail,
            config: OAuthConfig(clientID: "cid", clientSecret: nil),
            tokenStore: store,
            refreshOperation: { refreshToken in
                GoogleTokens(
                    accessToken: "forced-fresh",
                    refreshToken: refreshToken,
                    expiresAt: Date().addingTimeInterval(3600)
                )
            }
        )

        let token = try await provider.forceRefreshAccessToken()

        XCTAssertEqual(token, "forced-fresh")
        XCTAssertEqual(try store.loadTokens()?.accessToken, "forced-fresh")
    }

    func testInFlightRefreshDoesNotRestoreCredentialsAfterClear() async throws {
        let backend = TestMemoryKeychain()
        let accountID = UUID()
        let store = TokenStore(accountID: accountID, keychain: backend.client)
        try store.save(tokens: GoogleTokens(
            accessToken: "expired-access",
            refreshToken: "old-refresh",
            expiresAt: .distantPast
        ))

        let gate = AsyncGate()
        let provider = AccountTokenProvider(
            accountID: accountID,
            providerID: .gmail,
            config: OAuthConfig(clientID: "cid", clientSecret: nil),
            tokenStore: store,
            refreshOperation: { refreshToken in
                await gate.wait()
                return GoogleTokens(
                    accessToken: "stale-refreshed-access",
                    refreshToken: refreshToken,
                    expiresAt: Date().addingTimeInterval(3600)
                )
            }
        )

        let refreshTask = Task { try await provider.validAccessToken() }
        await gate.waitUntilEntered()

        // Simulate removing the account while refresh is in flight.
        provider.clear()
        await gate.release()

        do {
            _ = try await refreshTask.value
            XCTFail("Expected noRefreshToken after session removal")
        } catch let error as OAuthClient.OAuthError {
            XCTAssertEqual(error, .noRefreshToken)
        }
        XCTAssertFalse(try store.hasStoredSession(), "In-flight refresh must not restore removed credentials")
    }

    func testInFlightRefreshDoesNotOverwriteNewSignInSession() async throws {
        let backend = TestMemoryKeychain()
        let accountID = UUID()
        let store = TokenStore(accountID: accountID, keychain: backend.client)
        try store.save(tokens: GoogleTokens(
            accessToken: "expired-access",
            refreshToken: "old-refresh",
            expiresAt: .distantPast
        ))

        let gate = AsyncGate()
        let provider = AccountTokenProvider(
            accountID: accountID,
            providerID: .gmail,
            config: OAuthConfig(clientID: "cid", clientSecret: nil),
            tokenStore: store,
            refreshOperation: { refreshToken in
                await gate.wait()
                return GoogleTokens(
                    accessToken: "stale-refreshed-access",
                    refreshToken: refreshToken,
                    expiresAt: Date().addingTimeInterval(3600)
                )
            }
        )

        let refreshTask = Task { try await provider.validAccessToken() }
        await gate.waitUntilEntered()

        // Simulate user completing a fresh sign-in while the older refresh is in flight.
        let newSignIn = GoogleTokens(
            accessToken: "new-signin-access",
            refreshToken: "new-signin-refresh",
            expiresAt: Date().addingTimeInterval(3600)
        )
        try store.save(tokens: newSignIn)
        await gate.release()

        let returnedToken = try await refreshTask.value
        XCTAssertEqual(returnedToken, "new-signin-access")

        let persisted = try store.loadTokens()
        XCTAssertEqual(persisted?.accessToken, "new-signin-access")
        XCTAssertEqual(persisted?.refreshToken, "new-signin-refresh")
    }

    func testFailedLegacyUpgradeStillRefreshesSession() async throws {
        let (backend, store) = try makeLegacySession()
        backend.failNextSet = true
        let provider = makeProvider(store: store)

        let token = try await provider.validAccessToken()

        XCTAssertEqual(token, "fresh-access")
        XCTAssertEqual(try store.loadTokens()?.accessToken, "fresh-access")
        XCTAssertEqual(try store.loadTokens()?.refreshToken, "legacy-refresh")
        XCTAssertEqual(backend.keyKinds, ["session"])
    }

    func testLegacySessionSurvivesKeychainWritesThatKeepFailing() async throws {
        let (backend, store) = try makeLegacySession()
        backend.failEverySet = true
        let provider = makeProvider(store: store)

        do {
            _ = try await provider.validAccessToken()
            XCTFail("Expected the Keychain error")
        } catch {
            XCTAssertEqual(error as? Keychain.KeychainError, .unexpectedStatus(errSecIO))
        }
        XCTAssertEqual(backend.keyKinds, ["refreshToken"])
    }

    func testRemovingAccountDuringLegacyRefreshDoesNotRestoreSession() async throws {
        let (backend, store) = try makeLegacySession()
        backend.failNextSet = true
        let gate = AsyncGate()
        let provider = makeProvider(store: store, gate: gate)

        let refreshTask = Task { try await provider.validAccessToken() }
        await gate.waitUntilEntered()
        store.clear()
        await gate.release()

        let result = await refreshTask.result
        XCTAssertThrowsError(try result.get())
        XCTAssertEqual(backend.keyKinds, [])
    }

    func testSignInDuringLegacyRefreshWins() async throws {
        let (backend, store) = try makeLegacySession()
        backend.failNextSet = true
        let gate = AsyncGate()
        let provider = makeProvider(store: store, gate: gate)

        let refreshTask = Task { try await provider.validAccessToken() }
        await gate.waitUntilEntered()
        try store.save(tokens: GoogleTokens(
            accessToken: "new-signin-access",
            refreshToken: "new-signin-refresh",
            expiresAt: Date().addingTimeInterval(3600)
        ))
        await gate.release()

        let token = try await refreshTask.value
        XCTAssertEqual(token, "new-signin-access")
        XCTAssertEqual(try store.loadTokens()?.refreshToken, "new-signin-refresh")
        XCTAssertEqual(backend.keyKinds, ["session"])
    }

    /// A session stored only as the legacy per-account refresh token.
    private func makeLegacySession() throws -> (TestMemoryKeychain, TokenStore) {
        let backend = TestMemoryKeychain()
        let accountID = UUID()
        try backend.client.set("legacy-refresh", "mailbell.account.\(accountID.uuidString).gmail.refreshToken")
        return (backend, TokenStore(accountID: accountID, keychain: backend.client))
    }

    private func makeProvider(store: TokenStore, gate: AsyncGate? = nil) -> AccountTokenProvider {
        AccountTokenProvider(
            accountID: UUID(),
            providerID: .gmail,
            config: OAuthConfig(clientID: "cid", clientSecret: nil),
            tokenStore: store,
            refreshOperation: { refreshToken in
                await gate?.wait()
                return GoogleTokens(
                    accessToken: "fresh-access",
                    refreshToken: refreshToken,
                    expiresAt: Date().addingTimeInterval(3600)
                )
            }
        )
    }
}

final class AtomicCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    var value: Int {
        lock.withLock { count }
    }

    func increment() {
        lock.withLock { count += 1 }
    }
}

final class TestMemoryKeychain: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: String] = [:]
    var failNextSet = false
    var failEverySet = false

    /// The last component of each stored key, such as `session` or `refreshToken`.
    var keyKinds: [String] {
        lock.withLock { storage.keys.sorted().compactMap { $0.split(separator: ".").last.map(String.init) } }
    }

    var client: KeychainClient {
        KeychainClient(
            set: { [self] value, account in
                try lock.withLock {
                    if failNextSet || failEverySet {
                        failNextSet = false
                        throw Keychain.KeychainError.unexpectedStatus(errSecIO)
                    }
                    storage[account] = value
                }
            },
            get: { [self] account in
                lock.withLock { storage[account] }
            },
            delete: { [self] account in
                lock.withLock { _ = storage.removeValue(forKey: account) }
            }
        )
    }
}
