import Foundation
@testable import mailbell
import XCTest

@MainActor
final class OpenInboxesTests: XCTestCase {
    func testOpensOnlyInboxesWithCountAboveZero() {
        let states = [state("a@example.com", count: 3), state("b@example.com", count: 0)]

        let plan = InboxOpenPlan(states: states)

        XCTAssertEqual(plan.accountIDs, [states[0].id])
        XCTAssertTrue(plan.countedOnly)
    }

    func testZeroIsTrustedOnlyWhileConnectedOrConnecting() {
        let states = [
            state("a@example.com", count: 2),
            state("b@example.com", count: 0, status: .error),
            state("c@example.com", count: 0, status: .reauthRequired),
            state("d@example.com", count: 0, status: .reconnecting),
            state("e@example.com", count: nil),
            state("f@example.com", count: 0),
            state("g@example.com", count: 0, status: .connecting)
        ]

        let plan = InboxOpenPlan(states: states)

        XCTAssertEqual(plan.accountIDs, states.dropLast(2).map(\.id))
        XCTAssertTrue(plan.countedOnly)
    }

    func testOpensEveryInboxWhenEveryCountIsAboveZero() {
        let states = [state("a@example.com", count: 3), state("b@example.com", count: 1)]

        let plan = InboxOpenPlan(states: states)

        XCTAssertEqual(plan.accountIDs, states.map(\.id))
        XCTAssertFalse(plan.countedOnly)
    }

    /// The counted command is hidden in both cases. A click on a menu drawn
    /// before the last count dropped to zero must not open every inbox.
    func testNoCountAboveZeroHidesTheCountedCommand() {
        let zero = [state("a@example.com", count: 0), state("b@example.com", count: 0)]
        XCTAssertEqual(InboxOpenPlan(states: zero).accountIDs, [])
        XCTAssertEqual(InboxOpenPlan(states: zero, includeAll: true).accountIDs, zero.map(\.id))
        XCTAssertFalse(InboxOpenPlan(states: zero).countedOnly)

        let counterOff = [state("a@example.com", count: nil), state("b@example.com", count: nil)]
        XCTAssertEqual(InboxOpenPlan(states: counterOff).accountIDs, counterOff.map(\.id))
        XCTAssertFalse(InboxOpenPlan(states: counterOff).countedOnly)
    }

    /// The supervisor lists accounts by status. The menu rows do not move.
    func testOpensInMenuOrder() {
        let states = [
            state("c@example.com", count: 2, status: .reauthRequired),
            state("B@example.com", count: 0),
            state("a@example.com", count: 1)
        ]

        XCTAssertEqual(states.inMenuOrder.map(\.account.email), ["a@example.com", "B@example.com", "c@example.com"])
        XCTAssertEqual(InboxOpenPlan(states: states).accountIDs, [states[2].id, states[0].id])
        XCTAssertEqual(InboxOpenPlan(states: states, includeAll: true).accountIDs, states.reversed().map(\.id))
    }

    func testIncludingAllOpensEveryEnabledInbox() {
        let states = [
            state("a@example.com", count: 3),
            state("b@example.com", count: 0),
            state("c@example.com", count: 4, isEnabled: false)
        ]

        let plan = InboxOpenPlan(states: states, includeAll: true)

        XCTAssertEqual(plan.accountIDs, [states[0].id, states[1].id])
        XCTAssertFalse(plan.countedOnly)
    }

    func testCommandsNeedTwoEnabledAccounts() {
        let one = [state("a@example.com", count: 3), state("b@example.com", count: 0, isEnabled: false)]
        XCTAssertEqual(OpenInboxesCommands.commands(for: one, badgeMode: .unread), [])
    }

    func testCountedCommandAppearsOnlyWhenItSkipsAnInbox() {
        let openAll = OpenInboxesCommands.Command(title: "Open All Inboxes", includeAll: true)
        let some = [state("a@example.com", count: 3), state("b@example.com", count: 0)]
        XCTAssertEqual(
            OpenInboxesCommands.commands(for: some, badgeMode: .unread),
            [.init(title: "Open Unread Inboxes", includeAll: false), openAll]
        )
        XCTAssertEqual(
            OpenInboxesCommands.commands(for: some, badgeMode: .totalMessages),
            [.init(title: "Open Inboxes With Mail", includeAll: false), openAll]
        )

        let every = [state("a@example.com", count: 3), state("b@example.com", count: 1)]
        XCTAssertEqual(OpenInboxesCommands.commands(for: every, badgeMode: .unread), [openAll])
        let counterOff = [state("a@example.com", count: nil), state("b@example.com", count: nil)]
        XCTAssertEqual(OpenInboxesCommands.commands(for: counterOff, badgeMode: .off), [openAll])
    }

    func testReadMailDoesNotCountAsUnreadWhenTotalIsShown() {
        let states = [state("a@example.com", count: 3, total: 40), state("b@example.com", count: 0, total: 7)]

        XCTAssertEqual(InboxOpenPlan(states: states).accountIDs, [states[0].id])
        XCTAssertEqual(
            OpenInboxesCommands.commands(for: states, badgeMode: .unreadAndTotal).map(\.title),
            ["Open Unread Inboxes", "Open All Inboxes"]
        )
    }

    func testCommandsOpenCountedOrAllInboxes() async {
        let accounts = ["a@example.com", "b@example.com"].map { MailAccount(providerID: .gmail, email: $0) }
        let opened = OpenedRecorder()
        let supervisor = makeSupervisor(accounts: accounts) { url, account, _ in
            opened.record(url: url, email: account?.email)
            return .opened
        }
        let appState = AppState(userDefaults: defaults, supervisor: supervisor)
        appState.badgeMode = .unread
        supervisor.reconnectAllTask?.cancel()
        for (account, count) in zip(accounts, [0, 2]) {
            supervisor.monitor(account.id, didChangeStatus: .connected, error: nil)
            supervisor.monitor(account.id, didUpdateInboxCount: InboxCount(count), mode: .unread)
        }
        await Task.yield()

        let commands = OpenInboxesCommands.commands(for: appState.accounts, badgeMode: appState.badgeMode)
        XCTAssertEqual(commands.map(\.title), ["Open Unread Inboxes", "Open All Inboxes"])

        commands[0].run(on: appState)
        XCTAssertTrue(appState.isOpeningInboxes)
        commands[0].run(on: appState)
        await appState.openInboxesTask?.value
        XCTAssertFalse(appState.isOpeningInboxes)
        XCTAssertEqual(opened.emails, ["b@example.com"])

        commands[1].run(on: appState)
        await appState.openInboxesTask?.value
        XCTAssertEqual(opened.emails, ["b@example.com", "a@example.com", "b@example.com"])
    }

    func testOnlyBatchOpensWaitForChrome() async {
        let accounts = ["a@example.com", "b@example.com"].map { MailAccount(providerID: .gmail, email: $0) }
        var batchFlags: [Bool] = []
        let supervisor = makeSupervisor(accounts: accounts) { _, _, inBatch in
            batchFlags.append(inBatch)
            return .opened
        }

        await supervisor.openInboxes(accountIDs: accounts.map(\.id))
        await supervisor.openGmail(accountID: accounts[0].id)
        await supervisor.openWebmail(accountID: accounts[0].id, url: GmailProvider().webmailURL(for: accounts[0]))

        XCTAssertEqual(batchFlags, [true, false, false, false])
    }

    func testLastEnabledInboxDoesNotWaitForChrome() async {
        let accounts = [
            MailAccount(providerID: .gmail, email: "a@example.com"),
            MailAccount(providerID: .gmail, email: "b@example.com"),
            MailAccount(providerID: .gmail, email: "c@example.com", isEnabled: false)
        ]
        var batchFlags: [Bool] = []
        let supervisor = makeSupervisor(accounts: accounts) { _, _, inBatch in
            batchFlags.append(inBatch)
            return .opened
        }

        await supervisor.openInboxes(accountIDs: accounts.map(\.id))
        await supervisor.openInboxes(accountIDs: [accounts[0].id])

        XCTAssertEqual(batchFlags, [true, false, false])
    }

    func testResultIsIgnoredWhenBrowserChangesDuringOpen() async {
        let account = MailAccount(providerID: .gmail, email: "a@example.com")
        weak var created: AccountSupervisor?
        let supervisor = makeSupervisor(accounts: [account]) { _, _, _ in
            created?.updateWebmailPreference(
                accountID: account.id,
                preference: WebmailOpenPreference(browser: .systemDefault, chromeProfileDirectory: nil)
            )
            return .openedWithFallback(message: "Chrome did not finish starting.")
        }
        created = supervisor

        await supervisor.openGmail(accountID: account.id)

        XCTAssertNil(supervisor.accountStates.first?.webmailOpenError)
    }

    func testResultIsKeptWhenBrowserIsUnchanged() async {
        let account = MailAccount(providerID: .gmail, email: "a@example.com")
        let supervisor = makeSupervisor(accounts: [account]) { _, _, _ in
            .openedWithFallback(message: "Chrome did not finish starting.")
        }

        await supervisor.openGmail(accountID: account.id)

        XCTAssertEqual(supervisor.accountStates.first?.webmailOpenError, "Chrome did not finish starting.")
    }

    func testAccountDisabledWhileOpeningIsSkipped() async {
        let accounts = ["a@example.com", "b@example.com", "c@example.com"]
            .map { MailAccount(providerID: .gmail, email: $0) }
        let opened = OpenedRecorder()
        weak var created: AccountSupervisor?
        let supervisor = makeSupervisor(accounts: accounts) { url, account, _ in
            opened.record(url: url, email: account?.email)
            created?.setEnabled(false, accountID: accounts[1].id)
            return .opened
        }
        created = supervisor

        await supervisor.openInboxes(accountIDs: accounts.map(\.id))

        XCTAssertEqual(opened.emails, ["a@example.com", "c@example.com"])
    }

    func testFailedOpenDoesNotStopTheRest() async {
        let accounts = ["a@example.com", "b@example.com", "c@example.com"]
            .map { MailAccount(providerID: .gmail, email: $0) }
        let opened = OpenedRecorder()
        let supervisor = makeSupervisor(accounts: accounts) { url, account, _ in
            opened.record(url: url, email: account?.email)
            return account?.email == "a@example.com" ? .failed(message: "No browser") : .opened
        }

        await supervisor.openInboxes(accountIDs: accounts.map(\.id))

        XCTAssertEqual(opened.emails, ["a@example.com", "b@example.com", "c@example.com"])
        XCTAssertEqual(opened.urls, accounts.map { GmailProvider().webmailURL(for: $0) })
        let errors = Dictionary(uniqueKeysWithValues: supervisor.accountStates.map {
            ($0.account.email, $0.webmailOpenError)
        })
        XCTAssertEqual(errors, ["a@example.com": "No browser", "b@example.com": nil, "c@example.com": nil])
    }

    private func state(
        _ email: String,
        count: Int?,
        total: Int? = nil,
        status: MonitorStatus = .connected,
        isEnabled: Bool = true
    ) -> AccountRuntimeState {
        AccountRuntimeState(
            account: MailAccount(providerID: .gmail, email: email, isEnabled: isEnabled),
            status: status,
            inboxCount: count.map { InboxCount($0, total: total) }
        )
    }

    private lazy var defaults: UserDefaults = {
        let suiteName = "mailbell.OpenInboxesTests.\(UUID().uuidString)"
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: suiteName) }
        return UserDefaults(suiteName: suiteName)!
    }()

    private func makeSupervisor(
        accounts: [MailAccount],
        webmailOpener: @escaping AccountSupervisor.WebmailOpen
    ) -> AccountSupervisor {
        let store = AccountStore(userDefaults: defaults, migrateLegacySecrets: false)
        store.saveAccounts(accounts)
        return AccountSupervisor(
            configProvider: { OAuthConfig(clientID: "cid", clientSecret: nil) },
            accountStore: store,
            userDefaults: defaults,
            webmailOpener: webmailOpener
        )
    }
}

@MainActor
private final class OpenedRecorder {
    private(set) var emails: [String?] = []
    private(set) var urls: [URL] = []

    func record(url: URL, email: String?) {
        emails.append(email)
        urls.append(url)
    }
}
