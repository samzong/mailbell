import Foundation

/// Controls the optional numeric counter displayed beside the menu bar bell icon.
/// Defaults to `.off` so existing users see no unexpected UI changes.
enum MenuBarBadgeMode: String, CaseIterable, Identifiable, Sendable {
    case off
    case unread
    case totalMessages

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .off:
            return "Off"
        case .unread:
            return "Unread messages"
        case .totalMessages:
            return "Total inbox messages"
        }
    }
}
