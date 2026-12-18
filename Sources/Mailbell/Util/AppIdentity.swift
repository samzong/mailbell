import Foundation

/// Derives bundle-scoped identifiers (Keychain service, logger subsystem,
/// dispatch queue labels) from `Bundle.main.bundleIdentifier` so bundled and
/// unbundled runs never drift from the app's configured identity.
enum AppIdentity {
    static let defaultBundleIdentifier = "com.samzong.mailbell"

    static var bundleIdentifier: String {
        let candidate = Bundle.main.bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let candidate, !candidate.isEmpty else {
            return defaultBundleIdentifier
        }
        return candidate
    }

    static var keychainService: String {
        bundleIdentifier
    }

    static func dispatchQueueLabel(_ component: String) -> String {
        "\(bundleIdentifier).\(component)"
    }
}
