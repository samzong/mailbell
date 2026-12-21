import Foundation

struct GitHubNotification: Equatable {
    let url: URL
    private let acceptsComments: Bool

    init?(fields: [String: [String]], sender: String, subject: String) {
        guard sender == "notifications@github.com",
              Self.fieldValues("from", in: fields)?.count == 1,
              Self.fieldValues("subject", in: fields)?.count == 1,
              let results = Self.fieldValues("authentication-results", in: fields),
              results.count == 1, Self.authenticated(results[0]),
              let signatures = Self.fieldValues("dkim-signature", in: fields),
              signatures.count == 1,
              let tags = Self.signatureTags(signatures[0]), let headers = tags["h"] else { return nil }

        let signed = Set(headers.lowercased().split(separator: ":").map { $0.trimmingCharacters(in: .whitespaces) })
        guard signed.isSuperset(of: ["from", "subject"]) else { return nil }
        let pattern = #/
        (?:Re:\s)? \[ ([a-zA-Z0-9][a-zA-Z0-9_-]{0,38}) / ([a-zA-Z0-9._-]{1,100}) \]
        \s .+ \s \( (PR|Issue) \s \# ([1-9][0-9]*) \)
        /#
        guard let match = subject.wholeMatch(of: pattern) else { return nil }
        let (_, owner, repo, kind, number) = match.output
        guard repo != ".", repo != ".." else { return nil }
        let type = kind == "PR" ? "pull" : "issues"
        guard let page = URL(string: "https://github.com/\(owner)/\(repo)/\(type)/\(number)") else { return nil }
        url = page
        let contentType = Self.fieldValues("content-type", in: fields)
        acceptsComments = subject.hasPrefix("Re: ") && tags["l"] == nil && tags["bh"]?.isEmpty == false
            && signed.isSuperset(of: ["content-type", "mime-version", "content-transfer-encoding"])
            && Self.fieldValues("mime-version", in: fields) == ["1.0"]
            && Self.fieldValues("content-transfer-encoding", in: fields).map { $0.count <= 1 } == true
            && contentType?.count == 1
            && contentType?.first?.lowercased().hasPrefix("multipart/alternative;") == true
    }

    func commentURL(in text: String?) -> URL? {
        guard acceptsComments, let text else { return nil }
        var lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        while lines.last == "" { lines.removeLast() }
        let footer = Array(lines.suffix(6))
        let prefix = "Reply to this email directly or view it on GitHub: "
        guard footer.count == 6, footer[0].trimmingCharacters(in: .whitespaces) == "--",
              footer[1].hasPrefix(prefix), footer[2].lowercased().contains("unsubscribe"),
              footer[3].hasPrefix("You are receiving this because "), footer[4].isEmpty,
              let fragment = fragment(for: footer[5]) else { return nil }

        let link = footer[1].dropFirst(prefix.count).split(separator: "#", omittingEmptySubsequences: false)
        guard link.count == 2, link[1] == fragment,
              link[0] == url.absoluteString || link[0].hasPrefix(url.absoluteString + "?") else { return nil }
        return URL(string: "\(url.absoluteString)#\(fragment)")
    }

    private func fragment(for messageID: Substring) -> String? {
        let prefix = "Message ID: <\(url.path.dropFirst())/"
        guard messageID.hasPrefix(prefix),
              let match = messageID.dropFirst(prefix.count).wholeMatch(of: #/(c|review/)?([1-9][0-9]*)@github\.com>/#)
        else { return nil }
        switch (url.deletingLastPathComponent().lastPathComponent, match.1) {
        case ("pull", "c"), ("issues", nil): return "issuecomment-\(match.2)"
        case ("pull", "review/"): return "pullrequestreview-\(match.2)"
        default: return nil
        }
    }

    private static func fieldValues(_ name: String, in fields: [String: [String]]) -> [String]? {
        var exact: [String]?
        for (key, values) in fields where key.trimmingCharacters(in: .whitespaces) == name {
            guard key == name else { return nil }
            exact = values
        }
        return exact ?? []
    }

    private static func signatureTags(_ signature: String) -> [String: String]? {
        var trimmed = signature.trimmingCharacters(in: .whitespaces)
        if trimmed.hasSuffix(";") { trimmed.removeLast() }
        guard !trimmed.isEmpty else { return nil }
        var tags: [String: String] = [:]
        for tag in trimmed.split(separator: ";", omittingEmptySubsequences: false) {
            guard let separator = tag.firstIndex(of: "=") else { return nil }
            let key = tag[..<separator].trimmingCharacters(in: .whitespaces)
            guard !key.isEmpty, tags[key] == nil else { return nil }
            tags[key] = tag[tag.index(after: separator)...].trimmingCharacters(in: .whitespaces)
        }
        return tags["d"] == "github.com" ? tags : nil
    }

    private static func authenticated(_ results: String) -> Bool {
        let clauses = results.split(separator: ";", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        let completeClause = #/(?:[^()"\\]|\([^()"\\]*\)|"[^"\\]*")+/#
        guard clauses.first == "mx.google.com",
              clauses.dropFirst().allSatisfy({ $0.wholeMatch(of: completeClause) != nil }) else { return false }

        let dkim = clauses.filter { $0.hasPrefix("dkim=") }
        let dmarc = clauses.filter { $0.hasPrefix("dmarc=") }
        guard dkim.count == 1, dmarc.count == 1 else { return false }
        return dkim[0].wholeMatch(of: #/dkim=pass header\.i=@github\.com(?: [^();]+)?/#) != nil
            && dmarc[0].wholeMatch(of: #/dmarc=pass (?:\([^();]*\) )?header\.from=github\.com/#) != nil
    }
}
