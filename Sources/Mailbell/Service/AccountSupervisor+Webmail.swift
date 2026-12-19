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
        for accountID in accountIDs where accounts.contains(where: { $0.id == accountID && $0.isEnabled }) {
            guard !Task.isCancelled else { return }
            await openGmail(accountID: accountID, inBatch: true)
        }
    }

    func openWebmail(accountID: UUID?, url: URL) async {
        let account = accountID.flatMap { id in accounts.first(where: { $0.id == id }) }
        await applyWebmailOpen(url: url, account: account, accountID: account?.id ?? accountID)
    }

    private func applyWebmailOpen(url: URL, account: MailAccount?, accountID: UUID?, inBatch: Bool = false) async {
        let outcome = await webmailOpener(url, account, inBatch)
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
