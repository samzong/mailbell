import Foundation

extension MailMonitor {
    func submit(
        _ notification: MailNotification, through uid: Int, uidValidity: Int, generation: Int, mutedUntil: Date?
    ) async -> Bool {
        let account = account
        guard let task = runState.beginDelivery(for: generation, operation: { @MainActor [self] in
            let isCurrent: @Sendable () -> Bool = { [self] in
                !Task.isCancelled && stateLock.withLock {
                    !muteNotificationsUnlocked && checkpoint.mutedUntil == mutedUntil
                        && checkpoint.storedUIDValidity == uidValidity
                }
            }
            guard isCurrent() else { return false }
            let result = await notifier(notification, account, isCurrent)
            let current = isCurrent()
            if case .posted = result, !current {
                advanceCheckpoint(to: uid, accountID: account.id, uidValidity: uidValidity)
            }
            guard current else { return false }
            if case .muted = result { return false }
            advanceCheckpoint(to: uid, accountID: account.id, uidValidity: uidValidity)
            delegate?.monitor(account.id, notificationResult: result)
            return true
        }) else { return false }
        return await task.value && runState.isCurrent(generation)
    }
}
