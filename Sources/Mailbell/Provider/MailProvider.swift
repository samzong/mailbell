import Foundation

struct ProviderCapabilities: Equatable {
    var supportsIdle: Bool
    var supportsThreadLink: Bool
}

protocol MailProvider {
    var id: MailProviderID { get }
    var displayName: String { get }
    var capabilities: ProviderCapabilities { get }
    var webmailURL: URL { get }
    func webmailURL(for account: MailAccount?) -> URL
    func webmailURL(for header: MessageHeader, account: MailAccount?) -> URL
}

struct GmailProvider: MailProvider {
    let id: MailProviderID = .gmail
    let displayName = "Google Gmail"
    let capabilities = ProviderCapabilities(supportsIdle: true, supportsThreadLink: true)
    let webmailURL = URL(string: "https://mail.google.com/")!

    /// Strict query-value characters for `authuser=<encoded-email>` so `+` and
    /// `@` are percent-encoded safely in multi-account Gmail URLs.
    private static let authUserAllowed: CharacterSet = {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return allowed
    }()

    func webmailURL(for account: MailAccount?) -> URL {
        guard let encodedEmail = encodedAuthUser(for: account) else {
            return webmailURL
        }
        return URL(string: "https://mail.google.com/mail/u/0/?authuser=\(encodedEmail)#inbox") ?? webmailURL
    }

    func webmailURL(for header: MessageHeader, account: MailAccount?) -> URL {
        guard let threadID = header.gmThreadId,
              let threadValue = UInt64(threadID, radix: 10) else {
            return webmailURL(for: account)
        }
        let threadHex = String(threadValue, radix: 16)
        if let encodedEmail = encodedAuthUser(for: account) {
            return URL(string: "https://mail.google.com/mail/u/0/?authuser=\(encodedEmail)#inbox/\(threadHex)")
                ?? webmailURL(for: account)
        }
        return URL(string: "https://mail.google.com/mail/u/0/#inbox/\(threadHex)") ?? webmailURL
    }

    private func encodedAuthUser(for account: MailAccount?) -> String? {
        guard let rawEmail = account?.email.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawEmail.isEmpty,
              let encoded = rawEmail.addingPercentEncoding(withAllowedCharacters: Self.authUserAllowed),
              !encoded.isEmpty else {
            return nil
        }
        return encoded
    }
}

enum MailProviderRegistry {
    static func provider(for id: MailProviderID) -> MailProvider {
        switch id {
        case .gmail:
            return GmailProvider()
        }
    }
}
