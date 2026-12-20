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
        case authUnavailable(String)
        case selectFailed(String)
        case commandRejected(String)
        case unexpected(String)
        case timedOut

        var errorDescription: String? {
            switch self {
            case .authFailed(let detail): return "IMAP authentication failed: \(detail)"
            case .authUnavailable(let detail): return "IMAP authentication temporarily unavailable: \(detail)"
            case .selectFailed(let detail): return "IMAP SELECT failed: \(detail)"
            case .commandRejected(let detail): return "IMAP command rejected: \(detail)"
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
        try await withInactivityTimeout(commandTimeout) { watchdog in
            try await connection.connect()
            watchdog.touch()
            _ = try await connection.readLine()
        }
    }

    func disconnect() {
        connection.cancel()
    }

    // MARK: - Authentication

    func authenticate(email: String, accessToken: String) async throws {
        try await withInactivityTimeout(commandTimeout) { watchdog in
            let authString = "user=\(email)\u{01}auth=Bearer \(accessToken)\u{01}\u{01}"
            let encoded = Data(authString.utf8).base64EncodedString()
            let tag = nextTag()
            try await connection.send("\(tag) AUTHENTICATE XOAUTH2 \(encoded)")

            var sawSASLErrorChallenge = false
            while true {
                let line = try await connection.readLine()
                watchdog.touch()
                if line.hasPrefix("+ ") {
                    sawSASLErrorChallenge = true
                    try await connection.send("")
                    continue
                }
                if line.hasPrefix("\(tag) OK") { return }
                if line.hasPrefix("\(tag) NO") || line.hasPrefix("\(tag) BAD") {
                    throw Self.classifyAuthFailure(
                        tag: tag,
                        line: line,
                        sawSASLErrorChallenge: sawSASLErrorChallenge
                    )
                }
            }
        }
    }

    // MARK: - Select (read-only)

    /// Opens `INBOX` strictly read-only via `EXAMINE` (RFC 3501 §6.3.2),
    /// returning the mailbox checkpoint without permitting flag mutations.
    @discardableResult
    func selectInbox() async throws -> MailboxState {
        try await withInactivityTimeout(commandTimeout) { watchdog in
            let tag = nextTag()
            try await connection.send("\(tag) EXAMINE INBOX")
            var state = MailboxState(uidValidity: 0, uidNext: 0, exists: 0)

            while true {
                let line = try await connection.readLine()
                watchdog.touch()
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

    /// Enters IDLE and returns when `onPush` accepts a mailbox change or `timeout`
    /// elapses (re-arm window). Guards the post-`DONE` wait with `doneResponseTimeout`
    /// so a half-open socket cannot hang indefinitely.
    func idle(
        timeout: TimeInterval,
        onPush: (IdleEvent) -> Bool = { _ in true },
        onStarted: () -> Void = {}
    ) async throws -> IdleEvent {
        let tag = nextTag()
        let earlyEvent = try await enterIdle(tag: tag, onPush: onPush)
        onStarted()

        let gate = IMAPDoneGate()
        let connection = connection
        let doneWatchdog = IMAPActivityWatchdog(timeout: doneResponseTimeout) {
            connection.cancel()
        }

        let sendDone: @Sendable () async -> Void = {
            guard await gate.claim() else { return }
            doneWatchdog.touch()
            try? await connection.sendRaw("DONE\r\n")
        }

        let timeoutTask = Task {
            let nanoseconds = UInt64(max(timeout, 0) * 1_000_000_000)
            try? await Task.sleep(nanoseconds: nanoseconds)
            guard !Task.isCancelled else { return }
            await sendDone()
        }
        defer {
            timeoutTask.cancel()
            doneWatchdog.cancel()
        }

        if earlyEvent != nil { await sendDone() }
        return try await readIdleUntilTagged(
            tag: tag,
            earlyEvent: earlyEvent,
            doneWatchdog: doneWatchdog,
            onPush: onPush,
            sendDone: sendDone
        )
    }

    // MARK: - Fetch headers

    /// Fetches headers for UIDs in `[fromUID, *]` (i.e. UID >= fromUID).
    /// Resets the inactivity deadline on every line/literal read so large
    /// backlogs do not get discarded by a fixed total timeout.
    func fetchHeaders(fromUID: Int, onPush: (IdleEvent) -> Void = { _ in }) async throws -> [MessageHeader] {
        try await withInactivityTimeout(commandTimeout) { watchdog in
            let tag = nextTag()
            let fields = "BODY.PEEK[HEADER.FIELDS (FROM SUBJECT DATE)]"
            try await connection.send("\(tag) UID FETCH \(fromUID):* (UID X-GM-THRID INTERNALDATE \(fields))")

            var headers: [MessageHeader] = []
            while true {
                let line = try await connection.readLine()
                watchdog.touch()
                if line.hasPrefix("* "), line.uppercased().contains("FETCH") {
                    if let header = try await parseFetch(line, watchdog: watchdog) {
                        headers.append(header)
                        continue
                    }
                }
                if let push = Self.parseIdlePush(line) {
                    onPush(push)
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

    func fetchPreview(uid: Int, isEnabled: () -> Bool, onPush: (IdleEvent) -> Void) async throws -> String? {
        guard isEnabled(), let structure = try await previewField("BODYSTRUCTURE", uid: uid, onPush: onPush),
              structure.literal == nil,
              let part = PreviewPart.parse(structure.line, uid: uid),
              isEnabled() else { return nil }

        let field = "BODY.PEEK[\(part.section)]<0.\(MessagePreview.byteLimit)>"
        guard let body = try await previewField(field, uid: uid, onPush: onPush),
              isEnabled(), let data = part.body(in: body.line, literal: body.literal, uid: uid) else { return nil }
        return MessagePreview.decode(data, part: part)
    }

    private func previewField(
        _ field: String, uid: Int, onPush: (IdleEvent) -> Void
    ) async throws -> (line: String, literal: Data?)? {
        try await withInactivityTimeout(min(commandTimeout, 4)) { _ in
            let tag = nextTag()
            try await connection.send("\(tag) UID FETCH \(uid) (UID \(field))")
            var result: (String, Data?)?
            while true {
                var line = try await connection.readLine()
                if line.hasPrefix("\(tag) ") { return line.hasPrefix("\(tag) OK") ? result : nil }
                if line.hasPrefix("* "), line.contains(" FETCH ("), line.contains("BODY") {
                    var literal: Data?
                    while line.hasSuffix("}"), let size = IMAPParser.parseLiteralSize(line) {
                        guard (0...MessagePreview.byteLimit).contains(size) else {
                            throw IMAPError.unexpected("Invalid preview size")
                        }
                        literal = try await connection.readBytes(size)
                        line += try await connection.readLine()
                    }
                    result = (line, literal)
                } else if let push = Self.parseIdlePush(line) {
                    onPush(push)
                }
            }
        }
    }

    private func parseFetch(_ firstLine: String, watchdog: IMAPActivityWatchdog) async throws -> MessageHeader? {
        guard let literalSize = IMAPParser.parseLiteralSize(firstLine) else {
            return nil
        }
        let block = try await connection.readBytes(literalSize)
        watchdog.touch()
        let trailingLine = try await connection.readLine()
        watchdog.touch()
        return IMAPParser.parseFetch(firstLine: firstLine, trailingLine: trailingLine, headerBlock: block)
    }

    private static func isFlagFetch(_ line: String) -> Bool {
        let uppercased = line.uppercased()
        return line.hasPrefix("* ") && uppercased.contains("FETCH") && uppercased.contains("FLAGS")
    }

    private func withInactivityTimeout<T>(
        _ timeout: TimeInterval,
        operation: (IMAPActivityWatchdog) async throws -> T
    ) async throws -> T {
        let connection = connection
        let watchdog = IMAPActivityWatchdog(timeout: timeout) {
            connection.cancel()
        }
        watchdog.touch()
        defer { watchdog.cancel() }

        do {
            return try await operation(watchdog)
        } catch {
            if watchdog.isTimedOut {
                throw IMAPError.timedOut
            }
            throw error
        }
    }
}

extension IMAPClient {
    /// Counts unread messages in the examined mailbox (RFC 4731 `ESEARCH`).
    func searchUnreadCount(onPush: (IdleEvent) -> Void = { _ in }) async throws -> Int {
        try await withInactivityTimeout(commandTimeout) { watchdog in
            let tag = nextTag()
            try await connection.send("\(tag) UID SEARCH RETURN (COUNT) UNSEEN")

            var count = 0
            while true {
                let line = try await connection.readLine()
                watchdog.touch()
                if let total = IMAPParser.parseSearchCount(line) {
                    count = total
                } else if let push = Self.parseIdlePush(line) {
                    onPush(push)
                } else if line.hasPrefix("\(tag) OK") {
                    return count
                } else if line.hasPrefix("\(tag) NO") || line.hasPrefix("\(tag) BAD") {
                    throw IMAPError.commandRejected(line)
                }
            }
        }
    }

    /// Returns a change that `onPush` accepted before the `+` continuation, which
    /// `IDLE` does not repeat.
    private func enterIdle(tag: String, onPush: (IdleEvent) -> Bool) async throws -> IdleEvent? {
        try await withInactivityTimeout(commandTimeout) { watchdog in
            try await connection.send("\(tag) IDLE")
            var event: IdleEvent?
            while true {
                let line = try await connection.readLine()
                watchdog.touch()
                if line.hasPrefix("+") { return event }
                guard line.hasPrefix("* "), !line.uppercased().hasPrefix("* BYE") else {
                    throw IMAPError.unexpected(line)
                }
                if let pushed = Self.parseIdlePush(line), onPush(pushed) {
                    event = Self.mergeIdleEvent(current: event, incoming: pushed)
                }
            }
        }
    }

    private func readIdleUntilTagged(
        tag: String,
        earlyEvent: IdleEvent?,
        doneWatchdog: IMAPActivityWatchdog,
        onPush: (IdleEvent) -> Bool,
        sendDone: @Sendable () async -> Void
    ) async throws -> IdleEvent {
        var event = earlyEvent
        do {
            while true {
                let line = try await connection.readLine()
                if let pushed = Self.parseIdlePush(line), onPush(pushed) {
                    event = Self.mergeIdleEvent(current: event, incoming: pushed)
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
            if doneWatchdog.isTimedOut {
                throw IMAPError.timedOut
            }
            throw error
        }
    }

    private static func parseIdlePush(_ line: String) -> IdleEvent? {
        if let exists = IMAPParser.parseUntagged(line, suffix: "EXISTS") {
            return .newMessages(exists: exists)
        }
        if let sequenceNumber = IMAPParser.parseExpunge(line) {
            return .expunged(sequenceNumber: sequenceNumber)
        }
        if isFlagFetch(line) {
            return .mailboxChanged
        }
        return nil
    }

    private static func mergeIdleEvent(current: IdleEvent?, incoming: IdleEvent) -> IdleEvent {
        if case .newMessages = incoming {
            return incoming
        }
        return current ?? incoming
    }
}
