import Foundation

/// Per-account OAuth token provider that coalesces concurrent refresh requests
/// so racing reconnects never issue duplicate token refreshes for the same account.
actor AccountTokenProvider {
    typealias RefreshOperation = @Sendable (String) async throws -> GoogleTokens

    private struct InFlightRefresh {
        let expectedSession: GoogleTokens
        let task: Task<String, Error>
    }

    private let store: TokenStore
    private let refreshOperation: RefreshOperation
    private var inFlightRefresh: InFlightRefresh?

    init(
        accountID: UUID,
        providerID: MailProviderID,
        config: OAuthConfig,
        tokenStore: TokenStore? = nil,
        refreshOperation: RefreshOperation? = nil
    ) {
        store = tokenStore ?? TokenStore(accountID: accountID, providerID: providerID)
        if let refreshOperation {
            self.refreshOperation = refreshOperation
        } else {
            let oauth = OAuthClient(config: config)
            self.refreshOperation = { refreshToken in
                try await oauth.refresh(refreshToken: refreshToken)
            }
        }
    }

    nonisolated func hasStoredSession() throws -> Bool {
        try store.hasStoredSession()
    }

    nonisolated func clear() {
        store.clear()
    }

    /// Returns a cached valid access token, or coalesces a refresh if expired.
    func validAccessToken() async throws -> String {
        guard let tokens = try store.loadTokens(),
              let refreshToken = tokens.refreshToken,
              !refreshToken.isEmpty else {
            throw OAuthClient.OAuthError.noRefreshToken
        }
        if tokens.isAccessTokenValid, !tokens.accessToken.isEmpty {
            return tokens.accessToken
        }
        return try await coalescedRefresh(expectedSession: tokens, refreshToken: refreshToken)
    }

    /// Forces a fresh token refresh even if the cached token appears unexpired
    /// (used once when Gmail IMAP rejects an access token with `authFailed`).
    func forceRefreshAccessToken() async throws -> String {
        guard let tokens = try store.loadTokens(),
              let refreshToken = tokens.refreshToken,
              !refreshToken.isEmpty else {
            throw OAuthClient.OAuthError.noRefreshToken
        }
        return try await coalescedRefresh(expectedSession: tokens, refreshToken: refreshToken)
    }

    private func coalescedRefresh(expectedSession: GoogleTokens, refreshToken: String) async throws -> String {
        let task: Task<String, Error>
        if let existing = inFlightRefresh, existing.expectedSession == expectedSession {
            task = existing.task
        } else {
            let store = store
            let refreshOperation = refreshOperation
            let created = Task<String, Error> {
                let refreshed = try await refreshOperation(refreshToken)
                switch try store.saveIfSessionMatches(refreshed, matching: expectedSession) {
                case .saved(let saved):
                    return saved.accessToken
                case .sessionRemoved:
                    throw OAuthClient.OAuthError.noRefreshToken
                case .sessionReplaced(let current):
                    if current.isAccessTokenValid, !current.accessToken.isEmpty {
                        return current.accessToken
                    }
                    throw OAuthClient.OAuthError.refreshUnavailable("Account session changed during refresh.")
                }
            }
            inFlightRefresh = InFlightRefresh(expectedSession: expectedSession, task: created)
            task = created
        }

        // Wait without cancelling the shared task when a single caller cancels,
        // so other coalesced callers and Keychain persistence still complete.
        do {
            let accessToken = try await task.value
            if inFlightRefresh?.task == task {
                inFlightRefresh = nil
            }
            try Task.checkCancellation()
            return accessToken
        } catch {
            if inFlightRefresh?.task == task {
                inFlightRefresh = nil
            }
            throw error
        }
    }
}
