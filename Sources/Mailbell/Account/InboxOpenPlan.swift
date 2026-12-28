import Foundation

/// The accounts that a menu command for several inboxes opens, in menu order.
struct InboxOpenPlan {
    let accountIDs: [UUID]
    /// True when the counted command should be shown: some inbox has a count
    /// above zero, and at least one inbox known to be at zero is left out.
    let countedOnly: Bool

    /// Disabled accounts are never opened. The counter decides what a count
    /// means: unread mail, or any mail. A zero is trusted only while the
    /// account is connected or connecting, when its row shows no warning.
    init(states: [AccountRuntimeState], includeAll: Bool = false) {
        let enabled = states.inMenuOrder.filter(\.account.isEnabled)
        let hasCount = enabled.contains { ($0.visibleInboxCount?.value ?? 0) > 0 }
        let notKnownEmpty = enabled.filter {
            $0.inboxCount?.value != 0 || ($0.status != .connected && $0.status != .connecting)
        }
        countedOnly = !includeAll && hasCount && notKnownEmpty.count < enabled.count
        accountIDs = (includeAll ? enabled : notKnownEmpty).map(\.id)
    }
}
