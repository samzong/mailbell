import Foundation
@testable import mailbell
import XCTest

@MainActor
final class ChromeLaunchTests: XCTestCase {
    func testWaitReturnsOnceReady() async {
        var checks = 0
        let ready = await WebmailOpener.waitForLaunch(timeout: .seconds(5), step: .milliseconds(1)) {
            checks += 1
            return checks == 3
        }
        XCTAssertTrue(ready)
        XCTAssertEqual(checks, 3)
    }

    func testWaitTakesTheWholeTimeoutWhenNeverReady() async {
        let clock = ContinuousClock()
        let start = clock.now
        let ready = await WebmailOpener.waitForLaunch(timeout: .milliseconds(50), step: .milliseconds(10)) { false }
        XCTAssertFalse(ready)
        XCTAssertGreaterThanOrEqual(clock.now - start, .milliseconds(50))
    }

    func testWaitStopsWhenCancelled() async {
        let clock = ContinuousClock()
        let start = clock.now
        let task = Task { await WebmailOpener.waitForLaunch(timeout: .seconds(10), step: .milliseconds(10)) { false } }
        task.cancel()
        let ready = await task.value
        XCTAssertFalse(ready)
        XCTAssertLessThan(clock.now - start, .seconds(2))
    }

    func testBatchWaitsAfterAColdStart() async throws {
        let chrome = FakeChrome(states: [.notRunning, .starting, .starting, .running])
        let outcome = await open(inBatch: true, chrome: chrome)
        XCTAssertEqual(outcome, .opened)
        XCTAssertEqual(chrome.launches.map(\.arguments), [["--profile-directory=Profile 2", Self.url.absoluteString]])
        XCTAssertEqual(chrome.launches.first?.executable.lastPathComponent, "Google Chrome")
        XCTAssertEqual(chrome.stateChecks, 4)
    }

    func testNoWaitWhenChromeIsAlreadyRunning() async {
        let chrome = FakeChrome(states: [.running])
        let outcome = await open(inBatch: true, chrome: chrome)
        XCTAssertEqual(outcome, .opened)
        XCTAssertEqual(chrome.stateChecks, 1)
    }

    func testNoSecondWaitWhenChromeIsStillStarting() async {
        let chrome = FakeChrome(states: [.starting])
        let outcome = await open(inBatch: true, chrome: chrome)
        XCTAssertEqual(outcome, .opened)
        XCTAssertEqual(chrome.stateChecks, 1)
    }

    func testSingleOpenDoesNotWait() async {
        let chrome = FakeChrome(states: [.notRunning])
        let outcome = await open(inBatch: false, chrome: chrome)
        XCTAssertEqual(outcome, .opened)
        XCTAssertEqual(chrome.launches.count, 1)
        XCTAssertEqual(chrome.stateChecks, 1)
    }

    func testTimeoutIsShownOnTheAccount() async {
        let chrome = FakeChrome(states: [.notRunning], timeout: .milliseconds(30))
        let outcome = await open(inBatch: true, chrome: chrome)
        XCTAssertEqual(
            outcome,
            .openedWithFallback(message: "Chrome did not finish starting. The next inbox may not have opened.")
        )
    }

    // MARK: - Fixture

    private static let url = URL(string: "https://mail.google.com/mail/?authuser=a%40example.com")!

    private func open(inBatch: Bool, chrome: FakeChrome) async -> WebmailOpenOutcome {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("ChromeLaunchTests.\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: home) }
        let profile = home.appendingPathComponent("Library/Application Support/Google/Chrome/Profile 2")
        let app = home.appendingPathComponent("Google Chrome.app")
        let executable = app.appendingPathComponent("Contents/MacOS/Google Chrome")
        try? FileManager.default.createDirectory(at: profile, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(
            at: executable.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        FileManager.default.createFile(atPath: executable.path, contents: Data())
        let account = MailAccount(
            providerID: .gmail,
            email: "a@example.com",
            webmailOpenPreference: WebmailOpenPreference(
                browser: .application(bundleIdentifier: BrowserRegistry.chromeBundleID, appPath: app.path),
                chromeProfileDirectory: "Profile 2"
            )
        )
        return await WebmailOpener.open(
            url: Self.url, account: account, waitForChromeLaunch: inBatch, homeDirectory: home, chrome: chrome.launcher
        )
    }
}

/// Plays back a list of Chrome states, repeating the last one, and records
/// launches instead of starting a process.
@MainActor
private final class FakeChrome {
    private var states: [ChromeLauncher.State]
    private let timeout: Duration
    private(set) var stateChecks = 0
    private(set) var launches: [(executable: URL, arguments: [String])] = []

    init(states: [ChromeLauncher.State], timeout: Duration = .seconds(5)) {
        self.states = states
        self.timeout = timeout
    }

    var launcher: ChromeLauncher {
        ChromeLauncher(
            state: { [self] in
                stateChecks += 1
                return states.count > 1 ? states.removeFirst() : states[0]
            },
            run: { [self] executable, arguments in launches.append((executable, arguments)) },
            launchTimeout: timeout
        )
    }
}
