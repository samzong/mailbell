import Foundation
import Network

/// A zero-dependency one-shot loopback HTTP server used to capture the OAuth
/// redirect for the installed-app flow (`http://127.0.0.1:<port>/oauth/callback`).
///
/// Validates HTTP method, callback path (so `/favicon.ico` never consumes the
/// callback), and `state` before rendering the HTML response, and enforces both
/// timeout and task cancellation.
actor LoopbackServer {
    struct Callback: Equatable, Sendable {
        let code: String
    }

    enum LoopbackError: Error, LocalizedError, Equatable {
        case failedToStart
        case timedOut
        case cancelled
        case missingState
        case stateMismatch
        case missingCode
        case providerError(String)

        var errorDescription: String? {
            switch self {
            case .failedToStart:
                return "Could not start the local OAuth callback server."
            case .timedOut:
                return "Google sign-in timed out. Try again from Mailbell."
            case .cancelled:
                return "Google sign-in was cancelled."
            case .missingState, .stateMismatch:
                return "The sign-in response did not match this request. Try again."
            case .missingCode:
                return "No authorization code was returned."
            case .providerError(let detail):
                return "Authorization denied: \(detail)"
            }
        }
    }

    static let callbackPath = "/oauth/callback"
    static let defaultCallbackTimeout: TimeInterval = 5 * 60

    /// Fallback safe ports in case OS ephemeral binding fails or lands on a
    /// browser-restricted port.
    private static let fallbackPorts: [UInt16] = [
        49200, 49201, 49202, 49203, 49204,
        8765, 8766, 8767,
        49188, 49189, 49190
    ]

    /// Ports blocked by Chromium (ERR_UNSAFE_PORT) above 1023 that could
    /// theoretically appear if the OS ephemeral range is non-standard.
    private static let chromiumUnsafePorts: Set<UInt16> = [
        1719, 1720, 1723, 2049, 3659, 4045, 4190, 5060, 5061,
        6000, 6566, 6665, 6666, 6667, 6668, 6669, 6697, 10080
    ]

    private let queue = DispatchQueue(label: AppIdentity.dispatchQueueLabel("loopback"))
    private var listener: NWListener?
    private var callbackContinuation: CheckedContinuation<Callback, Error>?
    private var timeoutTask: Task<Void, Never>?
    private var completedResult: Result<Callback, Error>?
    private var didComplete = false
    private var callbackRunID = 0
    private var expectedState = ""
    private(set) var port: UInt16 = 0

    var redirectURI: String {
        guard port > 0 else {
            preconditionFailure("redirectURI requested before the listener is ready")
        }
        return "http://127.0.0.1:\(port)\(Self.callbackPath)"
    }

    /// Starts listening on IPv4 loopback (`127.0.0.1`) using an OS-assigned
    /// ephemeral port (falling back to known safe ports if needed).
    func start(expectedState: String) async throws {
        guard listener == nil else { return }
        let trimmedState = expectedState.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedState.isEmpty else {
            throw LoopbackError.failedToStart
        }

        beginNewCallbackRun()
        self.expectedState = trimmedState
        let runID = callbackRunID

        // Try OS-assigned ephemeral port first (49152-65535 on macOS).
        if let assigned = try? await bind(port: nil, callbackRunID: runID) {
            if !Self.chromiumUnsafePorts.contains(assigned) {
                port = assigned
                Log.info("OAuth loopback listening on 127.0.0.1:\(assigned)")
                return
            }
            cancelListenerOnly()
        }

        var lastError: Error?
        for candidate in Self.fallbackPorts {
            do {
                let assigned = try await bind(port: candidate, callbackRunID: runID)
                port = assigned
                Log.info("OAuth loopback listening on 127.0.0.1:\(assigned)")
                return
            } catch {
                lastError = error
            }
        }

        await stop()
        Log.error("OAuth loopback failed to bind: \(lastError?.localizedDescription ?? "unknown")")
        throw LoopbackError.failedToStart
    }

    /// Waits for the browser to hit `/oauth/callback` and returns the code once.
    func waitForCallback(timeout: TimeInterval = LoopbackServer.defaultCallbackTimeout) async throws -> Callback {
        let runID = callbackRunID
        do {
            let callback = try await waitForCallbackResult(timeout: timeout, callbackRunID: runID)
            await stop(callbackRunID: runID)
            return callback
        } catch {
            await stop(callbackRunID: runID)
            throw error
        }
    }

    func stop() async {
        await stop(callbackRunID: nil)
    }

    // MARK: - Binding & lifecycle

    private func bind(port candidate: UInt16?, callbackRunID runID: Int) async throws -> UInt16 {
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        let endpointPort: NWEndpoint.Port = candidate.flatMap(NWEndpoint.Port.init(rawValue:)) ?? .any
        params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: endpointPort)

        let listener = try NWListener(using: params)
        self.listener = listener

        listener.newConnectionHandler = { [weak self, queue] connection in
            self?.acceptConnection(connection, on: queue, callbackRunID: runID)
        }

        final class BindCompletion: @unchecked Sendable {
            private let lock = NSLock()
            private var continuation: CheckedContinuation<UInt16, Error>?

            init(_ continuation: CheckedContinuation<UInt16, Error>) {
                self.continuation = continuation
            }

            func finish(_ result: Result<UInt16, Error>) {
                lock.lock()
                let cont = continuation
                continuation = nil
                lock.unlock()
                cont?.resume(with: result)
            }
        }

        let assignedPort: UInt16 = try await withCheckedThrowingContinuation { cont in
            let completion = BindCompletion(cont)

            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if let assigned = listener.port?.rawValue, assigned > 0 {
                        completion.finish(.success(assigned))
                    } else {
                        listener.cancel()
                        completion.finish(.failure(LoopbackError.failedToStart))
                    }
                case .failed(let error):
                    listener.cancel()
                    completion.finish(.failure(error))
                case .cancelled:
                    completion.finish(.failure(LoopbackError.failedToStart))
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }
        return assignedPort
    }

    private func cancelListenerOnly() {
        listener?.stateUpdateHandler = nil
        listener?.newConnectionHandler = nil
        listener?.cancel()
        listener = nil
        port = 0
    }

    private func stop(callbackRunID expectedRunID: Int?) async {
        if let expectedRunID, expectedRunID != callbackRunID {
            return
        }

        callbackRunID += 1
        timeoutTask?.cancel()
        timeoutTask = nil

        if !didComplete {
            didComplete = true
            let continuation = callbackContinuation
            callbackContinuation = nil
            continuation?.resume(throwing: LoopbackError.cancelled)
        } else {
            callbackContinuation = nil
        }
        completedResult = nil
        cancelListenerOnly()
    }

    private func beginNewCallbackRun() {
        callbackRunID += 1
        timeoutTask?.cancel()
        timeoutTask = nil
        let continuation = callbackContinuation
        callbackContinuation = nil
        completedResult = nil
        didComplete = false
        continuation?.resume(throwing: LoopbackError.cancelled)
    }

    private func waitForCallbackResult(timeout: TimeInterval, callbackRunID runID: Int) async throws -> Callback {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Callback, Error>) in
                Task {
                    self.installCallbackContinuation(
                        continuation,
                        timeout: timeout,
                        callbackRunID: runID
                    )
                }
            }
        } onCancel: {
            Task {
                await self.complete(.failure(LoopbackError.cancelled), callbackRunID: runID)
            }
        }
    }

    private func installCallbackContinuation(
        _ continuation: CheckedContinuation<Callback, Error>,
        timeout: TimeInterval,
        callbackRunID runID: Int
    ) {
        guard runID == callbackRunID else {
            continuation.resume(throwing: LoopbackError.cancelled)
            return
        }

        if let result = completedResult {
            completedResult = nil
            continuation.resume(with: result)
            return
        }

        callbackContinuation = continuation
        let clampedTimeout = max(timeout, 0)
        timeoutTask?.cancel()
        timeoutTask = Task { [weak self] in
            let nanoseconds = UInt64(clampedTimeout * 1_000_000_000)
            try? await Task.sleep(nanoseconds: nanoseconds)
            guard !Task.isCancelled else { return }
            await self?.complete(.failure(LoopbackError.timedOut), callbackRunID: runID)
        }
    }

    @discardableResult
    private func complete(_ result: Result<Callback, Error>, callbackRunID runID: Int) -> Bool {
        guard runID == callbackRunID, !didComplete else { return false }
        didComplete = true
        timeoutTask?.cancel()
        timeoutTask = nil

        if let continuation = callbackContinuation {
            callbackContinuation = nil
            continuation.resume(with: result)
        } else {
            completedResult = result
        }
        return true
    }

    // MARK: - HTTP handling

    private nonisolated func acceptConnection(
        _ connection: NWConnection,
        on queue: DispatchQueue,
        callbackRunID runID: Int
    ) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, _, _ in
            guard let self else {
                connection.cancel()
                return
            }
            guard let data,
                  let request = String(data: data, encoding: .utf8),
                  let requestLine = request.split(separator: "\r\n", maxSplits: 1).first else {
                Self.sendResponse(
                    connection,
                    statusLine: "400 Bad Request",
                    title: "Mailbell error",
                    body: "Malformed sign-in request. Please try again from Mailbell."
                )
                return
            }

            let parts = requestLine.split(separator: " ")
            guard parts.count >= 2 else {
                Self.sendResponse(
                    connection,
                    statusLine: "400 Bad Request",
                    title: "Mailbell error",
                    body: "Malformed sign-in request. Please try again from Mailbell."
                )
                return
            }

            let method = String(parts[0]).uppercased()
            let target = String(parts[1])
            let targetParts = target.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
            let path = String(targetParts[0])
            let queryString = targetParts.count > 1 ? String(targetParts[1]) : ""

            guard path == Self.callbackPath else {
                Self.sendResponse(
                    connection,
                    statusLine: "404 Not Found",
                    title: "Not Found",
                    body: "Unexpected callback path."
                )
                return
            }

            guard method == "GET" else {
                Self.sendResponse(
                    connection,
                    statusLine: "405 Method Not Allowed",
                    title: "Method Not Allowed",
                    body: "Only GET callbacks are supported."
                )
                return
            }

            var comps = URLComponents()
            comps.percentEncodedQuery = queryString
            let items = comps.queryItems ?? []

            Task {
                let response = await self.handleCallback(queryItems: items, callbackRunID: runID)
                Self.sendResponse(
                    connection,
                    statusLine: response.statusLine,
                    title: response.title,
                    body: response.body
                )
            }
        }
    }

    private struct HTTPPageResponse {
        let statusLine: String
        let title: String
        let body: String
    }

    private func handleCallback(queryItems: [URLQueryItem], callbackRunID runID: Int) -> HTTPPageResponse {
        let outcome = evaluate(queryItems: queryItems)
        let accepted = complete(outcome.result, callbackRunID: runID)
        guard accepted else {
            return HTTPPageResponse(
                statusLine: "409 Conflict",
                title: "Mailbell sign-in already handled",
                body: "This sign-in attempt has already completed. You can close this tab."
            )
        }
        return outcome.response
    }

    private func evaluate(queryItems: [URLQueryItem]) -> (result: Result<Callback, Error>, response: HTTPPageResponse) {
        let state = queryItems.first(where: { $0.name == "state" })?.value ?? ""
        guard !state.isEmpty else {
            return (
                .failure(LoopbackError.missingState),
                HTTPPageResponse(
                    statusLine: "400 Bad Request",
                    title: "Mailbell sign-in failed",
                    body: "Missing state parameter. Please try again from Mailbell."
                )
            )
        }
        guard state == expectedState else {
            return (
                .failure(LoopbackError.stateMismatch),
                HTTPPageResponse(
                    statusLine: "400 Bad Request",
                    title: "Mailbell sign-in failed",
                    body: "The sign-in response did not match this request. Please try again from Mailbell."
                )
            )
        }
        if let rawError = queryItems.first(where: { $0.name == "error" })?.value, !rawError.isEmpty {
            let safeError = Self.sanitizedProviderError(rawError)
            return (
                .failure(LoopbackError.providerError(safeError)),
                HTTPPageResponse(
                    statusLine: "400 Bad Request",
                    title: "Mailbell sign-in cancelled",
                    body: "Access was not granted. You can close this tab and try again from Mailbell."
                )
            )
        }
        guard let code = queryItems.first(where: { $0.name == "code" })?.value, !code.isEmpty else {
            return (
                .failure(LoopbackError.missingCode),
                HTTPPageResponse(
                    statusLine: "400 Bad Request",
                    title: "Mailbell sign-in failed",
                    body: "No authorization code was returned. Please try again from Mailbell."
                )
            )
        }
        return (
            .success(Callback(code: code)),
            HTTPPageResponse(
                statusLine: "200 OK",
                title: "Mailbell connected",
                body: "You can close this tab and return to Mailbell."
            )
        )
    }

    private static func sanitizedProviderError(_ rawError: String) -> String {
        let trimmed = rawError.trimmingCharacters(in: .whitespacesAndNewlines)
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-")
        guard !trimmed.isEmpty,
              trimmed.count <= 80,
              trimmed.unicodeScalars.allSatisfy({ allowed.contains($0) }) else {
            return "provider_error"
        }
        return trimmed
    }

    private nonisolated static func sendResponse(
        _ connection: NWConnection,
        statusLine: String,
        title: String,
        body: String
    ) {
        let html = """
        <!doctype html><html><head><meta charset="utf-8"><title>\(title)</title></head>
        <body style="font-family:-apple-system,sans-serif;text-align:center;padding-top:80px">
        <h2>\(title)</h2><p>\(body)</p></body></html>
        """
        let response = "HTTP/1.1 \(statusLine)\r\n"
            + "Content-Type: text/html; charset=utf-8\r\n"
            + "Content-Length: \(html.utf8.count)\r\n"
            + "Connection: close\r\n\r\n"
            + html
        connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in
            connection.cancel()
        })
    }
}
