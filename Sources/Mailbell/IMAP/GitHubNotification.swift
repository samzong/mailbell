import Foundation

struct GitHubNotification: Equatable {
    private(set) var url: URL
    private let acceptsComments: Bool

    init?(fields: [String: [String]], sender: String, subject: String) {
        guard sender == "notifications@github.com", fields["from"]?.count == 1, fields["subject"]?.count == 1,
              let results = fields["authentication-results"], results.count == 1, Self.authenticated(results[0]),
              let signatures = fields["dkim-signature"], signatures.count == 1,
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
        acceptsComments = subject.hasPrefix("Re: ") && tags["l"] == nil && tags["bh"]?.isEmpty == false
            && signed.isSuperset(of: ["content-type", "mime-version", "content-transfer-encoding"])
            && fields["mime-version"] == ["1.0"] && (fields["content-transfer-encoding"]?.count ?? 0) <= 1
            && fields["content-type"]?.count == 1
            && fields["content-type"]?.first?.lowercased().hasPrefix("multipart/alternative;") == true
    }

    mutating func selectComment(in text: String?) {
        guard acceptsComments, let text else { return }
        var lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        while lines.last == "" { lines.removeLast() }
        let footer = Array(lines.suffix(6))
        let prefix = "Reply to this email directly or view it on GitHub: "
        guard footer.count == 6, footer[0].trimmingCharacters(in: .whitespaces) == "--",
              footer[1].hasPrefix(prefix), footer[2].lowercased().contains("unsubscribe"),
              footer[3].hasPrefix("You are receiving this because "), footer[4].isEmpty,
              let fragment = fragment(for: footer[5]) else { return }

        let link = footer[1].dropFirst(prefix.count).split(separator: "#", omittingEmptySubsequences: false)
        guard link.count == 2, link[1] == fragment,
              link[0] == url.absoluteString || link[0].hasPrefix(url.absoluteString + "?") else { return }
        if let target = URL(string: "\(url.absoluteString)#\(fragment)") { url = target }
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

    private static func signatureTags(_ signature: String) -> [String: String]? {
        var tags: [String: String] = [:]
        for tag in signature.split(separator: ";") {
            if tag.trimmingCharacters(in: .whitespaces).isEmpty { continue }
            guard let separator = tag.firstIndex(of: "=") else { return nil }
            let key = tag[..<separator].trimmingCharacters(in: .whitespaces)
            guard tags[key] == nil else { return nil }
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
