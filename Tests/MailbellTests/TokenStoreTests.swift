@testable import mailbell
import Foundation
import XCTest

final class TokenStoreTests: XCTestCase {
    func testSavesAndLoadsSingleSessionItem() throws {
        let backend = InMemoryKeychain()
        let accountID = UUID()
        let store = TokenStore(accountID: accountID, keychain: backend.client)
        let tokens = GoogleTokens(
            accessToken: "access-1",
            refreshToken: "refresh-1",
            expiresAt: Date(timeIntervalSince1970: 2_000_000_000)
        )

        try store.save(tokens: tokens)

        XCTAssertEqual(backend.keys, ["mailbell.account.\(accountID.uuidString).gmail.session"])
        let loaded = try store.loadTokens()
        XCTAssertEqual(loaded?.accessToken, "access-1")
        XCTAssertEqual(loaded?.refreshToken, "refresh-1")
    }

    func testMigratesLegacyTwoItemPerAccountSessionOnLoad() throws {
        let backend = InMemoryKeychain()
        let accountID = UUID()
        let namespace = "mailbell.account.\(accountID.uuidString).gmail"
        let legacyTokens = GoogleTokens(
            accessToken: "cached-access",
            refreshToken: nil,
            expiresAt: Date(timeIntervalSince1970: 2_000_000_000)
        )
        let accessJSON = String(data: try JSONEncoder().encode(legacyTokens), encoding: .utf8)!
        backend.seed(account: "\(namespace).refreshToken", value: "legacy-refresh")
        backend.seed(account: "\(namespace).accessToken", value: accessJSON)

        let store = TokenStore(accountID: accountID, keychain: backend.client)
        XCTAssertTrue(try store.hasStoredSession())

        let loaded = try store.loadTokens()
        XCTAssertEqual(loaded?.accessToken, "cached-access")
        XCTAssertEqual(loaded?.refreshToken, "legacy-refresh")
        // Upgraded in place to a single `.session` key and legacy keys deleted.
        XCTAssertEqual(backend.keys, ["\(namespace).session"])
    }

    func testMigratesLegacyGlobalTokensToSingleSessionItem() throws {
        let backend = InMemoryKeychain()
        let accountID = UUID()
        backend.seed(account: "google.refreshToken", value: "global-refresh")

        TokenStore.migrateLegacyTokens(to: accountID, keychain: backend.client)

        let store = TokenStore(accountID: accountID, keychain: backend.client)
        let loaded = try store.loadTokens()
        XCTAssertEqual(loaded?.refreshToken, "global-refresh")
        XCTAssertEqual(backend.keys, ["mailbell.account.\(accountID.uuidString).gmail.session"])
    }

    func testRestoresPreviousSessionWhenSaveFails() throws {
        let backend = InMemoryKeychain()
        let accountID = UUID()
        let store = TokenStore(accountID: accountID, keychain: backend.client)
        let original = GoogleTokens(
            accessToken: "orig-access",
            refreshToken: "orig-refresh",
            expiresAt: Date(timeIntervalSince1970: 2_000_000_000)
        )
        try store.save(tokens: original)

        backend.failNextSet = true
        let replacement = GoogleTokens(
            accessToken: "new-access",
            refreshToken: "new-refresh",
            expiresAt: Date(timeIntervalSince1970: 2_100_000_000)
        )

        XCTAssertThrowsError(try store.save(tokens: replacement))

        let loaded = try store.loadTokens()
        XCTAssertEqual(loaded?.accessToken, "orig-access")
        XCTAssertEqual(loaded?.refreshToken, "orig-refresh")
    }
}

private final class InMemoryKeychain: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: String] = [:]
    var failNextSet = false

    var keys: [String] {
        lock.lock()
        defer { lock.unlock() }
        return storage.keys.sorted()
    }

    func seed(account: String, value: String) {
        lock.lock()
        storage[account] = value
        lock.unlock()
    }

    var client: KeychainClient {
        KeychainClient(
            set: { [self] value, account in
                lock.lock()
                if failNextSet {
                    failNextSet = false
                    lock.unlock()
                    throw Keychain.KeychainError.unexpectedStatus(errSecIO)
                }
                storage[account] = value
                lock.unlock()
            },
            get: { [self] account in
                lock.lock()
                defer { lock.unlock() }
                return storage[account]
            },
            delete: { [self] account in
                lock.lock()
                storage.removeValue(forKey: account)
                lock.unlock()
            }
        )
    }
}
