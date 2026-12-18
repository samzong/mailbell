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

    static let callbackPath = "/oauth/callback"
    static let defaultCallbackTimeout: TimeInterval = 5 * 60
    private static let bindTimeout: TimeInterval = 5

    private static let fallbackPorts: [UInt16] = [
        49200, 49201, 49202, 49203, 49204,
        8765, 8766, 8767,
        49188, 49189, 49190
    ]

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

    func start(expectedState: String) async throws {
        guard listener == nil else { return }
        let trimmedState = expectedState.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedState.isEmpty else {
            throw LoopbackError.failedToStart
        }

        beginNewCallbackRun()
        self.expectedState = trimmedState
        let runID = callbackRunID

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

        let completion = LoopbackBindCompletion()
        let timeoutTask = Task {
            let nanoseconds = UInt64(Self.bindTimeout * 1_000_000_000)
            try? await Task.sleep(nanoseconds: nanoseconds)
            guard !Task.isCancelled else { return }
            listener.cancel()
            completion.finish(.failure(LoopbackError.failedToStart))
        }
        defer { timeoutTask.cancel() }

        return try await withCheckedThrowingContinuation { cont in
            completion.store(cont)
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if let assigned = listener.port?.rawValue, assigned > 0 {
                        completion.finish(.success(assigned))
                    } else {
                        listener.cancel()
                        completion.finish(.failure(LoopbackError.failedToStart))
                    }
                case .waiting(let error), .failed(let error):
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

    // MARK: - Connection dispatch

    private func handleCallback(
        queryItems: [URLQueryItem],
        callbackRunID runID: Int
    ) -> LoopbackHTTP.PageResponse {
        let outcome = LoopbackHTTP.evaluate(queryItems: queryItems, expectedState: expectedState)
        let accepted = complete(outcome.result, callbackRunID: runID)
        guard accepted else {
            return LoopbackHTTP.PageResponse(
                statusLine: "409 Conflict",
                title: "Mailbell sign-in already handled",
                body: "This sign-in attempt has already completed. You can close this tab."
            )
        }
        return outcome.response
    }
}

extension LoopbackServer {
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

    private nonisolated func acceptConnection(
        _ connection: NWConnection,
        on queue: DispatchQueue,
        callbackRunID runID: Int
    ) {
        connection.start(queue: queue)
        LoopbackHTTP.readRequestLine(from: connection) { [weak self] readResult in
            guard let self else {
                connection.cancel()
                return
            }
            switch readResult {
            case .failure(let error):
                LoopbackHTTP.sendResponse(connection, response: error.response)
            case .success(let requestLine):
                switch LoopbackHTTP.parseRequestLine(requestLine, expectedPath: Self.callbackPath) {
                case .failure(let error):
                    LoopbackHTTP.sendResponse(connection, response: error.response)
                case .success(let parsed):
                    Task {
                        let response = await self.handleCallback(
                            queryItems: parsed.queryItems,
                            callbackRunID: runID
                        )
                        LoopbackHTTP.sendResponse(connection, response: response)
                    }
                }
            }
        }
    }
}
