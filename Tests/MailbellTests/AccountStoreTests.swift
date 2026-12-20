@testable import mailbell
import XCTest

final class AccountStoreTests: XCTestCase {
    func testLoadsSavedAccounts() {
        let defaults = makeDefaults()
        let store = AccountStore(userDefaults: defaults, migrateLegacySecrets: false)
        let createdAt = Date(timeIntervalSince1970: 1)
        let account = MailAccount(providerID: .gmail, email: "first@example.com", createdAt: createdAt)

        store.saveAccounts([account])

        XCTAssertEqual(store.loadAccounts(), [account])
    }

    func testMigratesLegacyEmailToFirstGmailAccount() {
        let defaults = makeDefaults()
        defaults.set("legacy@example.com", forKey: "mailbell.accountEmail")

        let store = AccountStore(userDefaults: defaults, migrateLegacySecrets: false)
        let accounts = store.loadAccounts()

        XCTAssertEqual(accounts.count, 1)
        XCTAssertEqual(accounts.first?.providerID, .gmail)
        XCTAssertEqual(accounts.first?.email, "legacy@example.com")
        XCTAssertEqual(accounts.first?.isEnabled, true)
        XCTAssertEqual(store.loadAccounts(), accounts)
    }

    func testUpsertReplacesByID() {
        let defaults = makeDefaults()
        let store = AccountStore(userDefaults: defaults, migrateLegacySecrets: false)
        let account = MailAccount(providerID: .gmail, email: "old@example.com")
        let updated = MailAccount(id: account.id, providerID: .gmail, email: "new@example.com")

        _ = store.upsert(account)
        let accounts = store.upsert(updated)

        XCTAssertEqual(accounts.count, 1)
        XCTAssertEqual(accounts.first?.email, "new@example.com")
    }

    func testUndecodableAccountKeepsTheOthersAndSurvivesSaving() throws {
        let defaults = makeDefaults()
        let store = AccountStore(userDefaults: defaults, migrateLegacySecrets: false)
        let first = MailAccount(providerID: .gmail, email: "first@example.com")
        store.saveAccounts([first, MailAccount(providerID: .gmail, email: "second@example.com")])
        try setStoredValue("unknown", forKey: "providerID", ofAccountAt: 1, in: defaults)
        let unreadable = try storedAccounts(in: defaults)[1]

        XCTAssertEqual(store.loadAccounts(), [first])

        let third = MailAccount(providerID: .gmail, email: "third@example.com")
        _ = store.upsert(third)

        XCTAssertEqual(store.loadAccounts(), [first, third])
        let stored = try storedAccounts(in: defaults)
        XCTAssertEqual(stored.count, 3)
        XCTAssertEqual(stored.last as NSDictionary?, unreadable as NSDictionary)
    }

    func testSavingKeepsUndecodableAccountWithSameAddress() throws {
        let defaults = makeDefaults()
        let store = AccountStore(userDefaults: defaults, migrateLegacySecrets: false)
        var readable = MailAccount(providerID: .gmail, email: "me@example.com")
        store.saveAccounts([readable, MailAccount(providerID: .gmail, email: "Me@Example.com")])
        try setStoredValue("unknown", forKey: "providerID", ofAccountAt: 1, in: defaults)

        readable.isEnabled = false
        _ = store.upsert(readable)

        XCTAssertEqual(try storedAccounts(in: defaults).count, 2)
        XCTAssertNil(store.unreadableAccountID(providerID: .gmail, email: "me@example.com"))
    }

    func testSigningInAgainReplacesUndecodableAccountUnderItsID() throws {
        let defaults = makeDefaults()
        let store = AccountStore(userDefaults: defaults, migrateLegacySecrets: false)
        let other = MailAccount(providerID: .gmail, email: "other@example.com")
        let hidden = MailAccount(providerID: .gmail, email: "Me@example.com")
        store.saveAccounts([other, hidden])
        try setStoredValue("not a date", forKey: "createdAt", ofAccountAt: 1, in: defaults)
        XCTAssertEqual(store.loadAccounts(), [other])

        let storedID = store.unreadableAccountID(providerID: .gmail, email: "me@example.com")
        XCTAssertEqual(storedID, hidden.id)
        let signedIn = MailAccount(id: try XCTUnwrap(storedID), providerID: .gmail, email: "me@example.com")
        _ = store.upsert(signedIn)

        XCTAssertEqual(store.loadAccounts(), [other, signedIn])
        XCTAssertEqual(try storedAccounts(in: defaults).count, 2)
    }

    func testListsUndecodableAccountsThatCanSignInAgain() throws {
        let defaults = makeDefaults()
        let store = AccountStore(userDefaults: defaults, migrateLegacySecrets: false)
        let accounts = ["a", "b", "c", "d"].map { MailAccount(providerID: .gmail, email: "\($0)@example.com") }
        store.saveAccounts(accounts)
        try setStoredValue("not a date", forKey: "createdAt", ofAccountAt: 1, in: defaults)
        try setStoredValue("unknown", forKey: "providerID", ofAccountAt: 2, in: defaults)
        try setStoredValue("not a date", forKey: "createdAt", ofAccountAt: 3, in: defaults)
        try setStoredValue("not an id", forKey: "id", ofAccountAt: 3, in: defaults)

        XCTAssertEqual(store.unreadableAccountIDs(), [accounts[1].id])
    }

    func testUndecodableListDoesNotRerunLegacyMigration() throws {
        let defaults = makeDefaults()
        defaults.set("legacy@example.com", forKey: "mailbell.accountEmail")
        let store = AccountStore(userDefaults: defaults, migrateLegacySecrets: false)
        XCTAssertEqual(store.loadAccounts().count, 1)
        try setStoredValue("unknown", forKey: "providerID", ofAccountAt: 0, in: defaults)
        let stored = defaults.data(forKey: "mailbell.accounts")

        XCTAssertEqual(store.loadAccounts(), [])
        XCTAssertEqual(defaults.data(forKey: "mailbell.accounts"), stored)
    }

    private func storedAccounts(in defaults: UserDefaults) throws -> [[String: Any]] {
        let data = try XCTUnwrap(defaults.data(forKey: "mailbell.accounts"))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
    }

    private func setStoredValue(
        _ value: String,
        forKey key: String,
        ofAccountAt index: Int,
        in defaults: UserDefaults
    ) throws {
        var accounts = try storedAccounts(in: defaults)
        accounts[index][key] = value
        try defaults.set(JSONSerialization.data(withJSONObject: accounts), forKey: "mailbell.accounts")
    }

    private func makeDefaults() -> UserDefaults {
        let suiteName = "mailbell.AccountStoreTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        return defaults
    }
}
