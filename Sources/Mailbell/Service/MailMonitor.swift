import Foundation

protocol MailMonitorDelegate: AnyObject {
    func monitor(_ accountID: UUID, didChangeStatus status: MonitorStatus, error: String?)
    func monitor(_ accountID: UUID, didNotify header: MessageHeader, result: NotificationPostResult)
}

/// Runs one account's IMAP connection state machine:
/// coalesced token refresh, read-only IMAP connect/EXAMINE/IDLE, gap-fill on
/// reconnect, generation-guarded lifecycle, and token revocation handling.
///
/// Generation-guarded lifecycle and single-retry `authFailed` refresh patterns
/// adapted from martonpaulo/mailbell (MIT).
final class MailMonitor: @unchecked Sendable {
    typealias ClientFactory = @Sendable () -> IMAPClient
    typealias IdleTimeoutProvider = @Sendable () -> TimeInterval
    typealias BackoffDelayProvider = @Sendable (TimeInterval) -> TimeInterval
    typealias Notifier = @Sendable (MessageHeader, MailAccount) async -> NotificationPostResult

    weak var delegate: MailMonitorDelegate?

    /// Randomized IDLE re-arm range below RFC 2177's 29-minute server limit
    /// so multiple accounts do not re-arm in lockstep.
    static let defaultIdleTimeoutRange: ClosedRange<TimeInterval> = (22 * 60)...(26 * 60)
    static let maxBackoffSeconds: TimeInterval = 60

    private let stateLock = NSLock()
    private var _account: MailAccount
    private let userDefaults: UserDefaults
    private var checkpoint: CheckpointStore
    private let tokenProvider: AccountTokenProvider
    private let clientFactory: ClientFactory
    private let idleTimeoutProvider: IdleTimeoutProvider
    private let backoffDelayProvider: BackoffDelayProvider
    private let notifier: Notifier
    private let runState = MonitorRunState()

    init(
        account: MailAccount,
        config: OAuthConfig,
        userDefaults: UserDefaults = .standard,
        tokenStore: TokenStore? = nil,
        tokenProvider: AccountTokenProvider? = nil,
        clientFactory: @escaping ClientFactory = { IMAPClient() },
        idleTimeoutProvider: @escaping IdleTimeoutProvider = {
            TimeInterval.random(in: MailMonitor.defaultIdleTimeoutRange)
        },
        backoffDelayProvider: @escaping BackoffDelayProvider = { cap in
            let clamped = max(cap, 0.5)
            return TimeInterval.random(in: (clamped * 0.5)...clamped)
        },
        notifier: @escaping Notifier = { header, account in
            await NotificationManager.shared.notify(header, account: account)
        }
    ) {
        _account = account
        self.userDefaults = userDefaults
        checkpoint = CheckpointStore(accountID: account.id, userDefaults: userDefaults)
        self.tokenProvider = tokenProvider ?? AccountTokenProvider(
            accountID: account.id,
            providerID: account.providerID,
            config: config,
            tokenStore: tokenStore
        )
        self.clientFactory = clientFactory
        self.idleTimeoutProvider = idleTimeoutProvider
        self.backoffDelayProvider = backoffDelayProvider
        self.notifier = notifier
    }

    var account: MailAccount {
        stateLock.withLock { _account }
    }

    var currentRunGeneration: Int {
        runState.currentGeneration
    }

    func isCurrentRun(_ generation: Int) -> Bool {
        runState.isCurrent(generation)
    }

    func hasStoredSession() throws -> Bool {
        try tokenProvider.hasStoredSession()
    }

    func updateAccount(_ account: MailAccount) {
        stateLock.withLock {
            _account = account
            checkpoint = CheckpointStore(accountID: account.id, userDefaults: userDefaults)
        }
    }

    // MARK: - Public actions

    func start() {
        guard account.isEnabled else { return }
        do {
            guard try tokenProvider.hasStoredSession() else { return }
        } catch {
            Log.error("Keychain read failed: \(error.localizedDescription)")
            notifyStatus(.error, error: error.localizedDescription)
            return
        }

        let generation = runState.beginNewRun()
        let task = Task<Void, Never> { [weak self] in
            await self?.runLoop(generation: generation)
        }
        runState.attachTask(task, for: generation)
    }

    func stop(clearSession: Bool = false) {
        runState.retireCurrentRun()
        if clearSession {
            tokenProvider.clear()
            stateLock.withLock { checkpoint.reset() }
        }
        notifyStatus(.signedOut)
    }

    /// Cleanly drops the active IMAP connection before system sleep without
    /// marking the account signed out; wake resumes via `start()`.
    func suspendForSleep() {
        runState.retireCurrentRun()
    }

    /// Drops the active socket so the current run loop reconnects promptly.
    func forceReconnect() {
        runState.disconnectActiveClient()
    }

    // MARK: - Run loop (state machine)

    private func runLoop(generation: Int) async {
        var backoffCap: TimeInterval = 1
        while !Task.isCancelled, runState.isCurrent(generation) {
            do {
                try await runSession(generation: generation) {
                    backoffCap = 1
                }
            } catch {
                guard runState.isCurrent(generation) else { return }
                let shouldRetry = await handleRunError(error, generation: generation, backoffCap: &backoffCap)
                if !shouldRetry {
                    return
                }
            }
        }
    }

    private func runSession(generation: Int, onConnected: () -> Void) async throws {
        notifyStatus(.connecting, generation: generation)
        let accessToken = try await tokenProvider.validAccessToken()
        guard runState.isCurrent(generation) else { return }

        let email = account.email
        let client = clientFactory()
        guard runState.attachClient(client, for: generation) else {
            client.disconnect()
            return
        }

        try await client.connect()
        guard runState.isCurrent(generation) else {
            client.disconnect()
            return
        }

        try await authenticateWithSingleRefresh(
            client: client,
            email: email,
            accessToken: accessToken,
            generation: generation
        )
        guard runState.isCurrent(generation) else {
            client.disconnect()
            return
        }

        let mailbox = try await client.selectInbox()
        guard runState.isCurrent(generation) else {
            client.disconnect()
            return
        }

        reconcileCheckpoint(mailbox: mailbox)
        onConnected()
        notifyStatus(.connected, generation: generation)
        try await idleLoop(client: client, uidValidity: mailbox.uidValidity, generation: generation)
    }

    private func authenticateWithSingleRefresh(
        client: IMAPClient,
        email: String,
        accessToken: String,
        generation: Int
    ) async throws {
        do {
            try await client.authenticate(email: email, accessToken: accessToken)
        } catch let error as IMAPClient.IMAPError {
            guard case .authFailed = error else { throw error }
            let refreshedToken = try await tokenProvider.forceRefreshAccessToken()
            guard runState.isCurrent(generation) else { return }
            try await client.authenticate(email: email, accessToken: refreshedToken)
        }
    }

    private func idleLoop(client: IMAPClient, uidValidity: Int, generation: Int) async throws {
        try await fetchAndNotify(client: client, uidValidity: uidValidity, generation: generation)

        while !Task.isCancelled, runState.isCurrent(generation) {
            let timeout = idleTimeoutProvider()
            let event = try await client.idle(timeout: timeout)
            guard runState.isCurrent(generation) else { return }
            switch event {
            case .timedOut, .expunged, .mailboxChanged:
                continue
            case .newMessages:
                try await fetchAndNotify(client: client, uidValidity: uidValidity, generation: generation)
            }
        }
    }

    private func fetchAndNotify(client: IMAPClient, uidValidity: Int, generation: Int) async throws {
        let currentLastSeen = lastSeenUID
        let headers = try await client.fetchHeaders(fromUID: currentLastSeen + 1)
        guard runState.isCurrent(generation) else { return }

        let fresh = headers.filter { $0.uid > currentLastSeen }.sorted { $0.uid < $1.uid }
        let currentAccount = account
        for header in fresh {
            guard runState.isCurrent(generation) else { return }
            guard header.uid > lastSeenUID else { continue }
            let result = await notifier(header, currentAccount)
            // Persist successful delivery even if sleep or reconnect retired this run
            // while `notify` was awaiting, so wake does not re-notify the same UID.
            if case .posted = result {
                advanceCheckpoint(to: header.uid, accountID: currentAccount.id, uidValidity: uidValidity)
            }
            guard runState.isCurrent(generation) else { return }
            delegate?.monitor(currentAccount.id, didNotify: header, result: result)
            advanceCheckpoint(to: header.uid, accountID: currentAccount.id, uidValidity: uidValidity)
        }
    }
}

private extension MailMonitor {
    func handleRunError(_ error: Error, generation: Int, backoffCap: inout TimeInterval) async -> Bool {
        if let tokenError = error as? TokenStore.TokenStoreError {
            return handleTokenStoreError(tokenError, generation: generation)
        }
        if let keychainError = error as? Keychain.KeychainError {
            Log.error("Keychain error: \(keychainError.localizedDescription)")
            runState.disconnectActiveClient(for: generation)
            notifyStatus(.error, error: keychainError.localizedDescription, generation: generation)
            return false
        }
        if let oauthError = error as? OAuthClient.OAuthError {
            return await handleOAuthError(oauthError, generation: generation, backoffCap: &backoffCap)
        }
        if case .authFailed = error as? IMAPClient.IMAPError {
            Log.error("IMAP authentication rejected after token refresh: \(error.localizedDescription)")
            runState.disconnectActiveClient(for: generation)
            notifyStatus(.reauthRequired, error: error.localizedDescription, generation: generation)
            return false
        }
        if Task.isCancelled || !runState.isCurrent(generation) {
            return false
        }
        Log.error("Connection dropped: \(error.localizedDescription)")
        return await backOff(generation: generation, backoffCap: &backoffCap, error: error.localizedDescription)
    }

    func handleTokenStoreError(_ error: TokenStore.TokenStoreError, generation: Int) -> Bool {
        runState.disconnectActiveClient(for: generation)
        switch error {
        case .decodingFailed, .missingRefreshToken:
            Log.error("Saved session unusable: \(error.localizedDescription)")
            notifyStatus(.reauthRequired, error: error.localizedDescription, generation: generation)
        case .encodingFailed:
            Log.error("Failed to persist session: \(error.localizedDescription)")
            notifyStatus(.error, error: error.localizedDescription, generation: generation)
        }
        return false
    }

    func handleOAuthError(
        _ error: OAuthClient.OAuthError,
        generation: Int,
        backoffCap: inout TimeInterval
    ) async -> Bool {
        switch error {
        case .refreshFailed, .noRefreshToken:
            Log.error("Token revoked: \(error.localizedDescription)")
            runState.disconnectActiveClient(for: generation)
            notifyStatus(.reauthRequired, error: error.localizedDescription, generation: generation)
            return false
        case .refreshUnavailable:
            if Task.isCancelled || !runState.isCurrent(generation) { return false }
            Log.error("Token refresh deferred: \(error.localizedDescription)")
            return await backOff(generation: generation, backoffCap: &backoffCap, error: error.localizedDescription)
        default:
            runState.disconnectActiveClient(for: generation)
            notifyStatus(.reauthRequired, error: error.localizedDescription, generation: generation)
            return false
        }
    }

    func backOff(generation: Int, backoffCap: inout TimeInterval, error: String) async -> Bool {
        notifyStatus(.reconnecting, error: error, generation: generation)
        runState.disconnectActiveClient(for: generation)
        let delay = backoffDelayProvider(backoffCap)
        backoffCap = min(backoffCap * 2, Self.maxBackoffSeconds)
        try? await Task.sleep(nanoseconds: UInt64(max(delay, 0) * 1_000_000_000))
        return !Task.isCancelled && runState.isCurrent(generation)
    }

    var lastSeenUID: Int {
        get { stateLock.withLock { checkpoint.lastSeenUID } }
        set { stateLock.withLock { checkpoint.lastSeenUID = newValue } }
    }

    var storedUIDValidity: Int {
        get { stateLock.withLock { checkpoint.storedUIDValidity } }
        set { stateLock.withLock { checkpoint.storedUIDValidity = newValue } }
    }

    func reconcileCheckpoint(mailbox: MailboxState) {
        let baselineUID = max(mailbox.uidNext - 1, 0)
        stateLock.withLock {
            if checkpoint.storedUIDValidity == 0 {
                checkpoint.storedUIDValidity = mailbox.uidValidity
                checkpoint.lastSeenUID = baselineUID
            } else if checkpoint.storedUIDValidity != mailbox.uidValidity {
                Log.info("UIDVALIDITY changed; rebaselining without notifying backlog.")
                checkpoint.storedUIDValidity = mailbox.uidValidity
                checkpoint.lastSeenUID = baselineUID
            }
        }
    }

    func advanceCheckpoint(to uid: Int, accountID: UUID, uidValidity: Int) {
        guard uidValidity > 0 else { return }
        stateLock.withLock {
            guard _account.id == accountID, checkpoint.storedUIDValidity == uidValidity else { return }
            checkpoint.lastSeenUID = max(checkpoint.lastSeenUID, uid)
        }
    }

    func notifyStatus(_ status: MonitorStatus, error: String? = nil) {
        delegate?.monitor(account.id, didChangeStatus: status, error: error)
    }

    func notifyStatus(_ status: MonitorStatus, error: String? = nil, generation: Int) {
        guard runState.isCurrent(generation) else { return }
        notifyStatus(status, error: error)
    }
}
