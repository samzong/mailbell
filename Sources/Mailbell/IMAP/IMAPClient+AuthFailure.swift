import Foundation

extension IMAPClient {
    static func classifyAuthFailure(
        tag: String,
        line: String,
        sawSASLErrorChallenge: Bool
    ) -> IMAPError {
        if let code = parseResponseCode(after: "\(tag) NO", in: line) {
            if credentialFailureCodes.contains(code) {
                return .authFailed(line)
            }
            if temporaryAuthFailureCodes.contains(code) {
                return .authUnavailable(line)
            }
        }
        if line.hasPrefix("\(tag) NO"), sawSASLErrorChallenge {
            return .authFailed(line)
        }
        return .authUnavailable(line)
    }

    private static let credentialFailureCodes: Set<String> = [
        "AUTHENTICATIONFAILED",
        "AUTHORIZATIONFAILED",
        "EXPIRED"
    ]

    private static let temporaryAuthFailureCodes: Set<String> = [
        "UNAVAILABLE",
        "SERVERBUG",
        "INUSE",
        "OVERQUOTA",
        "LIMIT"
    ]

    private static func parseResponseCode(after prefix: String, in line: String) -> String? {
        guard line.hasPrefix(prefix) else { return nil }
        let rest = line.dropFirst(prefix.count).drop(while: { $0 == " " })
        guard rest.first == "[" else { return nil }
        let inside = rest.dropFirst()
        guard let end = inside.firstIndex(of: "]") else { return nil }
        let token = inside[..<end].split(separator: " ", maxSplits: 1).first
        return token.map { String($0).uppercased() }
    }
}
