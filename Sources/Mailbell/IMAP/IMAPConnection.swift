import Foundation
import Network

/// A line-oriented IMAP transport over implicit TLS (port 993).
///
/// Provides `readLine` for CRLF-terminated protocol lines and `readBytes` for
/// IMAP literals (`{n}`). All reads are fed from a single buffer that is topped
/// up from the network as needed.
///
/// Uses default `NWProtocolTLS.Options()` without a TLS version ceiling so
/// macOS negotiates TLS 1.3 (and post-quantum key exchange on macOS 26+).
final class IMAPConnection: IMAPClientTransport, @unchecked Sendable {
    enum ConnectionError: Error, LocalizedError, Equatable {
        case notReady(String)
        case closed

        var errorDescription: String? {
            switch self {
            case .notReady(let detail):
                return "IMAP connection is not ready: \(detail)"
            case .closed:
                return "IMAP connection closed."
            }
        }
    }

    private let host: NWEndpoint.Host
    private let port: NWEndpoint.Port
    private let connection: NWConnection
    private let queue = DispatchQueue(label: AppIdentity.dispatchQueueLabel("imap"))
    private var buffer = Data()
    private let pendingConnect = PendingConnectContinuation()

    init(host: String, port: UInt16) {
        self.host = NWEndpoint.Host(host)
        guard let validPort = NWEndpoint.Port(rawValue: port) else {
            preconditionFailure("IMAP port \(port) is not a valid network port")
        }
        self.port = validPort

        let tcp = NWProtocolTCP.Options()
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 120
        tcp.keepaliveInterval = 15
        tcp.keepaliveCount = 4

        let tls = NWProtocolTLS.Options()
        let params = NWParameters(tls: tls, tcp: tcp)
        connection = NWConnection(host: self.host, port: self.port, using: params)
    }

    func connect() async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                pendingConnect.store(cont)
                connection.stateUpdateHandler = { [pendingConnect] state in
                    switch state {
                    case .ready:
                        pendingConnect.finish(throwing: nil)
                    case .failed(let error):
                        pendingConnect.finish(throwing: error)
                    case .cancelled:
                        pendingConnect.finish(throwing: ConnectionError.closed)
                    default:
                        break
                    }
                }
                connection.start(queue: queue)
            }
        } onCancel: {
            cancel()
        }
    }

    func cancel() {
        connection.cancel()
        // Leave stateUpdateHandler in place so a delivered .cancelled still
        // resolves, while explicitly finishing here handles cancellation before
        // readiness when Network.framework emits no callback.
        pendingConnect.finish(throwing: ConnectionError.closed)
    }

    func send(_ line: String) async throws {
        try await sendRaw(line + "\r\n")
    }

    func sendRaw(_ text: String) async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                connection.send(content: Data(text.utf8), completion: .contentProcessed { error in
                    if let error {
                        cont.resume(throwing: error)
                    } else {
                        cont.resume()
                    }
                })
            }
        } onCancel: {
            cancel()
        }
    }

    /// Returns the next CRLF-terminated line (without the trailing CRLF).
    func readLine() async throws -> String {
        while true {
            if let range = buffer.range(of: Data("\r\n".utf8)) {
                let lineData = buffer.subdata(in: buffer.startIndex ..< range.lowerBound)
                buffer.removeSubrange(buffer.startIndex ..< range.upperBound)
                guard let line = String(data: lineData, encoding: .utf8) else {
                    throw IMAPClient.IMAPError.unexpected("Invalid IMAP response encoding")
                }
                return line
            }
            try await fill()
        }
    }

    /// Reads exactly `count` bytes (for IMAP literals).
    func readBytes(_ count: Int) async throws -> Data {
        while buffer.count < count {
            try await fill()
        }
        let chunk = buffer.prefix(count)
        buffer.removeFirst(count)
        return Data(chunk)
    }

    private func fill() async throws {
        let data = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Data, Error>) in
                connection.receive(
                    minimumIncompleteLength: 1,
                    maximumLength: 65536,
                    completion: Self.receiveCompletion(resuming: cont)
                )
            }
        } onCancel: {
            cancel()
        }
        buffer.append(data)
    }

    /// The completion `NWConnection` invokes on `queue` with the next chunk.
    static func receiveCompletion(
        resuming cont: CheckedContinuation<Data, Error>
    ) -> @Sendable (Data?, NWConnection.ContentContext?, Bool, NWError?) -> Void {
        { data, _, isComplete, error in
            if let error {
                cont.resume(throwing: error)
            } else if let data, !data.isEmpty {
                cont.resume(returning: data)
            } else if isComplete {
                cont.resume(throwing: ConnectionError.closed)
            } else {
                cont.resume(returning: Data())
            }
        }
    }
}
