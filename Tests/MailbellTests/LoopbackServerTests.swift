@testable import mailbell
import Foundation
import XCTest

final class LoopbackServerTests: XCTestCase {
    func testIgnoresFaviconAndCompletesOnCallbackPath() async throws {
        let server = LoopbackServer()
        try await server.start(expectedState: "state-123")
        let port = await server.port
        let callbackURL = URL(string: "http://127.0.0.1:\(port)/oauth/callback?state=state-123&code=auth-code-xyz")!
        let faviconURL = URL(string: "http://127.0.0.1:\(port)/favicon.ico")!

        let waitTask = Task { try await server.waitForCallback(timeout: 5) }

        let (_, faviconResponse) = try await URLSession.shared.data(from: faviconURL)
        XCTAssertEqual((faviconResponse as? HTTPURLResponse)?.statusCode, 404)

        let (data, callbackResponse) = try await URLSession.shared.data(from: callbackURL)
        XCTAssertEqual((callbackResponse as? HTTPURLResponse)?.statusCode, 200)
        let html = String(data: data, encoding: .utf8) ?? ""
        XCTAssertTrue(html.contains("Mailbell connected"))

        let callback = try await waitTask.value
        XCTAssertEqual(callback, LoopbackServer.Callback(code: "auth-code-xyz"))
    }

    func testRejectsStateMismatchWithBadRequest() async throws {
        let server = LoopbackServer()
        try await server.start(expectedState: "expected-state")
        let port = await server.port
        let badURL = URL(string: "http://127.0.0.1:\(port)/oauth/callback?state=wrong-state&code=abc")!

        let waitTask = Task { try await server.waitForCallback(timeout: 5) }

        let (data, response) = try await URLSession.shared.data(from: badURL)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 400)
        let html = String(data: data, encoding: .utf8) ?? ""
        XCTAssertFalse(html.contains("Mailbell connected"))

        do {
            _ = try await waitTask.value
            XCTFail("Expected stateMismatch error")
        } catch let error as LoopbackServer.LoopbackError {
            XCTAssertEqual(error, .stateMismatch)
        }
    }

    func testRejectsProviderErrorWithBadRequest() async throws {
        let server = LoopbackServer()
        try await server.start(expectedState: "expected-state")
        let port = await server.port
        let errorURL = URL(string: "http://127.0.0.1:\(port)/oauth/callback?state=expected-state&error=access_denied")!

        let waitTask = Task { try await server.waitForCallback(timeout: 5) }

        let (_, response) = try await URLSession.shared.data(from: errorURL)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 400)

        do {
            _ = try await waitTask.value
            XCTFail("Expected providerError")
        } catch let error as LoopbackServer.LoopbackError {
            XCTAssertEqual(error, .providerError("access_denied"))
        }
    }

    func testTimesOutWhenBrowserNeverRedirects() async throws {
        let server = LoopbackServer()
        try await server.start(expectedState: "state-timeout")

        do {
            _ = try await server.waitForCallback(timeout: 0.1)
            XCTFail("Expected timedOut error")
        } catch let error as LoopbackServer.LoopbackError {
            XCTAssertEqual(error, .timedOut)
        }
    }

    func testCancellationUnblocksWaitForCallback() async throws {
        let server = LoopbackServer()
        try await server.start(expectedState: "state-cancel")

        let task = Task { try await server.waitForCallback(timeout: 30) }
        try await Task.sleep(nanoseconds: 50_000_000)
        task.cancel()

        do {
            _ = try await task.value
            XCTFail("Expected cancelled error")
        } catch let error as LoopbackServer.LoopbackError {
            XCTAssertEqual(error, .cancelled)
        }
    }
}
