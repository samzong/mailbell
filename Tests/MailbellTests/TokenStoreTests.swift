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

    func testSavePreservesExistingRefreshTokenWhenOmitted() throws {
        let backend = InMemoryKeychain()
        let accountID = UUID()
        let store = TokenStore(accountID: accountID, keychain: backend.client)
        try store.save(tokens: GoogleTokens(
            accessToken: "old-access",
            refreshToken: "keep-me",
            expiresAt: Date(timeIntervalSince1970: 2_000_000_000)
        ))

        try store.save(tokens: GoogleTokens(
            accessToken: "new-access",
            refreshToken: nil,
            expiresAt: Date(timeIntervalSince1970: 2_100_000_000)
        ))

        let loaded = try store.loadTokens()
        XCTAssertEqual(loaded?.accessToken, "new-access")
        XCTAssertEqual(loaded?.refreshToken, "keep-me")
    }

    func testSaveRejectsIncompleteSessionWithoutRefreshToken() {
        let backend = InMemoryKeychain()
        let store = TokenStore(accountID: UUID(), keychain: backend.client)

        XCTAssertThrowsError(try store.save(tokens: GoogleTokens(
            accessToken: "access-only",
            refreshToken: nil,
            expiresAt: Date(timeIntervalSince1970: 2_000_000_000)
        ))) { error in
            XCTAssertEqual(error as? TokenStore.TokenStoreError, .missingRefreshToken)
        }
        XCTAssertTrue(backend.keys.isEmpty)
    }

    func testFailedSaveLeavesExistingSessionIntact() throws {
        let backend = InMemoryKeychain()
        let accountID = UUID()
        let store = TokenStore(accountID: accountID, keychain: backend.client)
        try store.save(tokens: GoogleTokens(
            accessToken: "orig-access",
            refreshToken: "orig-refresh",
            expiresAt: Date(timeIntervalSince1970: 2_000_000_000)
        ))

        backend.failNextSet = true
        XCTAssertThrowsError(try store.save(tokens: GoogleTokens(
            accessToken: "new-access",
            refreshToken: "new-refresh",
            expiresAt: Date(timeIntervalSince1970: 2_100_000_000)
        )))

        let loaded = try store.loadTokens()
        XCTAssertEqual(loaded?.accessToken, "orig-access")
        XCTAssertEqual(loaded?.refreshToken, "orig-refresh")
    }

    func testHasStoredSessionPropagatesKeychainErrors() {
        let backend = InMemoryKeychain()
        backend.failingGetAccounts = ["mailbell.account"]
        let store = TokenStore(accountID: UUID(), keychain: backend.client)

        XCTAssertThrowsError(try store.hasStoredSession()) { error in
            XCTAssertEqual(error as? Keychain.KeychainError, .unexpectedStatus(errSecInteractionNotAllowed))
        }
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

    func testLegacyGlobalMigrationPreservesKeysWhenRefreshReadFails() throws {
        let backend = InMemoryKeychain()
        let accountID = UUID()
        let accessTokens = GoogleTokens(
            accessToken: "cached-access",
            refreshToken: nil,
            expiresAt: Date(timeIntervalSince1970: 2_000_000_000)
        )
        let accessJSON = String(data: try JSONEncoder().encode(accessTokens), encoding: .utf8)!
        backend.seed(account: "google.refreshToken", value: "only-refresh-token")
        backend.seed(account: "google.accessToken", value: accessJSON)
        backend.failingGetAccounts = ["google.refreshToken"]

        TokenStore.migrateLegacyTokens(to: accountID, keychain: backend.client)

        backend.failingGetAccounts = []
        XCTAssertEqual(backend.keys.sorted(), ["google.accessToken", "google.refreshToken"])
        XCTAssertEqual(try backend.client.get("google.refreshToken"), "only-refresh-token")
    }

    func testCorruptSessionRoutesMailMonitorToReauthRequired() async {
        let backend = InMemoryKeychain()
        let account = MailAccount(providerID: .gmail, email: "corrupt@example.com")
        let sessionKey = "mailbell.account.\(account.id.uuidString).gmail.session"
        backend.seed(account: sessionKey, value: "{not-valid-json")

        let store = TokenStore(accountID: account.id, providerID: account.providerID, keychain: backend.client)
        let monitor = MailMonitor(
            account: account,
            config: OAuthConfig(clientID: "cid", clientSecret: nil),
            tokenStore: store
        )

        let reachedReauth = expectation(description: "monitor enters reauthRequired on corrupt session")
        let recorder = MonitorStatusRecorder(onStatus: { status in
            if status == .reauthRequired {
                reachedReauth.fulfill()
            }
        })
        monitor.delegate = recorder

        monitor.start()
        defer { monitor.stop() }

        await fulfillment(of: [reachedReauth], timeout: 3)
        XCTAssertEqual(recorder.lastStatus, .reauthRequired)
        withExtendedLifetime(recorder) {}
    }
}

private final class MonitorStatusRecorder: MailMonitorDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var _lastStatus: MonitorStatus?
    private let onStatus: @Sendable (MonitorStatus) -> Void

    init(onStatus: @escaping @Sendable (MonitorStatus) -> Void) {
        self.onStatus = onStatus
    }

    var lastStatus: MonitorStatus? {
        lock.withLock { _lastStatus }
    }

    func monitor(_: UUID, didChangeStatus status: MonitorStatus, error _: String?) {
        lock.withLock { _lastStatus = status }
        onStatus(status)
    }

    func monitor(_: UUID, didNotify _: MessageHeader, result _: NotificationPostResult) {}
}

private final class InMemoryKeychain: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: String] = [:]
    var failNextSet = false
    var failingGetAccounts: [String] = []

    var keys: [String] {
        lock.withLock { storage.keys.sorted() }
    }

    func seed(account: String, value: String) {
        lock.withLock { storage[account] = value }
    }

    var client: KeychainClient {
        KeychainClient(
            set: { [self] value, account in
                try lock.withLock {
                    if failNextSet {
                        failNextSet = false
                        throw Keychain.KeychainError.unexpectedStatus(errSecIO)
                    }
                    storage[account] = value
                }
            },
            get: { [self] account in
                try lock.withLock {
                    if failingGetAccounts.contains(where: { account.hasPrefix($0) }) {
                        throw Keychain.KeychainError.unexpectedStatus(errSecInteractionNotAllowed)
                    }
                    return storage[account]
                }
            },
            delete: { [self] account in
                lock.withLock { _ = storage.removeValue(forKey: account) }
            }
        )
    }
}
