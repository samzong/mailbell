import Foundation

struct OAuthConfig: Equatable, Sendable {
    let clientID: String
    let clientSecret: String?

    let scopes = ["https://mail.google.com/", "openid", "email"]

    let authEndpoint = URL(string: "https://accounts.google.com/o/oauth2/v2/auth")!
    let tokenEndpoint = URL(string: "https://oauth2.googleapis.com/token")!
    let userInfoEndpoint = URL(string: "https://openidconnect.googleapis.com/v1/userinfo")!

    var scopeString: String { scopes.joined(separator: " ") }

    private static let clientIDKey = "MAILBELL_GOOGLE_CLIENT_ID"
    private static let clientSecretKey = "MAILBELL_GOOGLE_CLIENT_SECRET"
    private static let bundleClientIDKey = "MailbellGoogleClientID"
    private static let bundleClientSecretKey = "MailbellGoogleClientSecret"

    static func load() -> OAuthConfig? {
        load(
            bundleClientID: Bundle.main.object(forInfoDictionaryKey: bundleClientIDKey) as? String,
            bundleClientSecret: Bundle.main.object(forInfoDictionaryKey: bundleClientSecretKey) as? String,
            environment: ProcessInfo.processInfo.environment,
            dotEnv: readDotEnv()
        )
    }

    static func load(
        bundleClientID: String? = nil,
        bundleClientSecret: String? = nil,
        environment: [String: String],
        dotEnv: [String: String] = [:]
    ) -> OAuthConfig? {
        if let config = make(clientID: bundleClientID, clientSecret: bundleClientSecret) {
            return config
        }
        if let config = make(clientID: environment[clientIDKey], clientSecret: environment[clientSecretKey]) {
            return config
        }
        return make(clientID: dotEnv[clientIDKey], clientSecret: dotEnv[clientSecretKey])
    }

    private static func readDotEnv() -> [String: String] {
        let url = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(".env")
        guard let content = try? String(contentsOf: url, encoding: .utf8) else { return [:] }
        return content
            .split(whereSeparator: \.isNewline)
            .reduce(into: [String: String]()) { result, line in
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                guard !trimmed.isEmpty, !trimmed.hasPrefix("#"), let separator = trimmed.firstIndex(of: "=") else {
                    return
                }
                let key = String(trimmed[..<separator]).trimmingCharacters(in: .whitespaces)
                let rawValue = String(trimmed[trimmed.index(after: separator)...]).trimmingCharacters(in: .whitespaces)
                result[key] = rawValue.strippingMatchingQuotes()
            }
    }

    private static func make(clientID: String?, clientSecret: String?) -> OAuthConfig? {
        guard let clientID = clientID?.trimmingCharacters(in: .whitespacesAndNewlines),
              !clientID.isEmpty else {
            return nil
        }
        let trimmedSecret = clientSecret?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return OAuthConfig(clientID: clientID, clientSecret: trimmedSecret.isEmpty ? nil : trimmedSecret)
    }
}

private extension String {
    func strippingMatchingQuotes() -> String {
        guard count >= 2,
              let first,
              let last,
              (first == "\"" && last == "\"") || (first == "'" && last == "'") else {
            return self
        }
        return String(dropFirst().dropLast())
    }
}
