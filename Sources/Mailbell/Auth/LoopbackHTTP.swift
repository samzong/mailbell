import Foundation
import Network

/// Minimal HTTP/1.1 request-line reader, strict query decoder, and HTML
/// responder for `LoopbackServer`. Kept outside the actor so HTTP framing and
/// parsing stay pure, testable, and free of `URLComponents` crash traps.
enum LoopbackHTTP {
    struct PageResponse: Equatable, Sendable {
        let statusLine: String
        let title: String
        let body: String
    }

    struct ParsedRequest: Equatable, Sendable {
        let method: String
        let path: String
        let queryItems: [URLQueryItem]
    }

    enum ParseError: Error, Equatable {
        case malformedRequest
        case unexpectedPath
        case unsupportedMethod
        case invalidPercentEncoding

        var response: PageResponse {
            switch self {
            case .malformedRequest, .invalidPercentEncoding:
                return PageResponse(
                    statusLine: "400 Bad Request",
                    title: "Mailbell error",
                    body: "Malformed sign-in request. Please try again from Mailbell."
                )
            case .unexpectedPath:
                return PageResponse(
                    statusLine: "404 Not Found",
                    title: "Not Found",
                    body: "Unexpected callback path."
                )
            case .unsupportedMethod:
                return PageResponse(
                    statusLine: "405 Method Not Allowed",
                    title: "Method Not Allowed",
                    body: "Only GET callbacks are supported."
                )
            }
        }
    }

    static let maxRequestLineBytes = 8192
    private static let crlf = Data("\r\n".utf8)

    /// Buffers incoming TCP chunks until a complete CRLF-terminated HTTP
    /// request line arrives or `maxRequestLineBytes` is exceeded.
    static func readRequestLine(
        from connection: NWConnection,
        buffer: Data = Data(),
        completion: @escaping @Sendable (Result<String, ParseError>) -> Void
    ) {
        let remaining = maxRequestLineBytes - buffer.count
        guard remaining > 0 else {
            completion(.failure(.malformedRequest))
            return
        }

        connection.receive(minimumIncompleteLength: 1, maximumLength: remaining) { data, _, isComplete, error in
            if error != nil {
                completion(.failure(.malformedRequest))
                return
            }

            var updated = buffer
            if let data, !data.isEmpty {
                updated.append(data)
            }

            if let range = updated.range(of: crlf) {
                let lineData = updated.subdata(in: updated.startIndex ..< range.lowerBound)
                guard let line = String(bytes: lineData, encoding: .utf8) else {
                    completion(.failure(.malformedRequest))
                    return
                }
                completion(.success(line))
                return
            }

            if isComplete || updated.count >= maxRequestLineBytes {
                completion(.failure(.malformedRequest))
                return
            }

            readRequestLine(from: connection, buffer: updated, completion: completion)
        }
    }

    static func parseRequestLine(
        _ requestLine: String,
        expectedPath: String
    ) -> Result<ParsedRequest, ParseError> {
        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else {
            return .failure(.malformedRequest)
        }

        let method = String(parts[0]).uppercased()
        let target = String(parts[1])
        let targetParts = target.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        let path = String(targetParts[0])
        let rawQuery = targetParts.count > 1 ? String(targetParts[1]) : ""

        guard path == expectedPath else {
            return .failure(.unexpectedPath)
        }
        guard method == "GET" else {
            return .failure(.unsupportedMethod)
        }

        guard let queryItems = parseQueryItems(rawQuery) else {
            return .failure(.invalidPercentEncoding)
        }

        return .success(ParsedRequest(method: method, path: path, queryItems: queryItems))
    }

    /// Parses a percent-encoded query string strictly without invoking
    /// `URLComponents.percentEncodedQuery` (which traps on malformed `%` escapes).
    static func parseQueryItems(_ rawQuery: String) -> [URLQueryItem]? {
        guard !rawQuery.isEmpty else { return [] }
        var items: [URLQueryItem] = []

        for pair in rawQuery.split(separator: "&", omittingEmptySubsequences: true) {
            let pieces = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard let name = strictPercentDecode(String(pieces[0])) else {
                return nil
            }
            let value: String?
            if pieces.count == 2 {
                guard let decoded = strictPercentDecode(String(pieces[1])) else {
                    return nil
                }
                value = decoded
            } else {
                value = nil
            }
            items.append(URLQueryItem(name: name, value: value))
        }
        return items
    }

    static func strictPercentDecode(_ raw: String) -> String? {
        let bytes = Array(raw.utf8)
        var index = 0
        while index < bytes.count {
            if bytes[index] == UInt8(ascii: "%") {
                guard index + 2 < bytes.count,
                      isHexDigit(bytes[index + 1]),
                      isHexDigit(bytes[index + 2]) else {
                    return nil
                }
                index += 3
            } else {
                index += 1
            }
        }
        return raw.removingPercentEncoding
    }

    private static func isHexDigit(_ byte: UInt8) -> Bool {
        (byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9"))
            || (byte >= UInt8(ascii: "A") && byte <= UInt8(ascii: "F"))
            || (byte >= UInt8(ascii: "a") && byte <= UInt8(ascii: "f"))
    }

    static func sendResponse(_ connection: NWConnection, response: PageResponse) {
        let html = """
        <!doctype html><html><head><meta charset="utf-8"><title>\(response.title)</title></head>
        <body style="font-family:-apple-system,sans-serif;text-align:center;padding-top:80px">
        <h2>\(response.title)</h2><p>\(response.body)</p></body></html>
        """
        let payload = "HTTP/1.1 \(response.statusLine)\r\n"
            + "Content-Type: text/html; charset=utf-8\r\n"
            + "Content-Length: \(html.utf8.count)\r\n"
            + "Connection: close\r\n\r\n"
            + html
        connection.send(content: Data(payload.utf8), completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    static func evaluate(
        queryItems: [URLQueryItem],
        expectedState: String
    ) -> (result: Result<LoopbackServer.Callback, Error>, response: PageResponse) {
        let state = queryItems.first(where: { $0.name == "state" })?.value ?? ""
        guard !state.isEmpty else {
            return (
                .failure(LoopbackServer.LoopbackError.missingState),
                PageResponse(
                    statusLine: "400 Bad Request",
                    title: "Mailbell sign-in failed",
                    body: "Missing state parameter. Please try again from Mailbell."
                )
            )
        }
        guard state == expectedState else {
            return (
                .failure(LoopbackServer.LoopbackError.stateMismatch),
                PageResponse(
                    statusLine: "400 Bad Request",
                    title: "Mailbell sign-in failed",
                    body: "The sign-in response did not match this request. Please try again from Mailbell."
                )
            )
        }
        if let rawError = queryItems.first(where: { $0.name == "error" })?.value, !rawError.isEmpty {
            let safeError = sanitizedProviderError(rawError)
            return (
                .failure(LoopbackServer.LoopbackError.providerError(safeError)),
                PageResponse(
                    statusLine: "400 Bad Request",
                    title: "Mailbell sign-in cancelled",
                    body: "Access was not granted. You can close this tab and try again from Mailbell."
                )
            )
        }
        guard let code = queryItems.first(where: { $0.name == "code" })?.value, !code.isEmpty else {
            return (
                .failure(LoopbackServer.LoopbackError.missingCode),
                PageResponse(
                    statusLine: "400 Bad Request",
                    title: "Mailbell sign-in failed",
                    body: "No authorization code was returned. Please try again from Mailbell."
                )
            )
        }
        return (
            .success(LoopbackServer.Callback(code: code)),
            PageResponse(
                statusLine: "200 OK",
                title: "Mailbell connected",
                body: "You can close this tab and return to Mailbell."
            )
        )
    }

    static func sanitizedProviderError(_ rawError: String) -> String {
        let trimmed = rawError.trimmingCharacters(in: .whitespacesAndNewlines)
        let allowed = CharacterSet(
            charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-"
        )
        guard !trimmed.isEmpty,
              trimmed.count <= 80,
              trimmed.unicodeScalars.allSatisfy({ allowed.contains($0) }) else {
            return "provider_error"
        }
        return trimmed
    }
}

final class LoopbackBindCompletion: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<UInt16, Error>?
    private var completedResult: Result<UInt16, Error>?

    func store(_ continuation: CheckedContinuation<UInt16, Error>) {
        let early: Result<UInt16, Error>? = lock.withLock {
            if let completedResult { return completedResult }
            self.continuation = continuation
            return nil
        }
        if let early {
            continuation.resume(with: early)
        }
    }

    func finish(_ result: Result<UInt16, Error>) {
        let pending: CheckedContinuation<UInt16, Error>? = lock.withLock {
            guard completedResult == nil else { return nil }
            completedResult = result
            let stored = continuation
            continuation = nil
            return stored
        }
        pending?.resume(with: result)
    }
}
