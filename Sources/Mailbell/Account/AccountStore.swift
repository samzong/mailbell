import Foundation

final class AccountStore {
    private let userDefaults: UserDefaults
    private let migrateLegacySecrets: Bool
    private let accountsKey = "mailbell.accounts"
    private let legacyEmailKey = "mailbell.accountEmail"

    init(userDefaults: UserDefaults = .standard, migrateLegacySecrets: Bool = true) {
        self.userDefaults = userDefaults
        self.migrateLegacySecrets = migrateLegacySecrets
    }

    func loadAccounts() -> [MailAccount] {
        if let data = userDefaults.data(forKey: accountsKey) {
            let entries = Self.decodeEntries(data)
            let accounts = entries.compactMap(\.account)
            if accounts.count < entries.count {
                Log.error("Skipped \(entries.count - accounts.count) saved account(s) this version cannot read.")
            }
            return accounts
        }

        guard let legacyEmail = userDefaults.string(forKey: legacyEmailKey), !legacyEmail.isEmpty else {
            return []
        }

        let account = MailAccount(providerID: .gmail, email: legacyEmail)
        saveAccounts([account])
        if migrateLegacySecrets {
            TokenStore.migrateLegacyTokens(to: account.id)
            CheckpointStore.migrateLegacyCheckpoint(to: account.id)
        }
        return [account]
    }

    func saveAccounts(_ accounts: [MailAccount]) {
        guard var data = try? JSONEncoder().encode(accounts) else { return }
        let savedIDs = Set(accounts.map(\.id))
        let unreadable = unreadableEntries().filter { entry in
            Self.storedID(of: entry).map { !savedIDs.contains($0) } ?? true
        }
        if !unreadable.isEmpty {
            guard let encoded = try? JSONSerialization.jsonObject(with: data) as? [Any],
                  let merged = try? JSONSerialization.data(withJSONObject: encoded + unreadable) else { return }
            data = merged
        }
        userDefaults.set(data, forKey: accountsKey)
    }

    /// The id of a stored account this build cannot read. Signing in again
    /// under that id replaces the entry and reuses its Keychain session and
    /// checkpoint instead of leaving them behind.
    func unreadableAccountID(providerID: MailProviderID, email: String) -> UUID? {
        unreadableEntries().lazy.compactMap { entry -> UUID? in
            guard let fields = entry as? [String: Any],
                  fields["providerID"] as? String == providerID.rawValue,
                  let storedEmail = fields["email"] as? String,
                  storedEmail.caseInsensitiveCompare(email) == .orderedSame else { return nil }
            return Self.storedID(of: entry)
        }.first
    }

    /// The ids of stored accounts this build cannot read but can sign in to
    /// again. Signing in reuses their checkpoints, so those must stay current.
    func unreadableAccountIDs() -> [UUID] {
        unreadableEntries().compactMap { entry in
            guard let fields = entry as? [String: Any],
                  (fields["providerID"] as? String).flatMap(MailProviderID.init(rawValue:)) != nil else { return nil }
            return Self.storedID(of: entry)
        }
    }

    /// Stored accounts this build cannot decode, such as ones a newer version
    /// wrote. Saving keeps each one unless an account with its id is saved.
    private func unreadableEntries() -> [Any] {
        guard let data = userDefaults.data(forKey: accountsKey),
              let stored = try? JSONSerialization.jsonObject(with: data) as? [Any] else { return [] }
        return zip(stored, Self.decodeEntries(data)).filter { $1.account == nil }.map(\.0)
    }

    private static func storedID(of entry: Any) -> UUID? {
        ((entry as? [String: Any])?["id"] as? String).flatMap(UUID.init(uuidString:))
    }

    private static func decodeEntries(_ data: Data) -> [StoredEntry] {
        (try? JSONDecoder().decode([StoredEntry].self, from: data)) ?? []
    }

    private struct StoredEntry: Decodable {
        let account: MailAccount?

        init(from decoder: Decoder) {
            account = try? MailAccount(from: decoder)
        }
    }

    func upsert(_ account: MailAccount) -> [MailAccount] {
        var accounts = loadAccounts()
        if let index = accounts.firstIndex(where: { $0.id == account.id }) {
            accounts[index] = account
        } else {
            accounts.append(account)
        }
        saveAccounts(accounts)
        return accounts
    }

    func remove(accountID: UUID) -> [MailAccount] {
        let accounts = loadAccounts().filter { $0.id != accountID }
        saveAccounts(accounts)
        return accounts
    }
}
