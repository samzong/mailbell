import Foundation
@testable import mailbell
import Network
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

    func testRejectsMalformedPercentEncodingWithoutCrashing() async throws {
        XCTAssertNil(LoopbackHTTP.parseQueryItems("state=abc&code=%2"))
        XCTAssertNil(LoopbackHTTP.parseQueryItems("state=abc&code=%GG"))
        XCTAssertEqual(
            LoopbackHTTP.parseQueryItems("state=s1&code=a%2Fb%3Dc"),
            [URLQueryItem(name: "state", value: "s1"), URLQueryItem(name: "code", value: "a/b=c")]
        )

        let server = LoopbackServer()
        try await server.start(expectedState: "state-ok")
        let port = await server.port
        let waitTask = Task { try await server.waitForCallback(timeout: 5) }

        let badResponse = try await sendRawHTTP(
            port: port,
            chunks: ["GET /oauth/callback?state=state-ok&code=%2 HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n"]
        )
        XCTAssertTrue(badResponse.hasPrefix("HTTP/1.1 400 Bad Request"))

        // Malformed request did not consume the callback; a split valid request still completes it.
        let goodResponse = try await sendRawHTTP(
            port: port,
            chunks: [
                "GET /oauth/callback?state=state-ok&code=part",
                "%2Fcomplete HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n"
            ]
        )
        XCTAssertTrue(goodResponse.hasPrefix("HTTP/1.1 200 OK"))

        let callback = try await waitTask.value
        XCTAssertEqual(callback, LoopbackServer.Callback(code: "part/complete"))
    }

    private func sendRawHTTP(port: UInt16, chunks: [String]) async throws -> String {
        let connection = NWConnection(
            host: .ipv4(.loopback),
            port: NWEndpoint.Port(rawValue: port)!,
            using: .tcp
        )
        let queue = DispatchQueue(label: "com.samzong.mailbell.test.http")
        let pending = PendingConnectContinuation()

        try await withCheckedThrowingContinuation { cont in
            pending.store(cont)
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    pending.finish(throwing: nil)
                case .failed(let error):
                    pending.finish(throwing: error)
                case .cancelled:
                    pending.finish(throwing: IMAPConnection.ConnectionError.closed)
                default:
                    break
                }
            }
            connection.start(queue: queue)
        }
        defer { connection.cancel() }

        for (index, chunk) in chunks.enumerated() {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                connection.send(content: Data(chunk.utf8), completion: .contentProcessed { error in
                    if let error { cont.resume(throwing: error) } else { cont.resume() }
                })
            }
            if index + 1 < chunks.count {
                try await Task.sleep(nanoseconds: 25_000_000)
            }
        }

        let responseData: Data = try await withCheckedThrowingContinuation { cont in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { data, _, _, error in
                if let error {
                    cont.resume(throwing: error)
                } else {
                    cont.resume(returning: data ?? Data())
                }
            }
        }
        return String(data: responseData, encoding: .utf8) ?? ""
    }
}
