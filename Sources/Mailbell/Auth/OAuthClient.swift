import AppKit
import CryptoKit
import Foundation

/// Implements Google's installed-app OAuth flow with PKCE over a loopback redirect.
/// Also handles access-token refresh and fetching the account email.
final class OAuthClient: Sendable {
    enum OAuthError: Error, LocalizedError, Equatable {
        case browserOpenFailed
        case authorizationDenied(String)
        case missingCode
        case tokenExchangeFailed(String)
        case refreshFailed(String)
        case refreshUnavailable(String)
        case noRefreshToken
        case missingEmail
        case secureRandomUnavailable

        var errorDescription: String? {
            switch self {
            case .browserOpenFailed: return "Could not open the browser for sign-in."
            case .authorizationDenied(let detail): return "Authorization denied: \(detail)"
            case .missingCode: return "No authorization code was returned."
            case .tokenExchangeFailed(let detail): return "Token exchange failed: \(detail)"
            case .refreshFailed(let detail): return "Token refresh failed: \(detail)"
            case .refreshUnavailable(let detail): return "Token refresh unavailable: \(detail)"
            case .noRefreshToken: return "No refresh token is stored; sign in again."
            case .missingEmail: return "Could not read the account email."
            case .secureRandomUnavailable: return "Could not generate secure random bytes for sign-in."
            }
        }
    }

    private struct TokenEndpointFailure: Error, LocalizedError {
        let detail: String
        let invalidGrant: Bool

        var errorDescription: String? { detail }
    }

    static let requestTimeout: TimeInterval = 30
    static let resourceTimeout: TimeInterval = 60

    private let config: OAuthConfig
    private let session: URLSession
    private let openBrowser: @MainActor (URL) -> Bool
    private let loopbackServerFactory: @Sendable () -> LoopbackServer

    init(
        config: OAuthConfig,
        session: URLSession? = nil,
        openBrowser: @escaping @MainActor (URL) -> Bool = { NSWorkspace.shared.open($0) },
        loopbackServerFactory: @escaping @Sendable () -> LoopbackServer = { LoopbackServer() }
    ) {
        self.config = config
        self.session = session ?? Self.makeSession()
        self.openBrowser = openBrowser
        self.loopbackServerFactory = loopbackServerFactory
    }

    // MARK: - Interactive sign-in

    /// Runs the full interactive flow and returns tokens plus the account email.
    func signIn() async throws -> (tokens: GoogleTokens, email: String) {
        let verifier = try Self.randomURLSafeString(count: 64)
        let challenge = Self.codeChallenge(for: verifier)
        let state = try Self.randomURLSafeString(count: 24)
        let server = loopbackServerFactory()

        do {
            try await server.start(expectedState: state)
            let redirectURI = await server.redirectURI
            Log.info("OAuth redirect URI: \(redirectURI)")

            guard var comps = URLComponents(url: config.authEndpoint, resolvingAgainstBaseURL: false) else {
                await server.stop()
                throw OAuthError.browserOpenFailed
            }
            comps.queryItems = [
                .init(name: "client_id", value: config.clientID),
                .init(name: "redirect_uri", value: redirectURI),
                .init(name: "response_type", value: "code"),
                .init(name: "scope", value: config.scopeString),
                .init(name: "code_challenge", value: challenge),
                .init(name: "code_challenge_method", value: "S256"),
                .init(name: "state", value: state),
                .init(name: "access_type", value: "offline"),
                .init(name: "prompt", value: "consent")
            ]

            guard let authURL = comps.url, await openBrowser(authURL) else {
                await server.stop()
                throw OAuthError.browserOpenFailed
            }

            let callback = try await server.waitForCallback()
            let tokens = try await exchangeCode(callback.code, verifier: verifier, redirectURI: redirectURI)
            let email = try await fetchEmail(accessToken: tokens.accessToken)
            return (tokens, email)
        } catch {
            await server.stop()
            throw Self.mappedError(from: error)
        }
    }

    // MARK: - Token exchange / refresh

    func exchangeCode(_ code: String, verifier: String, redirectURI: String) async throws -> GoogleTokens {
        let form = tokenForm([
            "client_id": config.clientID,
            "code": code,
            "code_verifier": verifier,
            "grant_type": "authorization_code",
            "redirect_uri": redirectURI
        ])

        do {
            let response: TokenResponse = try await postForm(config.tokenEndpoint, form: form)
            return response.tokens(existingRefreshToken: nil)
        } catch {
            throw OAuthError.tokenExchangeFailed(error.localizedDescription)
        }
    }

    /// Exchanges a refresh token for a fresh access token.
    func refresh(refreshToken: String) async throws -> GoogleTokens {
        let form = tokenForm([
            "client_id": config.clientID,
            "refresh_token": refreshToken,
            "grant_type": "refresh_token"
        ])

        do {
            let response: TokenResponse = try await postForm(config.tokenEndpoint, form: form)
            return response.tokens(existingRefreshToken: refreshToken)
        } catch let failure as TokenEndpointFailure {
            if failure.invalidGrant {
                throw OAuthError.refreshFailed(failure.detail)
            }
            throw OAuthError.refreshUnavailable(failure.detail)
        } catch let oauthError as OAuthError {
            throw oauthError
        } catch {
            throw Self.transientRefreshError(error)
        }
    }

    /// Passes `client_secret` alongside PKCE whenever configured (Google's
    /// Desktop OAuth token endpoint expects it when the client has one).
    func tokenForm(_ fields: [String: String]) -> [String: String] {
        var form = fields
        if let clientSecret = config.clientSecret?.trimmingCharacters(in: .whitespacesAndNewlines),
           !clientSecret.isEmpty {
            form["client_secret"] = clientSecret
        }
        return form
    }

    private func fetchEmail(accessToken: String) async throws -> String {
        var request = URLRequest(url: config.userInfoEndpoint)
        request.timeoutInterval = Self.requestTimeout
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200 ..< 300).contains(http.statusCode) {
            throw OAuthError.missingEmail
        }
        struct UserInfo: Decodable { let email: String? }
        guard let info = try? JSONDecoder().decode(UserInfo.self, from: data),
              let email = info.email,
              !email.isEmpty else {
            throw OAuthError.missingEmail
        }
        return email
    }

    private func postForm<T: Decodable>(_ url: URL, form: [String: String]) async throws -> T {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = Self.requestTimeout
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = form
            .sorted(by: { $0.key < $1.key })
            .map { "\($0.key)=\(Self.urlEncode($0.value))" }
            .joined(separator: "&")
            .data(using: .utf8)

        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200 ..< 300).contains(http.statusCode) {
            let body = String(data: data, encoding: .utf8) ?? "status \(http.statusCode)"
            throw TokenEndpointFailure(
                detail: Self.sanitizedTokenEndpointDetail(statusCode: http.statusCode, body: body),
                invalidGrant: Self.isInvalidGrant(body)
            )
        }
        return try JSONDecoder().decode(T.self, from: data)
    }

    private static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = requestTimeout
        configuration.timeoutIntervalForResource = resourceTimeout
        return URLSession(configuration: configuration)
    }
}

extension OAuthClient {
    private static func mappedError(from error: Error) -> Error {
        guard let loopbackError = error as? LoopbackServer.LoopbackError else {
            return error
        }
        switch loopbackError {
        case .providerError(let detail):
            return OAuthError.authorizationDenied(detail)
        case .missingCode:
            return OAuthError.missingCode
        case .missingState, .stateMismatch:
            return OAuthError.authorizationDenied("state mismatch")
        case .failedToStart, .timedOut, .cancelled:
            return loopbackError
        }
    }

    private static func transientRefreshError(_ error: Error) -> OAuthError {
        if let urlError = error as? URLError, isTransientNetworkError(urlError) {
            return .refreshUnavailable(urlError.localizedDescription)
        }
        return .refreshUnavailable(error.localizedDescription)
    }

    private static func isTransientNetworkError(_ error: URLError) -> Bool {
        switch error.code {
        case .notConnectedToInternet, .networkConnectionLost, .timedOut,
             .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed,
             .internationalRoamingOff, .dataNotAllowed, .secureConnectionFailed:
            return true
        default:
            return false
        }
    }

    private static func isInvalidGrant(_ body: String) -> Bool {
        struct TokenError: Decodable {
            let error: String?
        }
        if let data = body.data(using: .utf8),
           let parsed = try? JSONDecoder().decode(TokenError.self, from: data),
           parsed.error == "invalid_grant" {
            return true
        }
        return body.contains("invalid_grant")
    }

    static func sanitizedTokenEndpointDetail(statusCode: Int, body: String) -> String {
        struct TokenError: Decodable {
            let error: String?
        }
        let allowed = CharacterSet(
            charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-"
        )
        if let data = body.data(using: .utf8),
           let parsed = try? JSONDecoder().decode(TokenError.self, from: data),
           let rawCode = parsed.error?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawCode.isEmpty,
           rawCode.count <= 80,
           rawCode.unicodeScalars.allSatisfy({ allowed.contains($0) }) {
            return "OAuth token endpoint returned \(rawCode) (HTTP \(statusCode))."
        }
        return "OAuth token endpoint returned HTTP \(statusCode)."
    }

    // MARK: - PKCE helpers

    static func randomURLSafeString(
        count: Int,
        copyRandomBytes: (Int, UnsafeMutableRawPointer) -> OSStatus = { count, buffer in
            SecRandomCopyBytes(kSecRandomDefault, count, buffer)
        }
    ) throws -> String {
        guard count > 0 else { throw OAuthError.secureRandomUnavailable }
        var bytes = [UInt8](repeating: 0, count: count)
        let status = bytes.withUnsafeMutableBytes { buffer -> OSStatus in
            guard let baseAddress = buffer.baseAddress else { return errSecParam }
            return copyRandomBytes(count, baseAddress)
        }
        guard status == errSecSuccess else {
            throw OAuthError.secureRandomUnavailable
        }
        return Data(bytes).base64URLEncodedString()
    }

    private static func codeChallenge(for verifier: String) -> String {
        let digest = SHA256.hash(data: Data(verifier.utf8))
        return Data(digest).base64URLEncodedString()
    }

    private static func urlEncode(_ value: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }
}

extension Data {
    func base64URLEncodedString() -> String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
