import AppKit
import Foundation
import SwiftUI

/// Observable UI state. Owns account supervision and exposes user actions.
@MainActor
final class AppState: ObservableObject {
    @Published private(set) var status: MonitorStatus = .signedOut
    @Published private(set) var accounts: [AccountRuntimeState] = []
    @Published private(set) var lastError: String?
    @Published var badgeMode: MenuBarBadgeMode {
        didSet {
            userDefaults.set(badgeMode.rawValue, forKey: Self.badgeModeKey)
            supervisor.updatePreferences(badgeMode: badgeMode, muteNotifications: muteNotifications)
        }
    }
    @Published var muteNotifications: Bool {
        didSet {
            userDefaults.set(muteNotifications, forKey: Self.muteNotificationsKey)
            supervisor.updatePreferences(badgeMode: badgeMode, muteNotifications: muteNotifications)
        }
    }

    private static let badgeModeKey = "mailbell.menuBarBadgeMode"
    static let muteNotificationsKey = "mailbell.muteNotifications"
    private let userDefaults: UserDefaults
    private let supervisor: AccountSupervisor
    /// True while a command for several inboxes is opening them. The menu
    /// disables those commands meanwhile.
    @Published private(set) var isOpeningInboxes = false
    private(set) var openInboxesTask: Task<Void, Never>?

    init(userDefaults: UserDefaults = .standard, supervisor: AccountSupervisor? = nil) {
        self.userDefaults = userDefaults
        let badgeMode = userDefaults.string(forKey: Self.badgeModeKey).flatMap(MenuBarBadgeMode.init) ?? .off
        let muteNotifications = userDefaults.bool(forKey: Self.muteNotificationsKey)
        self.badgeMode = badgeMode
        self.muteNotifications = muteNotifications

        let resolvedSupervisor = supervisor ?? AccountSupervisor(
            badgeMode: badgeMode,
            muteNotifications: muteNotifications
        )
        self.supervisor = resolvedSupervisor
        resolvedSupervisor.delegate = self
        accounts = resolvedSupervisor.accountStates
        status = resolvedSupervisor.aggregateStatus

        NotificationManager.shared.openLinkHandler = { [weak self] accountID, url in
            await self?.supervisor.openWebmail(accountID: accountID, url: url)
        }
        Task {
            _ = await NotificationManager.shared.requestAuthorizationIfNeeded()
        }
    }

    var hasAccounts: Bool { !accounts.isEmpty }

    var totalBadgeCount: Int {
        accounts.compactMap(\.visibleInboxCount).reduce(0, +)
    }

    var menuBarBadgeText: String? {
        totalBadgeCount > 0 ? "\(totalBadgeCount)" : nil
    }

    func signIn() {
        addGoogleAccount()
    }

    func addGoogleAccount() {
        Task {
            do {
                try await supervisor.addGmailAccount()
                lastError = nil
            } catch {
                lastError = error.localizedDescription
            }
        }
    }

    func reauthenticate(accountID: UUID) {
        Task {
            do {
                try await supervisor.reauthenticate(accountID: accountID)
                lastError = nil
            } catch {
                lastError = error.localizedDescription
            }
        }
    }

    func setAccountEnabled(_ isEnabled: Bool, accountID: UUID) {
        supervisor.setEnabled(isEnabled, accountID: accountID)
    }

    func reconnect(accountID: UUID) {
        supervisor.reconnect(accountID: accountID)
    }

    func reconnectAll() {
        supervisor.forceReconnectAll()
    }

    func removeAccount(accountID: UUID) {
        supervisor.remove(accountID: accountID)
    }

    func updateWebmailPreference(accountID: UUID, preference: WebmailOpenPreference?) {
        supervisor.updateWebmailPreference(accountID: accountID, preference: preference)
    }

    func openGmail(accountID: UUID) {
        Task {
            await supervisor.openGmail(accountID: accountID)
        }
    }

    /// Opens every enabled inbox, or without `includeAll` leaves out those
    /// that `InboxOpenPlan` knows to be at zero.
    func openInboxes(includeAll: Bool) {
        // A second click while inboxes are still opening would open each one twice.
        guard openInboxesTask == nil else { return }
        let plan = InboxOpenPlan(states: accounts, includeAll: includeAll)
        isOpeningInboxes = true
        openInboxesTask = Task { [weak self] in
            await self?.supervisor.openInboxes(accountIDs: plan.accountIDs)
            self?.openInboxesTask = nil
            self?.isOpeningInboxes = false
        }
    }

    func quit() {
        NSApplication.shared.terminate(nil)
    }
}

extension AppState: AccountSupervisorDelegate {
    func accountSupervisorDidUpdate(states: [AccountRuntimeState], aggregateStatus: MonitorStatus) {
        accounts = states
        status = aggregateStatus
    }
}
