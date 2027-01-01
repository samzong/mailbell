import SwiftUI

/// Menu commands that open several inboxes. Hidden with fewer than two
/// enabled accounts, where an account row already does the same.
struct OpenInboxesCommands: View {
    struct Command: Equatable {
        let title: String
        let includeAll: Bool

        @MainActor
        func run(on appState: AppState) {
            appState.openInboxes(includeAll: includeAll)
        }
    }

    @ObservedObject var appState: AppState

    var body: some View {
        ForEach(Self.commands(for: appState.accounts, badgeMode: appState.badgeMode), id: \.title) { command in
            Button(command.title) { command.run(on: appState) }
                .disabled(appState.isOpeningInboxes)
        }
    }

    /// `Open All Inboxes`, preceded by a command for the inboxes with a count
    /// when that would skip at least one.
    static func commands(for states: [AccountRuntimeState], badgeMode: MenuBarBadgeMode) -> [Command] {
        guard states.filter(\.account.isEnabled).count > 1 else { return [] }
        let openAll = Command(title: "Open All Inboxes", includeAll: true)
        guard InboxOpenPlan(states: states).countedOnly else { return [openAll] }
        let title = badgeMode.countsUnread ? "Open Unread Inboxes" : "Open Inboxes With Mail"
        return [Command(title: title, includeAll: false), openAll]
    }
}
