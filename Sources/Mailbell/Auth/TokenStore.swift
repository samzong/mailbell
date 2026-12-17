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
/// Automatically migrates legacy two-item per-account Keychain entries
/// (`.refreshToken` / `.accessToken`) into the unified `.session` item on first
/// load so existing users do not need to re-authenticate.
///
/// Single-item session storage and rollback pattern adapted from
/// martonpaulo/mailbell (MIT).
final class TokenStore: @unchecked Sendable {
    enum TokenStoreError: Error, LocalizedError, Equatable {
        case decodingFailed
        case encodingFailed

        var errorDescription: String? {
            switch self {
            case .decodingFailed:
                return "Could not read saved credentials from Keychain. Sign in again."
            case .encodingFailed:
                return "Could not save credentials to Keychain. Try again."
            }
        }
    }

    private static let legacyGlobalRefreshAccount = "google.refreshToken"
    private static let legacyGlobalAccessAccount = "google.accessToken"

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

    var hasSession: Bool {
        (try? hasStoredSession()) == true
    }

    func hasStoredSession() throws -> Bool {
        if try keychain.get(sessionAccount) != nil {
            return true
        }
        return try keychain.get(legacyRefreshAccount) != nil
    }

    func save(tokens: GoogleTokens) throws {
        let previousSession = try keychain.get(sessionAccount)
        do {
            let data = try JSONEncoder().encode(tokens)
            guard let json = String(data: data, encoding: .utf8) else {
                throw TokenStoreError.encodingFailed
            }
            try keychain.set(json, sessionAccount)
        } catch {
            restoreSession(previousSession)
            throw error
        }
        clearLegacyAccountItems()
    }

    func loadTokens() throws -> GoogleTokens? {
        if let json = try keychain.get(sessionAccount) {
            return try decodeSession(json)
        }
        return try migratePerAccountLegacyItemsIfPresent()
    }

    var refreshToken: String? {
        (try? loadTokens())?.refreshToken
    }

    func clear() {
        keychain.delete(sessionAccount)
        clearLegacyAccountItems()
    }

    static func migrateLegacyTokens(to accountID: UUID, keychain: KeychainClient = .live) {
        let scoped = TokenStore(accountID: accountID, keychain: keychain)
        guard (try? scoped.hasStoredSession()) != true else {
            keychain.delete(legacyGlobalRefreshAccount)
            keychain.delete(legacyGlobalAccessAccount)
            return
        }

        let legacyRefresh = try? keychain.get(legacyGlobalRefreshAccount)
        let legacyAccess = try? keychain.get(legacyGlobalAccessAccount)
        guard let merged = mergeLegacy(refresh: legacyRefresh, accessJSON: legacyAccess) else {
            return
        }

        do {
            try scoped.save(tokens: merged)
            keychain.delete(legacyGlobalRefreshAccount)
            keychain.delete(legacyGlobalAccessAccount)
        } catch {
            Log.error("Failed to migrate legacy global tokens: \(error.localizedDescription)")
        }
    }

    // MARK: - Helpers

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

    private func migratePerAccountLegacyItemsIfPresent() throws -> GoogleTokens? {
        guard legacyRefreshAccount != sessionAccount else { return nil }
        let legacyRefresh = try keychain.get(legacyRefreshAccount)
        let legacyAccess = try keychain.get(legacyAccessAccount)
        guard let merged = Self.mergeLegacy(refresh: legacyRefresh, accessJSON: legacyAccess) else {
            return nil
        }

        // Best-effort upgrade to the single-item `.session` key.
        do {
            try save(tokens: merged)
        } catch {
            Log.error("Failed to upgrade per-account Keychain session: \(error.localizedDescription)")
        }
        return merged
    }

    private static func mergeLegacy(refresh: String?, accessJSON: String?) -> GoogleTokens? {
        if let accessJSON,
           let data = accessJSON.data(using: .utf8),
           var tokens = try? JSONDecoder().decode(GoogleTokens.self, from: data) {
            if tokens.refreshToken == nil {
                tokens.refreshToken = refresh
            }
            return tokens
        }
        guard let refresh else { return nil }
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

    private func restoreSession(_ previous: String?) {
        do {
            if let previous {
                try keychain.set(previous, sessionAccount)
            } else {
                keychain.delete(sessionAccount)
            }
        } catch {
            Log.error("Failed to restore Keychain session after save error: \(error.localizedDescription)")
        }
    }
}
