@testable import mailbell
import Foundation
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
            for _ in 0..<5 {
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

    var client: KeychainClient {
        KeychainClient(
            set: { [self] value, account in
                lock.withLock { storage[account] = value }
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
