import Foundation

/// A minimal message header set, just enough to render a notification.
struct MessageHeader: Identifiable, Equatable {
    let uid: Int
    let from: String
    let subject: String
    let date: String
    let gmThreadId: String?
    /// IMAP `INTERNALDATE`: when Gmail received the message.
    var receivedAt: Date?
    var senderAddress: String?
    var gitHub: GitHubNotification?
    var preview: Preview?

    struct Preview: Equatable {
        let text: String?
        let gitHubCommentURL: URL?
        let verificationCode: String?
    }

    var gitHubURL: URL? { preview?.gitHubCommentURL ?? gitHub?.url }

    var id: Int { uid }

    mutating func applyPreview(_ message: MessagePreview) {
        preview = Preview(
            text: message.text,
            gitHubCommentURL: gitHub?.commentURL(in: message.completePlainText),
            verificationCode: VerificationCode.find(subject: subject, body: message.codeText)
        )
    }

    func wasReceived(before date: Date?) -> Bool {
        guard let date, let receivedAt else { return false }
        return receivedAt < date.addingTimeInterval(-10)
    }
}

/// Result of selecting a mailbox; the checkpoint for gap-fill on reconnect.
struct MailboxState {
    var uidValidity: Int
    var uidNext: Int
    var exists: Int
}
