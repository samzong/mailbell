import Foundation

enum IMAPParser {
    /// Parses a FETCH response whose attributes may appear before or after the
    /// header literal (`firstLine` and `trailingLine`). Header bytes are never
    /// scanned for IMAP attributes.
    ///
    /// Trailing-line attribute parsing adapted from martonpaulo/mailbell (MIT).
    static func parseFetch(firstLine: String, trailingLine: String = "", headerBlock: Data) -> MessageHeader? {
        guard parseLiteralSize(firstLine) != nil else { return nil }

        let attributes = trailingLine.isEmpty ? firstLine : "\(firstLine) \(trailingLine)"
        let uid = parseNumber(in: attributes, key: "UID") ?? 0
        let thrid = parseToken(in: attributes, key: "X-GM-THRID")
        // Lossy on purpose: invalid bytes become U+FFFD, so one of them does not
        // cost the sender and subject.
        // swiftlint:disable:next optional_data_string_conversion
        let raw = String(decoding: headerBlock, as: UTF8.self)
        let fields = parseHeaderFields(raw)
        let from = fields["from"]?.last ?? "Unknown sender"
        let subject = MIMEHeaderDecoder.decode(fields["subject"]?.last ?? "(no subject)")
        let mailbox = #/(?:"[^"<>]*"[ \t]*|[^"<>,;:]*)<([^<>\s@,;"]+@[a-zA-Z0-9.-]+)>/#

        let address = from.wholeMatch(of: mailbox).map { String($0.1) }
        return MessageHeader(
            uid: uid,
            from: MIMEHeaderDecoder.decode(from),
            subject: subject,
            date: fields["date"]?.last ?? "",
            gmThreadId: thrid,
            receivedAt: parseInternalDate(attributes),
            senderAddress: address,
            gitHub: GitHubNotification(fields: fields, sender: address ?? from, subject: subject)
        )
    }

    private static let internalDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "d-MMM-yyyy HH:mm:ss Z"
        return formatter
    }()

    /// Parses `INTERNALDATE " 7-Dec-2026 09:30:00 +0000"` (RFC 3501 `date-time`).
    static func parseInternalDate(_ line: String) -> Date? {
        guard let range = line.range(of: "INTERNALDATE \"") else { return nil }
        let value = line[range.upperBound...].prefix { $0 != "\"" }
        return internalDateFormatter.date(from: value.trimmingCharacters(in: .whitespaces))
    }

    static func parseUntagged(_ line: String, suffix: String) -> Int? {
        guard line.hasPrefix("* ") else { return nil }
        let parts = line.dropFirst(2).split(separator: " ")
        guard parts.count >= 2, parts[1].uppercased() == suffix.uppercased(),
              let value = Int(parts[0]) else { return nil }
        return value
    }

    static func parseExpunge(_ line: String) -> Int? {
        parseUntagged(line, suffix: "EXPUNGE")
    }

    static func parseSearchUIDs(_ line: String) -> [Int]? {
        guard line.hasPrefix("* ") else { return nil }
        let parts = line.dropFirst(2).split(separator: " ")
        guard let command = parts.first, command.uppercased() == "SEARCH" else { return nil }
        return parts.dropFirst().compactMap { Int($0) }
    }

    /// Parses `* ESEARCH (TAG "A0001") UID COUNT 42` (RFC 4731).
    static func parseSearchCount(_ line: String) -> Int? {
        guard line.hasPrefix("* ESEARCH ") else { return nil }
        return parseNumber(in: line, key: "COUNT")
    }

    static func parseBracket(_ line: String, key: String) -> Int? {
        guard let range = line.range(of: "[\(key) ") else { return nil }
        let tail = line[range.upperBound...]
        let digits = tail.prefix { $0.isNumber }
        return Int(digits)
    }

    static func parseNumber(in line: String, key: String) -> Int? {
        guard let range = line.range(of: "\(key) ") else { return nil }
        let tail = line[range.upperBound...]
        let digits = tail.prefix { $0.isNumber }
        return Int(digits)
    }

    static func parseToken(in line: String, key: String) -> String? {
        guard let range = line.range(of: "\(key) ") else { return nil }
        let tail = line[range.upperBound...]
        let token = tail.prefix { $0.isNumber || $0.isLetter }
        return token.isEmpty ? nil : String(token)
    }

    static func parseLiteralSize(_ line: String) -> Int? {
        guard let open = line.range(of: "{", options: .backwards),
              let close = line.range(of: "}", options: .backwards),
              open.upperBound < close.lowerBound else { return nil }
        return Int(line[open.upperBound ..< close.lowerBound])
    }

    static func parseHeaderFields(_ raw: String) -> [String: [String]] {
        var fields: [String: [String]] = [:]
        var currentKey: String?
        var currentValue = ""

        func commit() {
            if let key = currentKey {
                fields[key.lowercased(), default: []].append(currentValue.trimmingCharacters(in: .whitespaces))
            }
        }

        for rawLine in raw.split(
            omittingEmptySubsequences: false,
            whereSeparator: { $0 == "\r" || $0 == "\n" || $0 == "\r\n" }
        ) {
            let line = String(rawLine)
            if line.first == " " || line.first == "\t" {
                if currentKey != nil {
                    currentValue += " " + line.trimmingCharacters(in: .whitespaces)
                }
            } else if let colon = line.firstIndex(of: ":") {
                commit()
                currentKey = String(line[..<colon])
                currentValue = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            } else {
                commit()
                currentKey = nil
                currentValue = ""
            }
        }
        commit()
        return fields
    }
}
