import Foundation

extension AccountSupervisor {
    func openGmail(accountID: UUID, inBatch: Bool = false) async {
        guard let account = accounts.first(where: { $0.id == accountID }) else { return }
        let url = MailProviderRegistry.provider(for: account.providerID).webmailURL(for: account)
        await applyWebmailOpen(url: url, account: account, accountID: accountID, inBatch: inBatch)
    }

    /// Opens each inbox in turn. A failed open is recorded on its account and
    /// does not stop the rest. An account disabled meanwhile is skipped.
    func openInboxes(accountIDs: [UUID]) async {
        for (index, accountID) in accountIDs.enumerated() where isEnabledAccount(accountID) {
            guard !Task.isCancelled else { return }
            // Waiting for Chrome only protects the next open, so the last one does not wait.
            let hasNext = accountIDs[(index + 1)...].contains(where: isEnabledAccount)
            await openGmail(accountID: accountID, inBatch: hasNext)
        }
    }

    func openWebmail(accountID: UUID?, url: URL) async {
        let account = accountID.flatMap { id in accounts.first(where: { $0.id == id }) }
        await applyWebmailOpen(url: url, account: account, accountID: account?.id ?? accountID)
    }

    private func applyWebmailOpen(url: URL, account: MailAccount?, accountID: UUID?, inBatch: Bool = false) async {
        let outcome = await webmailOpener(url, account, inBatch)
        // The browser setting may change during the open. The result then
        // describes a browser that is no longer chosen, so it is dropped.
        if let account {
            guard let current = accounts.first(where: { $0.id == account.id }),
                  current.webmailOpenPreference == account.webmailOpenPreference else { return }
        }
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

    private func isEnabledAccount(_ accountID: UUID) -> Bool {
        accounts.contains { $0.id == accountID && $0.isEnabled }
    }
}
