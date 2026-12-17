import Foundation

protocol IMAPClientTransport: Sendable {
    func connect() async throws
    func cancel()
    func send(_ line: String) async throws
    func sendRaw(_ text: String) async throws
    func readLine() async throws -> String
    func readBytes(_ count: Int) async throws -> Data
}

/// High-level Gmail IMAP client: XOAUTH2 auth, mailbox select, IDLE, and header
/// fetch. Built on top of a line-oriented `IMAPClientTransport`.
final class IMAPClient {
    enum IMAPError: Error, LocalizedError, Equatable {
        case authFailed(String)
        case selectFailed(String)
        case unexpected(String)
        case timedOut

        var errorDescription: String? {
            switch self {
            case .authFailed(let detail): return "IMAP authentication failed: \(detail)"
            case .selectFailed(let detail): return "IMAP SELECT failed: \(detail)"
            case .unexpected(let detail): return "Unexpected IMAP response: \(detail)"
            case .timedOut: return "IMAP server did not respond in time."
            }
        }
    }

    enum IdleEvent: Equatable, Sendable {
        case newMessages(exists: Int)
        case expunged(sequenceNumber: Int)
        case mailboxChanged
        case timedOut
    }

    /// Ensures `DONE` is sent at most once per IDLE, even though both the timeout
    /// task and the read loop may race to end the IDLE.
    private actor DoneGate {
        private var claimed = false
        func claim() -> Bool {
            if claimed { return false }
            claimed = true
            return true
        }
    }

    private final class TimeoutFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var didTimeOut = false

        func markTimedOut() {
            lock.lock()
            didTimeOut = true
            lock.unlock()
        }

        var isTimedOut: Bool {
            lock.lock()
            defer { lock.unlock() }
            return didTimeOut
        }
    }

    private final class LockedTask: @unchecked Sendable {
        private let lock = NSLock()
        private var task: Task<Void, Never>?
        private var cancelled = false

        func store(_ task: Task<Void, Never>) {
            lock.lock()
            let alreadyCancelled = cancelled
            if !alreadyCancelled {
                self.task = task
            }
            lock.unlock()
            if alreadyCancelled {
                task.cancel()
            }
        }

        func cancel() {
            lock.lock()
            cancelled = true
            let task = self.task
            self.task = nil
            lock.unlock()
            task?.cancel()
        }
    }

    private let connection: any IMAPClientTransport
    private let commandTimeout: TimeInterval
    private let doneResponseTimeout: TimeInterval
    private var tagCounter = 0

    static let defaultCommandTimeout: TimeInterval = 30
    static let defaultDoneResponseTimeout: TimeInterval = 15

    init(
        host: String = "imap.gmail.com",
        port: UInt16 = 993,
        commandTimeout: TimeInterval = IMAPClient.defaultCommandTimeout,
        doneResponseTimeout: TimeInterval = IMAPClient.defaultDoneResponseTimeout
    ) {
        connection = IMAPConnection(host: host, port: port)
        self.commandTimeout = commandTimeout
        self.doneResponseTimeout = doneResponseTimeout
    }

    init(
        connection: any IMAPClientTransport,
        commandTimeout: TimeInterval = IMAPClient.defaultCommandTimeout,
        doneResponseTimeout: TimeInterval = IMAPClient.defaultDoneResponseTimeout
    ) {
        self.connection = connection
        self.commandTimeout = commandTimeout
        self.doneResponseTimeout = doneResponseTimeout
    }

    private func nextTag() -> String {
        tagCounter += 1
        return "A\(String(format: "%04d", tagCounter))"
    }

    func connect() async throws {
        try await withDeadline(commandTimeout) {
            try await connection.connect()
            // Consume the server greeting (`* OK ...`).
            _ = try await connection.readLine()
        }
    }

    func disconnect() {
        connection.cancel()
    }

    // MARK: - Authentication

    func authenticate(email: String, accessToken: String) async throws {
        try await withDeadline(commandTimeout) {
            let authString = "user=\(email)\u{01}auth=Bearer \(accessToken)\u{01}\u{01}"
            let encoded = Data(authString.utf8).base64EncodedString()
            let tag = nextTag()
            try await connection.send("\(tag) AUTHENTICATE XOAUTH2 \(encoded)")

            while true {
                let line = try await connection.readLine()
                if line.hasPrefix("+ ") {
                    // Server returned a base64 error challenge; send an empty line to
                    // let it surface the tagged NO response.
                    try await connection.send("")
                    continue
                }
                if line.hasPrefix("\(tag) OK") { return }
                if line.hasPrefix("\(tag) NO") || line.hasPrefix("\(tag) BAD") {
                    throw IMAPError.authFailed(line)
                }
            }
        }
    }

    // MARK: - Select

    @discardableResult
    func selectInbox() async throws -> MailboxState {
        try await withDeadline(commandTimeout) {
            let tag = nextTag()
            try await connection.send("\(tag) SELECT INBOX")
            var state = MailboxState(uidValidity: 0, uidNext: 0, exists: 0)

            while true {
                let line = try await connection.readLine()
                if let exists = IMAPParser.parseUntagged(line, suffix: "EXISTS") {
                    state.exists = exists
                }
                if let uidValidity = IMAPParser.parseBracket(line, key: "UIDVALIDITY") {
                    state.uidValidity = uidValidity
                }
                if let uidNext = IMAPParser.parseBracket(line, key: "UIDNEXT") {
                    state.uidNext = uidNext
                }
                if line.hasPrefix("\(tag) OK") { return state }
                if line.hasPrefix("\(tag) NO") || line.hasPrefix("\(tag) BAD") {
                    throw IMAPError.selectFailed(line)
                }
            }
        }
    }

    // MARK: - IDLE

    /// Enters IDLE and returns when mailbox state changes or `timeout` elapses
    /// (re-arm window). Guards the post-`DONE` wait with `doneResponseTimeout`
    /// so a half-open socket cannot hang indefinitely.
    func idle(timeout: TimeInterval) async throws -> IdleEvent {
        let tag = nextTag()
        try await withDeadline(commandTimeout) {
            try await connection.send("\(tag) IDLE")
            // Expect the `+ idling` continuation.
            let cont = try await connection.readLine()
            guard cont.hasPrefix("+") else {
                throw IMAPError.unexpected(cont)
            }
        }

        let gate = DoneGate()
        let doneFlag = TimeoutFlag()
        let doneWatchdog = LockedTask()
        let connection = connection
        let doneResponseTimeout = doneResponseTimeout

        let sendDone: @Sendable () async -> Void = {
            guard await gate.claim() else { return }
            doneWatchdog.store(Task {
                let ns = UInt64(max(doneResponseTimeout, 0) * 1_000_000_000)
                try? await Task.sleep(nanoseconds: ns)
                guard !Task.isCancelled else { return }
                doneFlag.markTimedOut()
                connection.cancel()
            })
            try? await connection.sendRaw("DONE\r\n")
        }

        let timeoutTask = Task {
            let ns = UInt64(max(timeout, 0) * 1_000_000_000)
            try? await Task.sleep(nanoseconds: ns)
            guard !Task.isCancelled else { return }
            await sendDone()
        }
        defer {
            timeoutTask.cancel()
            doneWatchdog.cancel()
        }

        var event: IdleEvent?
        do {
            while true {
                let line = try await connection.readLine()
                if let exists = IMAPParser.parseUntagged(line, suffix: "EXISTS") {
                    event = .newMessages(exists: exists)
                    await sendDone()
                } else if let sequenceNumber = IMAPParser.parseExpunge(line) {
                    if event == nil {
                        event = .expunged(sequenceNumber: sequenceNumber)
                    }
                    await sendDone()
                } else if Self.isFlagFetch(line) {
                    if event == nil {
                        event = .mailboxChanged
                    }
                    await sendDone()
                }
                if line.hasPrefix("\(tag) OK") {
                    return event ?? .timedOut
                }
                if line.hasPrefix("\(tag) NO") || line.hasPrefix("\(tag) BAD") {
                    throw IMAPError.unexpected(line)
                }
            }
        } catch {
            if doneFlag.isTimedOut {
                throw IMAPError.timedOut
            }
            throw error
        }
    }

    // MARK: - Fetch headers

    /// Fetches headers for UIDs in `[fromUID, *]` (i.e. UID >= fromUID).
    func fetchHeaders(fromUID: Int) async throws -> [MessageHeader] {
        try await withDeadline(commandTimeout) {
            let tag = nextTag()
            let fields = "BODY.PEEK[HEADER.FIELDS (FROM SUBJECT DATE)]"
            try await connection.send("\(tag) UID FETCH \(fromUID):* (UID X-GM-THRID \(fields))")

            var headers: [MessageHeader] = []
            while true {
                let line = try await connection.readLine()
                if line.hasPrefix("* "), line.uppercased().contains("FETCH") {
                    if let header = try await parseFetch(line) {
                        headers.append(header)
                    }
                    continue
                }
                if line.hasPrefix("\(tag) OK") { break }
                if line.hasPrefix("\(tag) NO") || line.hasPrefix("\(tag) BAD") {
                    throw IMAPError.unexpected(line)
                }
            }
            return headers
        }
    }

    private func parseFetch(_ firstLine: String) async throws -> MessageHeader? {
        guard let literalSize = IMAPParser.parseLiteralSize(firstLine) else {
            return nil
        }
        let block = try await connection.readBytes(literalSize)
        let trailingLine = try await connection.readLine()
        return IMAPParser.parseFetch(firstLine: firstLine, trailingLine: trailingLine, headerBlock: block)
    }

    private static func isFlagFetch(_ line: String) -> Bool {
        let uppercased = line.uppercased()
        return line.hasPrefix("* ") && uppercased.contains("FETCH") && uppercased.contains("FLAGS")
    }

    private func withDeadline<T>(
        _ timeout: TimeInterval,
        operation: () async throws -> T
    ) async throws -> T {
        let flag = TimeoutFlag()
        let connection = connection
        let timer = Task {
            let ns = UInt64(max(timeout, 0) * 1_000_000_000)
            try? await Task.sleep(nanoseconds: ns)
            guard !Task.isCancelled else { return }
            flag.markTimedOut()
            connection.cancel()
        }
        defer { timer.cancel() }

        do {
            return try await operation()
        } catch {
            if flag.isTimedOut {
                throw IMAPError.timedOut
            }
            throw error
        }
    }
}
