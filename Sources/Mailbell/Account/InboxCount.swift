/// One reading of the menu bar counter, for one inbox or for several added up.
struct InboxCount: Equatable, Sendable {
    /// Unread or total messages, by counter mode.
    let value: Int
    /// Total messages, set only when the counter shows them beside `value`.
    let total: Int?

    init(_ value: Int, total: Int? = nil) {
        self.value = value
        self.total = total
    }

    /// True when the counter has nothing to show. Read mail left in the inbox
    /// still counts when the total is shown.
    var isZero: Bool { (total ?? value) == 0 }

    var text: String {
        total.map { "\(value) (\($0))" } ?? "\(value)"
    }

    static func sum(_ counts: [InboxCount]) -> InboxCount {
        let totals = counts.compactMap(\.total)
        return InboxCount(
            counts.map(\.value).reduce(0, +),
            total: totals.isEmpty ? nil : totals.reduce(0, +)
        )
    }
}
