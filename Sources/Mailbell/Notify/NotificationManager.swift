import AppKit
import Foundation
@preconcurrency import UserNotifications

private let notificationWebmailURLKey = "webmailURL"
private let notificationAccountIDKey = "accountID"

enum MailNotification: Sendable {
    case message(MessageHeader)
    case summary(count: Int, lastUID: Int, uidValidity: Int)
}

struct NotificationAuthorizationState: Sendable {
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

enum NotificationPostResult: Sendable {
    case posted
    case muted
    case unavailable(String)
    case notAuthorized(NotificationAuthorizationState)
    case failed(String)
    case missed

    var userMessage: String? {
        switch self {
        case .posted, .muted, .missed:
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
    var copyCodeHandler: @MainActor (String) -> Void = { VerificationCode.copy($0) }

    static let copyCodeIdentifier = "mailbell.copyCode"
    /// Copies without opening Mailbell or Gmail, and only on an unlocked Mac.
    static let copyCodeCategory = UNNotificationCategory(
        identifier: copyCodeIdentifier,
        actions: [
            UNNotificationAction(identifier: copyCodeIdentifier, title: "Copy Code", options: [.authenticationRequired])
        ],
        intentIdentifiers: []
    )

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
            notificationCenter.setNotificationCategories(Self.categories(linkAction: linkAction))
        }
    }

    static func categories(linkAction: NotificationLinkAction?) -> Set<UNNotificationCategory> {
        Set(linkAction.map { [$0.category] } ?? []).union([copyCodeCategory])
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
        _ notification: MailNotification, account: MailAccount, accounts: [MailAccount] = [],
        preferences: UserDefaults = .standard, isCurrent: @Sendable () -> Bool = { true }
    ) async -> NotificationPostResult {
        guard isCurrent() else { return .muted }
        guard isBundled else {
            let accountID = account.id.uuidString
            if case let .message(header) = notification {
                let message = "[notify] New message UID \(header.uid) for account \(accountID)"
                Log.info(message + "; run the packaged app to see it.")
            }
            return .unavailable("Notifications unavailable outside app bundle.")
        }

        let state = await requestAuthorizationIfNeeded()
        guard isCurrent(), !preferences.bool(forKey: AppState.muteNotificationsKey) else { return .muted }
        guard state.canSubmit else {
            let message = state.detail
            Log.error("Notification skipped: \(message)")
            return .notAuthorized(state)
        }

        let request = switch notification {
        case let .message(header):
            self.request(for: header, account: account, accounts: accounts, preferences: preferences)
        case let .summary(count, lastUID, uidValidity):
            summaryRequest(count: count, lastUID: lastUID, uidValidity: uidValidity, account: account)
        }
        return await Self.post(request, isCurrent: isCurrent, submit: add)
    }

    static func post(
        _ request: UNNotificationRequest, isCurrent: () -> Bool,
        submit: (UNNotificationRequest) async -> NotificationPostResult
    ) async -> NotificationPostResult {
        for attempt in 0 ... 2 {
            guard isCurrent() else { return .muted }
            let result = await submit(request)
            guard case .failed = result else { return result }
            if attempt < 2 { try? await Task.sleep(for: .milliseconds(500 * (attempt + 1))) }
        }
        return .missed
    }

    func summaryRequest(count: Int, lastUID: Int, uidValidity: Int, account: MailAccount) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = "\(count) new emails"
        content.body = NotificationText.singleLine(account.email)
        content.sound = .default
        content.userInfo = [
            notificationWebmailURLKey: MailProviderRegistry.provider(for: account.providerID)
                .webmailURL(for: account).absoluteString,
            notificationAccountIDKey: account.id.uuidString
        ]
        return UNNotificationRequest(
            identifier: "mailbell.\(account.id).summary.\(uidValidity).\(lastUID)", content: content, trigger: nil
        )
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
        // With previews off, or when the preview is unavailable, only the subject is searched.
        let code = if let preview = header.preview { preview.verificationCode } else {
            VerificationCode.find(subject: header.subject)
        }
        if content.categoryIdentifier.isEmpty, let code {
            content.categoryIdentifier = Self.copyCodeIdentifier
            content.userInfo[Self.copyCodeIdentifier] = code
        }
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
        if action == Self.copyCodeIdentifier {
            guard content.categoryIdentifier == Self.copyCodeIdentifier,
                  let code = content.userInfo[Self.copyCodeIdentifier] as? String,
                  VerificationCode.isValid(code) else { return }
            copyCodeHandler(code)
            return
        }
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
