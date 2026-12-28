import Foundation

/// Controls the optional numeric counter displayed beside the menu bar bell icon.
/// Defaults to `.off` so existing users see no unexpected UI changes.
enum MenuBarBadgeMode: String, CaseIterable, Identifiable, Sendable {
    case off
    case unread
    case totalMessages
    case unreadAndTotal

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .off:
            return "Off"
        case .unread:
            return "Unread messages"
        case .totalMessages:
            return "Total inbox messages"
        case .unreadAndTotal:
            return "Unread (total) messages"
        }
    }

    /// True when the count needs an unread lookup on the server.
    var countsUnread: Bool {
        switch self {
        case .unread, .unreadAndTotal:
            return true
        case .off, .totalMessages:
            return false
        }
    }

    var settingsCaption: String {
        switch self {
        case .off, .unread, .totalMessages:
            return "Shows the summed count across enabled accounts beside the menu bar icon, hidden at 0."
        case .unreadAndTotal:
            return "Shows unread messages, then all inbox messages in parentheses, across enabled accounts " +
                "beside the menu bar icon. Hidden when every inbox is empty."
        }
    }
}
