import AppKit
import Foundation
@preconcurrency import UserNotifications

private let notificationWebmailURLKey = "webmailURL"
private let notificationAccountIDKey = "accountID"

struct NotificationAuthorizationState {
    let isBundled: Bool
    let status: UNAuthorizationStatus

    static let unbundled = NotificationAuthorizationState(isBundled: false, status: .notDetermined)

    var canSubmit: Bool {
        isBundled && (status == .authorized || status == .provisional)
    }

    var summary: String {
        guard isBundled else { return "Unavailable outside app bundle" }
        return status.mailbellDescription
    }

    var detail: String {
        guard isBundled else {
            return "Install and run Mailbell.app to use macOS notifications."
        }
        if status == .denied {
            return "Enable Mailbell in System Settings > Notifications."
        }
        if status == .notDetermined {
            return "Notification permission has not been requested yet."
        }
        return summary
    }
}

enum NotificationPostResult {
    case posted
    case muted
    case unavailable(String)
    case notAuthorized(NotificationAuthorizationState)
    case failed(String)

    var userMessage: String? {
        switch self {
        case .posted, .muted:
            return nil
        case let .unavailable(message):
            return message
        case let .notAuthorized(state):
            return state.detail
        case let .failed(message):
            return message
        }
    }
}

@MainActor
final class NotificationManager: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationManager(linkAction: NotificationLinkAction(
        identifier: "mailbell.openGitHubItem", title: "Open in GitHub", host: "github.com", destination: \.gitHubURL
    ))

    private let linkAction: NotificationLinkAction?
    var openLinkHandler: (@MainActor (UUID?, URL) async -> Void)?

    private var notificationCenter: UNUserNotificationCenter? {
        isBundled ? UNUserNotificationCenter.current() : nil
    }

    private var isBundled: Bool {
        Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
    }

    nonisolated static func webmailURL(for header: MessageHeader, account: MailAccount) -> URL {
        MailProviderRegistry.provider(for: account.providerID).webmailURL(for: header, account: account)
    }

    init(linkAction: NotificationLinkAction? = nil) {
        self.linkAction = linkAction
        super.init()
        if let notificationCenter {
            notificationCenter.delegate = self
            notificationCenter.setNotificationCategories(linkAction.map { [$0.category] } ?? [])
        }
    }

    func authorizationState() async -> NotificationAuthorizationState {
        guard let notificationCenter else { return .unbundled }
        let settings = await notificationCenter.notificationSettings()
        return NotificationAuthorizationState(isBundled: true, status: settings.authorizationStatus)
    }

    func requestAuthorization() async -> NotificationAuthorizationState {
        guard let notificationCenter else {
            Log.info("Notifications unavailable (no app bundle); run the packaged .app for native notifications.")
            return .unbundled
        }
        do {
            let granted = try await notificationCenter.requestAuthorization(options: [.alert, .sound])
            Log.info("Notification authorization granted: \(granted)")
        } catch {
            Log.error("Notification authorization error: \(error.localizedDescription)")
        }
        return await authorizationState()
    }

    func requestAuthorizationIfNeeded() async -> NotificationAuthorizationState {
        let state = await authorizationState()
        guard state.status == .notDetermined else { return state }
        return await requestAuthorization()
    }

    func notify(
        _ header: MessageHeader, account: MailAccount, accounts: [MailAccount] = [],
        preferences: UserDefaults = .standard
    ) async -> NotificationPostResult {
        guard isBundled else {
            // The log is public, so it names the message without its address, sender, subject or link.
            let accountID = account.id.uuidString
            Log.info("[notify] New message UID \(header.uid) for account \(accountID); run the packaged app to see it.")
            return .unavailable("Notifications unavailable outside app bundle.")
        }

        let state = await requestAuthorizationIfNeeded()
        guard state.canSubmit else {
            let message = state.detail
            Log.error("Notification skipped: \(message)")
            return .notAuthorized(state)
        }

        guard !preferences.bool(forKey: AppState.muteNotificationsKey) else { return .muted }
        return await add(request(for: header, account: account, accounts: accounts, preferences: preferences))
    }

    func request(
        for header: MessageHeader, account: MailAccount, accounts: [MailAccount], preferences: UserDefaults = .standard
    ) -> UNNotificationRequest {
        var header = header
        if !preferences.bool(forKey: MessagePreview.preferenceKey) { header.preview = nil }
        let content = UNMutableNotificationContent()
        content.title = NotificationText.title(for: header, account: account, accounts: accounts)
        let subject = NotificationText.singleLine(header.subject)
        if let preview = header.preview?.text {
            content.subtitle = subject
            content.body = preview
        } else {
            content.body = subject
        }
        if let thread = header.gmThreadId.flatMap({ UInt64($0) }), thread > 0 {
            content.threadIdentifier = "mailbell.\(account.id.uuidString).thread.\(thread)"
        }
        content.sound = .default
        content.userInfo = [
            notificationWebmailURLKey: Self.webmailURL(for: header, account: account).absoluteString,
            notificationAccountIDKey: account.id.uuidString
        ]

        linkAction?.apply(to: content, for: header)
        return UNNotificationRequest(
            identifier: "mailbell.\(account.id.uuidString).\(header.uid)",
            content: content,
            trigger: nil
        )
    }

    private func add(_ request: UNNotificationRequest) async -> NotificationPostResult {
        guard let notificationCenter else {
            return .unavailable("Notifications unavailable outside app bundle.")
        }
        do {
            try await notificationCenter.add(request)
            return .posted
        } catch {
            let message = error.localizedDescription
            Log.error("Failed to post notification: \(message)")
            return .failed(message)
        }
    }

    nonisolated func userNotificationCenter(
        _: UNUserNotificationCenter,
        willPresent _: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list, .sound])
    }

    nonisolated func userNotificationCenter(
        _: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        await open(action: response.actionIdentifier, content: response.notification.request.content)
    }

    func open(action: String, content: UNNotificationContent) async {
        guard let url = destination(for: action, in: content) else { return }
        let accountID = (content.userInfo[notificationAccountIDKey] as? String).flatMap(UUID.init(uuidString:))
        if let openLinkHandler {
            await openLinkHandler(accountID, url)
        } else {
            NSWorkspace.shared.open(url)
        }
    }

    func destination(for action: String, in content: UNNotificationContent) -> URL? {
        if action == UNNotificationDefaultActionIdentifier {
            guard let value = content.userInfo[notificationWebmailURLKey] as? String,
                  value.hasPrefix(GmailProvider().webmailURL.absoluteString) else { return nil }
            return URL(string: value)
        }
        return linkAction?.url(for: action, in: content)
    }
}

private extension UNAuthorizationStatus {
    var mailbellDescription: String {
        switch self {
        case .notDetermined:
            return "Not requested"
        case .denied:
            return "Denied"
        case .authorized:
            return "Allowed"
        case .provisional:
            return "Allowed quietly"
        case .ephemeral:
            return "Allowed temporarily"
        @unknown default:
            return "Unknown"
        }
    }
}
