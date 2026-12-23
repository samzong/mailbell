import AppKit
import Foundation

@MainActor
enum WebmailOpener {
    static func open(
        url: URL,
        account: MailAccount?,
        waitForChromeLaunch: Bool = false,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        fileManager: FileManager = .default,
        workspace: NSWorkspace = .shared,
        chrome: ChromeLauncher = .system
    ) async -> WebmailOpenOutcome {
        let preference = account?.webmailOpenPreference
        guard let preference else {
            return openWithSystemDefault(url, workspace: workspace)
        }

        switch preference.browser {
        case .systemDefault:
            return openWithSystemDefault(url, workspace: workspace)
        case let .application(bundleIdentifier, appPath):
            let appURL = URL(fileURLWithPath: appPath)
            guard fileManager.fileExists(atPath: appPath) else {
                let outcome = openWithSystemDefault(url, workspace: workspace)
                return mergeFallback(
                    outcome,
                    message: "Selected browser is no longer available."
                )
            }

            if bundleIdentifier == BrowserRegistry.chromeBundleID,
               let profileDirectory = preference.chromeProfileDirectory,
               !profileDirectory.isEmpty {
                return await openChrome(
                    url: url,
                    appURL: appURL,
                    profileDirectory: profileDirectory,
                    context: OpenContext(
                        homeDirectory: homeDirectory,
                        fileManager: fileManager,
                        workspace: workspace,
                        chrome: chrome,
                        waitForChromeLaunch: waitForChromeLaunch
                    )
                )
            }

            return await openWithApplication(url: url, appURL: appURL, workspace: workspace)
        }
    }

    private static func openChrome(
        url: URL,
        appURL: URL,
        profileDirectory: String,
        context: OpenContext
    ) async -> WebmailOpenOutcome {
        guard ChromeProfileStore.profileExists(
            directory: profileDirectory,
            homeDirectory: context.homeDirectory,
            fileManager: context.fileManager
        ) else {
            return mergeFallback(
                await openWithApplication(url: url, appURL: appURL, workspace: context.workspace),
                message: "Selected Chrome profile is no longer available."
            )
        }

        let executable = chromeExecutableURL(appURL: appURL)
        guard context.fileManager.fileExists(atPath: executable.path) else {
            return mergeFallback(
                await openWithApplication(url: url, appURL: appURL, workspace: context.workspace),
                message: "Could not open \(destinationName(for: url)) with the selected Chrome profile."
            )
        }

        let before = context.chrome.state()
        do {
            try context.chrome.run(executable, ["--profile-directory=\(profileDirectory)", url.absoluteString])
        } catch {
            return mergeFallback(
                await openWithApplication(url: url, appURL: appURL, workspace: context.workspace),
                message: "Could not open \(destinationName(for: url)) with the selected Chrome profile."
            )
        }
        // In a batch the next inbox may go through LaunchServices, and Chrome
        // loses that URL while it is still starting from this launch. Only a
        // cold start waits: a Chrome that is already starting, and may never
        // finish, gets no second wait.
        guard context.waitForChromeLaunch, before == .notRunning else { return .opened }
        let isReady = { context.chrome.state() == .running }
        if await waitForLaunch(timeout: context.chrome.launchTimeout, isReady: isReady) { return .opened }
        return .openedWithFallback(message: "Chrome did not finish starting. The next inbox may not have opened.")
    }

    /// Returns true once `isReady`, or false at the deadline or when the task
    /// is cancelled.
    static func waitForLaunch(
        timeout: Duration = .seconds(10),
        step: Duration = .milliseconds(100),
        isReady: () -> Bool
    ) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while !isReady() {
            guard clock.now < deadline, !Task.isCancelled else { return false }
            do { try await Task.sleep(for: step) } catch { return false }
        }
        return true
    }

    private static func chromeExecutableURL(appURL: URL) -> URL {
        appURL.appendingPathComponent("Contents/MacOS/Google Chrome")
    }

    private static func openWithApplication(
        url: URL,
        appURL: URL,
        workspace: NSWorkspace
    ) async -> WebmailOpenOutcome {
        await withCheckedContinuation { continuation in
            let configuration = NSWorkspace.OpenConfiguration()
            workspace.open([url], withApplicationAt: appURL, configuration: configuration) { @Sendable _, error in
                Task { @MainActor in
                    let outcome: WebmailOpenOutcome
                    if error == nil {
                        outcome = .opened
                    } else {
                        outcome = openWithSystemDefault(
                            url,
                            workspace: .shared,
                            fallbackMessage: "Could not open \(destinationName(for: url)) with the selected browser."
                        )
                    }
                    continuation.resume(returning: outcome)
                }
            }
        }
    }

    private static func openWithSystemDefault(
        _ url: URL,
        workspace: NSWorkspace,
        fallbackMessage: String? = nil
    ) -> WebmailOpenOutcome {
        if workspace.open(url) {
            if let fallbackMessage {
                return .openedWithFallback(message: fallbackMessage)
            }
            return .opened
        }
        if let fallbackMessage {
            return .failed(message: fallbackMessage)
        }
        return .failed(message: "Could not open \(destinationName(for: url)).")
    }

    private static func destinationName(for url: URL) -> String {
        url.host == "github.com" ? "GitHub" : "Gmail"
    }

    private static func mergeFallback(_ outcome: WebmailOpenOutcome, message: String) -> WebmailOpenOutcome {
        switch outcome {
        case .opened:
            return .openedWithFallback(message: message)
        case let .openedWithFallback(existing):
            return .openedWithFallback(message: "\(message) \(existing)")
        case .failed:
            return .failed(message: message)
        }
    }

    private struct OpenContext {
        let homeDirectory: URL
        let fileManager: FileManager
        let workspace: NSWorkspace
        let chrome: ChromeLauncher
        let waitForChromeLaunch: Bool
    }
}

/// Starts Chrome with a profile and reports whether it is running. Tests
/// replace it, so no real browser starts.
struct ChromeLauncher: Sendable {
    enum State: Sendable { case notRunning, starting, running }

    let state: @MainActor () -> State
    let run: @MainActor (_ executable: URL, _ arguments: [String]) throws -> Void
    /// How long a batch waits for a cold Chrome to finish starting.
    var launchTimeout: Duration = .seconds(10)

    static let system = ChromeLauncher(
        state: {
            let apps = NSRunningApplication.runningApplications(withBundleIdentifier: BrowserRegistry.chromeBundleID)
            if apps.contains(where: \.isFinishedLaunching) { return .running }
            return apps.isEmpty ? .notRunning : .starting
        },
        run: { executable, arguments in
            let process = Process()
            process.executableURL = executable
            process.arguments = arguments
            try process.run()
        }
    )
}
