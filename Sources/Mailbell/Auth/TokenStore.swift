import Foundation

struct KeychainClient: Sendable {
    let set: @Sendable (_ value: String, _ account: String) throws -> Void
    let get: @Sendable (_ account: String) throws -> String?
    let delete: @Sendable (_ account: String) -> Void

    static let live = KeychainClient(
        set: { value, account in try Keychain.set(value, account: account) },
        get: { account in try Keychain.get(account: account) },
        delete: { account in Keychain.delete(account: account) }
    )
}

/// Persists one account's OAuth session in a single Keychain item (`.session`)
/// holding both the refresh token and cached access token + expiry.
///
/// Serializes mutations per account, preserves an existing refresh token if
/// Google omits it on re-authentication, and migrates legacy two-item entries
/// only when all reads and the replacement save succeed.
///
/// Single-item session storage pattern adapted from martonpaulo/mailbell (MIT).
final class TokenStore: @unchecked Sendable {
    enum TokenStoreError: Error, LocalizedError, Equatable {
        case decodingFailed
        case encodingFailed
        case missingRefreshToken

        var errorDescription: String? {
            switch self {
            case .decodingFailed:
                return "Could not read saved credentials from Keychain. Sign in again."
            case .encodingFailed:
                return "Could not save credentials to Keychain. Try again."
            case .missingRefreshToken:
                return "Google did not return a refresh token. Sign in again."
            }
        }
    }

    private static let legacyGlobalRefreshAccount = "google.refreshToken"
    private static let legacyGlobalAccessAccount = "google.accessToken"
    private static let accountLocks = AccountLockRegistry()

    private let sessionAccount: String
    private let legacyRefreshAccount: String
    private let legacyAccessAccount: String
    private let keychain: KeychainClient

    init(
        accountID: UUID? = nil,
        providerID: MailProviderID = .gmail,
        keychain: KeychainClient = .live
    ) {
        self.keychain = keychain
        if let accountID {
            let namespace = "mailbell.account.\(accountID.uuidString).\(providerID.rawValue)"
            sessionAccount = "\(namespace).session"
            legacyRefreshAccount = "\(namespace).refreshToken"
            legacyAccessAccount = "\(namespace).accessToken"
        } else {
            sessionAccount = Self.legacyGlobalRefreshAccount
            legacyRefreshAccount = Self.legacyGlobalRefreshAccount
            legacyAccessAccount = Self.legacyGlobalAccessAccount
        }
    }

    func hasStoredSession() throws -> Bool {
        if try keychain.get(sessionAccount) != nil {
            return true
        }
        return try keychain.get(legacyRefreshAccount) != nil
    }

    enum ConditionalSaveResult: Equatable, Sendable {
        case saved(GoogleTokens)
        case sessionRemoved
        case sessionReplaced(GoogleTokens)
    }

    func save(tokens: GoogleTokens) throws {
        _ = try Self.accountLocks.withLock(for: sessionAccount) {
            try saveUnlocked(tokens: tokens)
        }
    }

    /// Saves `tokens` atomically under the account lock only if `expected` is
    /// still the stored session. Prevents an in-flight token refresh from
    /// restoring credentials after removal or overwriting a newer sign-in.
    func saveIfSessionMatches(
        _ tokens: GoogleTokens,
        matching expected: GoogleTokens
    ) throws -> ConditionalSaveResult {
        try Self.accountLocks.withLock(for: sessionAccount) {
            // Legacy items are still the stored session if their upgrade failed to save.
            let currentJSON = try keychain.get(sessionAccount)
            guard let current = try currentJSON.map(decodeSession) ?? legacySessionUnlocked() else {
                return .sessionRemoved
            }
            guard current == expected else {
                return .sessionReplaced(current)
            }
            let saved = try saveUnlocked(tokens: tokens)
            return .saved(saved)
        }
    }

    func loadTokens() throws -> GoogleTokens? {
        try Self.accountLocks.withLock(for: sessionAccount) {
            if let json = try keychain.get(sessionAccount) {
                return try decodeSession(json)
            }
            return try migratePerAccountLegacyItemsUnlocked()
        }
    }

    func clear() {
        Self.accountLocks.withLock(for: sessionAccount) {
            keychain.delete(sessionAccount)
            clearLegacyAccountItems()
        }
    }

    static func migrateLegacyTokens(to accountID: UUID, keychain: KeychainClient = .live) {
        let scoped = TokenStore(accountID: accountID, keychain: keychain)
        do {
            if try scoped.hasStoredSession() {
                keychain.delete(legacyGlobalRefreshAccount)
                keychain.delete(legacyGlobalAccessAccount)
                return
            }

            let legacyRefresh = try keychain.get(legacyGlobalRefreshAccount)
            let legacyAccess = try keychain.get(legacyGlobalAccessAccount)
            guard let merged = mergeLegacy(refresh: legacyRefresh, accessJSON: legacyAccess),
                  let refresh = merged.refreshToken,
                  !refresh.isEmpty else {
                return
            }

            try scoped.save(tokens: merged)
            keychain.delete(legacyGlobalRefreshAccount)
            keychain.delete(legacyGlobalAccessAccount)
        } catch {
            Log.error("Failed to migrate legacy global tokens: \(error.localizedDescription)")
        }
    }

    // MARK: - Helpers

    @discardableResult
    private func saveUnlocked(tokens: GoogleTokens) throws -> GoogleTokens {
        var resolved = tokens
        if resolved.refreshToken?.isEmpty ?? true {
            if let existingRefresh = try existingRefreshTokenUnlocked(), !existingRefresh.isEmpty {
                resolved.refreshToken = existingRefresh
            } else {
                throw TokenStoreError.missingRefreshToken
            }
        }

        let data = try JSONEncoder().encode(resolved)
        guard let json = String(data: data, encoding: .utf8) else {
            throw TokenStoreError.encodingFailed
        }
        try keychain.set(json, sessionAccount)
        clearLegacyAccountItems()
        return resolved
    }

    private func existingRefreshTokenUnlocked() throws -> String? {
        if let existingJSON = try keychain.get(sessionAccount),
           let existing = try? decodeSession(existingJSON),
           let refresh = existing.refreshToken,
           !refresh.isEmpty {
            return refresh
        }
        if legacyRefreshAccount != sessionAccount,
           let legacyRefresh = try keychain.get(legacyRefreshAccount),
           !legacyRefresh.isEmpty {
            return legacyRefresh
        }
        return nil
    }

    private func decodeSession(_ json: String) throws -> GoogleTokens {
        guard let data = json.data(using: .utf8) else {
            throw TokenStoreError.decodingFailed
        }
        do {
            return try JSONDecoder().decode(GoogleTokens.self, from: data)
        } catch {
            throw TokenStoreError.decodingFailed
        }
    }

    private func migratePerAccountLegacyItemsUnlocked() throws -> GoogleTokens? {
        guard let merged = try legacySessionUnlocked() else { return nil }

        if let refresh = merged.refreshToken, !refresh.isEmpty {
            do {
                try saveUnlocked(tokens: merged)
            } catch {
                Log.error("Failed to upgrade per-account Keychain session: \(error.localizedDescription)")
            }
        }
        return merged
    }

    private func legacySessionUnlocked() throws -> GoogleTokens? {
        guard legacyRefreshAccount != sessionAccount else { return nil }
        let legacyRefresh = try keychain.get(legacyRefreshAccount)
        let legacyAccess = try keychain.get(legacyAccessAccount)
        return Self.mergeLegacy(refresh: legacyRefresh, accessJSON: legacyAccess)
    }

    private static func mergeLegacy(refresh: String?, accessJSON: String?) -> GoogleTokens? {
        if let accessJSON,
           let data = accessJSON.data(using: .utf8),
           var tokens = try? JSONDecoder().decode(GoogleTokens.self, from: data) {
            if tokens.refreshToken?.isEmpty ?? true {
                tokens.refreshToken = refresh
            }
            return tokens
        }
        guard let refresh, !refresh.isEmpty else { return nil }
        return GoogleTokens(accessToken: "", refreshToken: refresh, expiresAt: .distantPast)
    }

    private func clearLegacyAccountItems() {
        if legacyRefreshAccount != sessionAccount {
            keychain.delete(legacyRefreshAccount)
        }
        if legacyAccessAccount != sessionAccount {
            keychain.delete(legacyAccessAccount)
        }
    }
}

private final class AccountLockRegistry: @unchecked Sendable {
    private let registryLock = NSLock()
    private var locks: [String: NSLock] = [:]

    func withLock<T>(for key: String, body: () throws -> T) rethrows -> T {
        let accountLock: NSLock = registryLock.withLock {
            if let existing = locks[key] {
                return existing
            }
            let created = NSLock()
            locks[key] = created
            return created
        }
        return try accountLock.withLock(body)
    }
}
