import AppKit
import Foundation
import Network

@MainActor
protocol AccountSupervisorDelegate: AnyObject {
    func accountSupervisorDidUpdate(states: [AccountRuntimeState], aggregateStatus: MonitorStatus)
}

@MainActor
final class AccountSupervisor {
    enum SupervisorError: LocalizedError {
        case missingOAuthCredentials
        case missingAccount
        case authenticationInProgress
        case accountMismatch(expected: String, actual: String)

        var errorDescription: String? {
            switch self {
            case .missingOAuthCredentials:
                return "Google OAuth credentials are missing from this build."
            case .missingAccount:
                return "Account not found."
            case .authenticationInProgress:
                return "Google sign-in is already in progress."
            case let .accountMismatch(expected, actual):
                return "Signed in as \(actual), but this account expects \(expected)."
            }
        }
    }

    weak var delegate: AccountSupervisorDelegate?

    private let configProvider: () -> OAuthConfig?
    private let accountStore: AccountStore
    private let userDefaults: UserDefaults
    var accounts: [MailAccount]
    var monitors: [UUID: MailMonitor] = [:]
    private var statuses: [UUID: MonitorStatus] = [:]
    private var inboxCounts: [UUID: Int] = [:]
    private var connectionErrors: [UUID: String] = [:]
    private var notificationErrors: [UUID: String] = [:]
    private var webmailOpenErrors: [UUID: String] = [:]
    private var badgeMode: MenuBarBadgeMode
    private var muteNotifications: Bool
    private var isAuthenticating = false

    let pathMonitor = NWPathMonitor()
    let pathQueue = DispatchQueue(label: AppIdentity.dispatchQueueLabel("path"))
    var lastPathFingerprint: NetworkPathFingerprint?
    let workspaceObservers = WorkspaceObserverBox()
    var reconnectAllTask: Task<Void, Never>?

    init(
        configProvider: @escaping () -> OAuthConfig? = OAuthConfig.load,
        accountStore: AccountStore = AccountStore(),
        userDefaults: UserDefaults = .standard,
        badgeMode: MenuBarBadgeMode = .off,
        muteNotifications: Bool = false
    ) {
        self.configProvider = configProvider
        self.accountStore = accountStore
        self.userDefaults = userDefaults
        self.badgeMode = badgeMode
        self.muteNotifications = muteNotifications
        accounts = accountStore.loadAccounts()
        setupNetworkMonitoring()
        setupSleepWakeObservers()
        startEnabledAccounts()
    }

    deinit {
        reconnectAllTask?.cancel()
        pathMonitor.cancel()
        workspaceObservers.removeAll()
    }

    var accountStates: [AccountRuntimeState] {
        accounts
            .map { account in
                AccountRuntimeState(
                    account: account,
                    status: statuses[account.id] ?? initialStatus(for: account),
                    lastError: connectionErrors[account.id] ?? notificationErrors[account.id],
                    webmailOpenError: webmailOpenErrors[account.id],
                    inboxCount: inboxCounts[account.id]
                )
            }
            .sorted { left, right in
                if left.status.sortPriority != right.status.sortPriority {
                    return left.status.sortPriority < right.status.sortPriority
                }
                return left.account.email.localizedCaseInsensitiveCompare(right.account.email) == .orderedAscending
            }
    }

    var aggregateStatus: MonitorStatus {
        let enabledStates = accountStates.filter(\.account.isEnabled)
        guard !enabledStates.isEmpty else { return .signedOut }

        if enabledStates.contains(where: { $0.status == .reauthRequired }) {
            return .reauthRequired
        }
        if enabledStates.contains(where: { $0.status == .error }) {
            return .error
        }
        if enabledStates.contains(where: { $0.status == .connecting || $0.status == .reconnecting }) {
            return .reconnecting
        }
        if enabledStates.contains(where: { $0.status == .connected }) {
            return .connected
        }
        return .signedOut
    }

    func addGmailAccount() async throws {
        guard let config = configProvider() else { throw SupervisorError.missingOAuthCredentials }
        let result = try await signIn(config: config)
        let account = upsertSignedInAccount(email: result.email, providerID: .gmail)
        try TokenStore(accountID: account.id, providerID: account.providerID).save(tokens: result.tokens)
        statuses[account.id] = .signedOut
        connectionErrors[account.id] = nil
        start(account)
        publish()
    }

    func reauthenticate(accountID: UUID) async throws {
        guard accounts.contains(where: { $0.id == accountID }) else {
            throw SupervisorError.missingAccount
        }

        guard let config = configProvider() else { throw SupervisorError.missingOAuthCredentials }
        let result = try await signIn(config: config)
        guard let account = accounts.first(where: { $0.id == accountID }) else {
            throw SupervisorError.missingAccount
        }
        guard account.email.caseInsensitiveCompare(result.email) == .orderedSame else {
            throw SupervisorError.accountMismatch(expected: account.email, actual: result.email)
        }
        accounts = accountStore.upsert(account)
        try TokenStore(accountID: account.id, providerID: account.providerID).save(tokens: result.tokens)
        statuses[account.id] = .signedOut
        connectionErrors[account.id] = nil
        start(account)
        publish()
    }

    func setEnabled(_ isEnabled: Bool, accountID: UUID) {
        guard var account = accounts.first(where: { $0.id == accountID }) else { return }
        account.isEnabled = isEnabled
        accounts = accountStore.upsert(account)

        if isEnabled {
            start(account)
        } else {
            monitors[accountID]?.stop()
            statuses[accountID] = .signedOut
            inboxCounts[accountID] = nil
            connectionErrors[accountID] = nil
            notificationErrors[accountID] = nil
            webmailOpenErrors[accountID] = nil
        }
        publish()
    }

    func reconnect(accountID: UUID) {
        guard let account = accounts.first(where: { $0.id == accountID }) else { return }
        guard let monitor = ensureMonitor(for: account) else {
            publish()
            return
        }
        guard let hasSession = hasStoredSession(monitor, accountID: accountID) else {
            publish()
            return
        }
        if hasSession {
            monitor.start()
        } else {
            statuses[accountID] = .reauthRequired
        }
        publish()
    }

    func remove(accountID: UUID) {
        monitors[accountID]?.stop(clearSession: true)
        monitors[accountID] = nil
        statuses[accountID] = nil
        inboxCounts[accountID] = nil
        connectionErrors[accountID] = nil
        notificationErrors[accountID] = nil
        webmailOpenErrors[accountID] = nil
        CheckpointStore(accountID: accountID, userDefaults: userDefaults).reset()
        TokenStore(accountID: accountID).clear()
        accounts = accountStore.remove(accountID: accountID)
        publish()
    }

    private func upsertSignedInAccount(email: String, providerID: MailProviderID) -> MailAccount {
        if var existing = accounts.first(where: {
            $0.providerID == providerID && $0.email.caseInsensitiveCompare(email) == .orderedSame
        }) {
            existing.email = email
            existing.isEnabled = true
            accounts = accountStore.upsert(existing)
            return existing
        }

        let storedID = accountStore.unreadableAccountID(providerID: providerID, email: email)
        let account = MailAccount(id: storedID ?? UUID(), providerID: providerID, email: email)
        accounts = accountStore.upsert(account)
        return account
    }

    private func signIn(config: OAuthConfig) async throws -> (tokens: GoogleTokens, email: String) {
        guard !isAuthenticating else { throw SupervisorError.authenticationInProgress }
        isAuthenticating = true
        defer { isAuthenticating = false }
        return try await OAuthClient(config: config).signIn()
    }

    func start(_ account: MailAccount) {
        guard let monitor = ensureMonitor(for: account) else { return }
        guard let hasSession = hasStoredSession(monitor, accountID: account.id) else { return }
        if hasSession {
            monitor.start()
        } else {
            statuses[account.id] = .signedOut
        }
    }

    func reconnectIfSessionExists(accountID: UUID) {
        guard let account = accounts.first(where: { $0.id == accountID && $0.isEnabled }) else { return }
        guard let monitor = ensureMonitor(for: account) else { return }
        guard let hasSession = hasStoredSession(monitor, accountID: accountID) else {
            publish()
            return
        }
        guard hasSession else { return }
        monitor.start()
    }

    private func hasStoredSession(_ monitor: MailMonitor, accountID: UUID) -> Bool? {
        do {
            return try monitor.hasStoredSession()
        } catch {
            statuses[accountID] = .error
            connectionErrors[accountID] = error.localizedDescription
            return nil
        }
    }

    private func ensureMonitor(for account: MailAccount) -> MailMonitor? {
        if let monitor = monitors[account.id] {
            monitor.updateAccount(account)
            return monitor
        }

        guard let config = configProvider() else {
            statuses[account.id] = .error
            connectionErrors[account.id] = SupervisorError.missingOAuthCredentials.localizedDescription
            return nil
        }
        let monitor = MailMonitor(
            account: account, config: config, userDefaults: userDefaults,
            badgeMode: badgeMode, muteNotifications: muteNotifications,
            notifier: { @MainActor [weak self] header, account in
                guard let self else { return .muted }
                return await NotificationManager.shared.notify(
                    header, account: account, accounts: accounts, preferences: userDefaults
                )
            }
        )
        monitor.delegate = self
        monitors[account.id] = monitor
        statuses[account.id] = initialStatus(for: account)
        return monitor
    }

    private func initialStatus(for account: MailAccount) -> MonitorStatus {
        guard account.isEnabled else { return .signedOut }
        return .signedOut
    }

    func publish() {
        delegate?.accountSupervisorDidUpdate(states: accountStates, aggregateStatus: aggregateStatus)
    }
}

extension AccountSupervisor {
    func updatePreferences(badgeMode: MenuBarBadgeMode, muteNotifications: Bool) {
        guard self.badgeMode != badgeMode || self.muteNotifications != muteNotifications else { return }
        let modeChanged = self.badgeMode != badgeMode
        let unmuted = self.muteNotifications && !muteNotifications
        self.badgeMode = badgeMode
        self.muteNotifications = muteNotifications
        if modeChanged {
            inboxCounts.removeAll()
        }
        for monitor in monitors.values {
            monitor.updatePreferences(badgeMode: badgeMode, muteNotifications: muteNotifications)
        }
        if unmuted {
            // An account this build cannot read gets its checkpoint back when it signs in again.
            let unwatched = accounts.map(\.id).filter { monitors[$0] == nil } + accountStore.unreadableAccountIDs()
            for accountID in unwatched {
                var checkpoint = CheckpointStore(accountID: accountID, userDefaults: userDefaults)
                checkpoint.mutedUntil = Date()
            }
        }
        // Unmuting fetches now, so the muted period does not stay open until new mail.
        if unmuted || (modeChanged && badgeMode != .off) {
            scheduleReconnectAll(debounceNanoseconds: 0)
        }
        publish()
    }

    func updateWebmailPreference(accountID: UUID, preference: WebmailOpenPreference?) {
        guard var account = accounts.first(where: { $0.id == accountID }) else { return }
        guard account.webmailOpenPreference != preference else { return }
        account.webmailOpenPreference = preference
        accounts = accountStore.upsert(account)
        webmailOpenErrors[accountID] = nil
        publish()
    }

    func openGmail(accountID: UUID) async {
        guard let account = accounts.first(where: { $0.id == accountID }) else { return }
        let url = MailProviderRegistry.provider(for: account.providerID).webmailURL(for: account)
        await applyWebmailOpen(url: url, account: account, accountID: accountID)
    }

    func openWebmail(accountID: UUID?, url: URL) async {
        let account = accountID.flatMap { id in accounts.first(where: { $0.id == id }) }
        await applyWebmailOpen(url: url, account: account, accountID: account?.id ?? accountID)
    }

    private func applyWebmailOpen(url: URL, account: MailAccount?, accountID: UUID?) async {
        let outcome = await WebmailOpener.open(url: url, account: account)
        if let accountID {
            switch outcome {
            case .opened:
                webmailOpenErrors[accountID] = nil
            case let .openedWithFallback(message), let .failed(message):
                webmailOpenErrors[accountID] = message
            }
            publish()
        }
    }
}

extension AccountSupervisor: MailMonitorDelegate {
    nonisolated func monitor(_ accountID: UUID, didChangeStatus status: MonitorStatus, error: String?) {
        Task { @MainActor [weak self] in
            if status == .connecting, self?.statuses[accountID] == .reconnecting { return }
            self?.statuses[accountID] = status
            if status == .reauthRequired || status == .error { self?.inboxCounts[accountID] = nil }
            if let error {
                self?.connectionErrors[accountID] = error
            } else if status.clearsLastError {
                self?.connectionErrors[accountID] = nil
            }
            self?.publish()
        }
    }

    nonisolated func monitor(_ accountID: UUID, didNotify _: MessageHeader, result: NotificationPostResult) {
        Task { @MainActor [weak self] in
            if let message = result.userMessage {
                self?.notificationErrors[accountID] = message
            } else {
                self?.notificationErrors[accountID] = nil
            }
            self?.publish()
        }
    }

    nonisolated func monitor(_ accountID: UUID, didUpdateInboxCount count: Int?, mode: MenuBarBadgeMode) {
        Task { @MainActor [weak self] in
            // A count queued before a mode switch must not outlive it.
            guard let self, mode == self.badgeMode else { return }
            let isEnabled = self.accounts.contains { $0.id == accountID && $0.isEnabled }
            let newCount = isEnabled ? count : nil
            guard self.inboxCounts[accountID] != newCount else { return }
            self.inboxCounts[accountID] = newCount
            self.publish()
        }
    }
}

private extension MonitorStatus {
    var clearsLastError: Bool {
        switch self {
        case .signedOut, .connected:
            return true
        case .connecting, .reconnecting, .reauthRequired, .error:
            return false
        }
    }
}
