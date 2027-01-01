import Foundation

/// The selected inbox's message count, plus work that pushes left pending while
/// a command was in flight. Both flags start true, so a new session fetches mail
/// and then counts. Only the monitor's run loop touches it.
final class InboxTracker {
    let uidValidity: Int
    private(set) var messageCount: Int
    var hasArrivals = true
    var isCountStale = true

    init(mailbox: MailboxState) {
        messageCount = mailbox.exists
        uidValidity = mailbox.uidValidity
    }

    func apply(_ push: IMAPClient.IdleEvent) {
        switch push {
        case .newMessages(let exists):
            if exists > messageCount { hasArrivals = true }
            messageCount = exists
        case .expunged:
            messageCount = max(messageCount - 1, 0)
        case .mailboxChanged, .timedOut:
            break
        }
    }
}

extension MailMonitorDelegate {
    @MainActor func monitor(_: UUID, notificationResult _: NotificationPostResult) {}
    func monitor(_: UUID, didUpdateInboxCount _: InboxCount?, mode _: MenuBarBadgeMode) {}
}

extension MailMonitor {
    var badgeMode: MenuBarBadgeMode {
        stateLock.withLock { badgeModeUnlocked }
    }

    var muteNotifications: Bool {
        stateLock.withLock { muteNotificationsUnlocked }
    }

    func updatePreferences(badgeMode: MenuBarBadgeMode, muteNotifications: Bool) {
        stateLock.withLock {
            if muteNotificationsUnlocked, !muteNotifications {
                checkpoint.mutedUntil = Date()
            }
            badgeModeUnlocked = badgeMode
            muteNotificationsUnlocked = muteNotifications
        }
    }

    /// Calls `onIdle` each time the server accepts `IDLE`. Backoff resets only
    /// then, or a refused fetch would reconnect about every second.
    func idleLoop(
        client: IMAPClient,
        inbox: InboxTracker,
        generation: Int,
        onIdle: () -> Void
    ) async throws {
        while !Task.isCancelled, runState.isCurrent(generation) {
            try await settle(client: client, inbox: inbox, generation: generation)
            guard runState.isCurrent(generation) else { return }

            _ = try await client.idle(timeout: idleTimeoutProvider(), onPush: { push in
                handlePush(push, inbox: inbox, generation: generation)
                return badgeMode.countsUnread || (inbox.hasArrivals && !muteNotifications)
            }, onStarted: onIdle)
            if badgeMode.countsUnread {
                inbox.isCountStale = true
            }
        }
    }

    /// Notifies new mail and updates the count until no pushes are left over
    /// from the commands it runs. `IDLE` does not repeat those pushes.
    private func settle(client: IMAPClient, inbox: InboxTracker, generation: Int) async throws {
        while !Task.isCancelled, runState.isCurrent(generation) {
            if inbox.hasArrivals {
                inbox.hasArrivals = false
                guard !muteNotifications else { continue }
                try await fetchAndNotify(client: client, inbox: inbox, generation: generation)
            } else if inbox.isCountStale {
                inbox.isCountStale = false
                try await syncCount(client: client, inbox: inbox, generation: generation)
            } else {
                return
            }
        }
    }

    private func notifyInboxCount(_ count: InboxCount?, mode: MenuBarBadgeMode, generation: Int) {
        guard runState.isCurrent(generation) else { return }
        delegate?.monitor(account.id, didUpdateInboxCount: count, mode: mode)
    }

    /// Updates the counter. A rejected command hides the count instead of ending
    /// the session, so notifications keep working.
    private func syncCount(client: IMAPClient, inbox: InboxTracker, generation: Int) async throws {
        let mode = badgeMode
        var count: InboxCount?
        switch mode {
        case .off:
            break
        case .totalMessages:
            count = InboxCount(inbox.messageCount)
        case .unread, .unreadAndTotal:
            do {
                let unread = try await client.searchUnreadCount(
                    onPush: commandPushHandler(inbox: inbox, generation: generation)
                )
                // Read after the lookup, which can report arrivals and removals.
                count = InboxCount(unread, total: mode == .unreadAndTotal ? inbox.messageCount : nil)
            } catch IMAPClient.IMAPError.commandRejected(let detail) {
                Log.error("Inbox count unavailable: \(detail)")
            }
        }
        notifyInboxCount(count, mode: mode, generation: generation)
    }

    private func handlePush(_ push: IMAPClient.IdleEvent, inbox: InboxTracker, generation: Int) {
        inbox.apply(push)
        guard push != .mailboxChanged, badgeMode == .totalMessages else { return }
        notifyInboxCount(InboxCount(inbox.messageCount), mode: .totalMessages, generation: generation)
    }

    /// Handles pushes that arrive while a command other than `IDLE` is running.
    func commandPushHandler(inbox: InboxTracker, generation: Int) -> (IMAPClient.IdleEvent) -> Void {
        { [self] push in
            handlePush(push, inbox: inbox, generation: generation)
            if badgeMode.countsUnread { inbox.isCountStale = true }
        }
    }
}
