import Foundation

protocol MailMonitorDelegate: AnyObject {
    func monitor(_ accountID: UUID, didChangeStatus status: MonitorStatus, error: String?)
    func monitor(_ accountID: UUID, didNotify header: MessageHeader, result: NotificationPostResult)
}

/// Runs one account's IMAP connection state machine:
/// token refresh, IMAP connect/select/IDLE, gap-fill on reconnect, and token revocation.
final class MailMonitor {
    weak var delegate: MailMonitorDelegate?

    private(set) var account: MailAccount
    private let config: OAuthConfig
    private let store: TokenStore
    private var checkpoint: CheckpointStore
    private let oauth: OAuthClient

    private var client: IMAPClient?
    private var runTask: Task<Void, Never>?

    /// IDLE re-arm window: below the 29-minute IMAP limit (RFC 2177).
    private let idleTimeout: TimeInterval = 25 * 60

    init(account: MailAccount, config: OAuthConfig, tokenStore: TokenStore? = nil) {
        self.account = account
        self.config = config
        store = tokenStore ?? TokenStore(accountID: account.id, providerID: account.providerID)
        checkpoint = CheckpointStore(accountID: account.id)
        oauth = OAuthClient(config: config)
    }

    func hasStoredSession() throws -> Bool {
        try store.hasStoredSession()
    }

    func updateAccount(_ account: MailAccount) {
        self.account = account
        checkpoint = CheckpointStore(accountID: account.id)
    }

    // MARK: - Public actions

    func start() {
        guard account.isEnabled else { return }
        do {
            guard try store.hasStoredSession() else { return }
        } catch {
            Log.error("Keychain read failed: \(error.localizedDescription)")
            notifyStatus(.error, error: error.localizedDescription)
            return
        }
        runTask?.cancel()
        client?.disconnect()
        client = nil
        runTask = Task { [weak self] in
            await self?.runLoop()
        }
    }

    func stop(clearSession: Bool = false) {
        runTask?.cancel()
        runTask = nil
        client?.disconnect()
        client = nil
        if clearSession {
            store.clear()
            checkpoint.reset()
        }
        notifyStatus(.signedOut)
    }

    /// Forces the current connection to drop so the run loop reconnects promptly
    /// (used on network-available and wake).
    func forceReconnect() {
        client?.disconnect()
    }

    // MARK: - Run loop (state machine)

    private func runLoop() async {
        var backoff: TimeInterval = 1
        while !Task.isCancelled {
            do {
                notifyStatus(.connecting)
                let accessToken = try await validAccessToken()
                let email = account.email

                let client = IMAPClient()
                self.client = client
                try await client.connect()
                try await client.authenticate(email: email, accessToken: accessToken)
                let mailbox = try await client.selectInbox()
                try await reconcileCheckpoint(mailbox: mailbox, client: client, email: email)

                backoff = 1
                notifyStatus(.connected)
                try await idleLoop(client: client)
            } catch {
                let shouldRetry = await handleRunError(error, backoff: &backoff)
                if !shouldRetry {
                    return
                }
            }
        }
    }

    private func handleRunError(_ error: Error, backoff: inout TimeInterval) async -> Bool {
        if let tokenError = error as? TokenStore.TokenStoreError {
            return handleTokenStoreError(tokenError)
        }
        if let keychainError = error as? Keychain.KeychainError {
            Log.error("Keychain error: \(keychainError.localizedDescription)")
            notifyStatus(.error, error: keychainError.localizedDescription)
            return false
        }
        if let oauthError = error as? OAuthClient.OAuthError {
            return await handleOAuthError(oauthError, backoff: &backoff)
        }
        if Task.isCancelled { return false }
        Log.error("Connection dropped: \(error.localizedDescription)")
        return await backOff(&backoff, error: error.localizedDescription)
    }

    private func handleTokenStoreError(_ error: TokenStore.TokenStoreError) -> Bool {
        switch error {
        case .decodingFailed, .missingRefreshToken:
            Log.error("Saved session unusable: \(error.localizedDescription)")
            notifyStatus(.reauthRequired, error: error.localizedDescription)
        case .encodingFailed:
            Log.error("Failed to persist session: \(error.localizedDescription)")
            notifyStatus(.error, error: error.localizedDescription)
        }
        return false
    }

    private func handleOAuthError(_ error: OAuthClient.OAuthError, backoff: inout TimeInterval) async -> Bool {
        switch error {
        case .refreshFailed, .noRefreshToken:
            Log.error("Token revoked: \(error.localizedDescription)")
            notifyStatus(.reauthRequired, error: error.localizedDescription)
            return false
        case .refreshUnavailable:
            if Task.isCancelled { return false }
            Log.error("Token refresh deferred: \(error.localizedDescription)")
            return await backOff(&backoff, error: error.localizedDescription)
        default:
            notifyStatus(.reauthRequired, error: error.localizedDescription)
            return false
        }
    }

    private func backOff(_ backoff: inout TimeInterval, error: String) async -> Bool {
        notifyStatus(.reconnecting, error: error)
        client?.disconnect()
        client = nil
        try? await Task.sleep(nanoseconds: UInt64(backoff * 1_000_000_000))
        backoff = min(backoff * 2, 60)
        return true
    }

    private func idleLoop(client: IMAPClient) async throws {
        // Catch up on anything that arrived before this connection settled.
        try await fetchAndNotify(client: client)

        while !Task.isCancelled {
            let event = try await client.idle(timeout: idleTimeout)
            switch event {
            case .timedOut, .expunged, .mailboxChanged:
                continue // re-arm IDLE
            case .newMessages:
                try await fetchAndNotify(client: client)
            }
        }
    }

    private func fetchAndNotify(client: IMAPClient) async throws {
        let from = lastSeenUID + 1
        let headers = try await client.fetchHeaders(fromUID: from)
        let fresh = headers.filter { $0.uid > lastSeenUID }.sorted { $0.uid < $1.uid }
        for header in fresh {
            let result = await NotificationManager.shared.notify(header, account: account)
            delegate?.monitor(account.id, didNotify: header, result: result)
            lastSeenUID = max(lastSeenUID, header.uid)
        }
    }

    // MARK: - Tokens

    private func validAccessToken() async throws -> String {
        guard let tokens = try store.loadTokens(), let refresh = tokens.refreshToken else {
            throw OAuthClient.OAuthError.noRefreshToken
        }
        if tokens.isAccessTokenValid, !tokens.accessToken.isEmpty {
            return tokens.accessToken
        }
        let refreshed = try await oauth.refresh(refreshToken: refresh)
        try store.save(tokens: refreshed)
        return refreshed.accessToken
    }

    // MARK: - Checkpoint / gap fill

    private var lastSeenUID: Int {
        get { checkpoint.lastSeenUID }
        set { checkpoint.lastSeenUID = newValue }
    }

    private var storedUIDValidity: Int {
        get { checkpoint.storedUIDValidity }
        set { checkpoint.storedUIDValidity = newValue }
    }

    /// Decides whether to gap-fill, rebaseline, or start clean using the
    /// `(UIDVALIDITY, lastSeenUID)` checkpoint.
    private func reconcileCheckpoint(mailbox: MailboxState, client _: IMAPClient, email _: String) async throws {
        let baselineUID = max(mailbox.uidNext - 1, 0)
        if storedUIDValidity == 0 {
            // First run: baseline to the current top so we do not notify the backlog.
            storedUIDValidity = mailbox.uidValidity
            lastSeenUID = baselineUID
        } else if storedUIDValidity != mailbox.uidValidity {
            // UIDVALIDITY changed: the old UIDs are meaningless. Rebaseline silently.
            Log.info("UIDVALIDITY changed; rebaselining without notifying backlog.")
            storedUIDValidity = mailbox.uidValidity
            lastSeenUID = baselineUID
        }
        // Otherwise keep the checkpoint; idleLoop's initial fetch fills the gap.
    }

    // MARK: - Helpers

    private func notifyStatus(_ status: MonitorStatus, error: String? = nil) {
        delegate?.monitor(account.id, didChangeStatus: status, error: error)
    }
}
