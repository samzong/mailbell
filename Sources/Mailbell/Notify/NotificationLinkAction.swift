import Foundation
import UserNotifications

struct NotificationLinkAction: Sendable {
    let identifier: String
    let title: String
    let host: String
    let destination: @Sendable (MessageHeader) -> URL?

    var category: UNNotificationCategory {
        let action = UNNotificationAction(
            identifier: identifier, title: title, options: [.foreground, .authenticationRequired]
        )
        return UNNotificationCategory(identifier: identifier, actions: [action], intentIdentifiers: [])
    }

    func apply(to content: UNMutableNotificationContent, for header: MessageHeader) {
        guard let url = destination(header), accepts(url) else { return }
        content.categoryIdentifier = identifier
        content.userInfo[identifier] = url.absoluteString
    }

    func url(for action: String, in content: UNNotificationContent) -> URL? {
        guard action == identifier, content.categoryIdentifier == identifier,
              let value = content.userInfo[identifier] as? String,
              let url = URL(string: value), accepts(url) else { return nil }
        return url
    }

    private func accepts(_ url: URL) -> Bool {
        url.scheme == "https" && url.host == host && url.user == nil && url.password == nil && url.port == nil
    }
}
