import Foundation

enum GitHubNotification {
    static func url(fields: [String: [String]], sender: String, subject: String) -> URL? {
        guard sender == "notifications@github.com", fields["from"]?.count == 1, fields["subject"]?.count == 1,
              let results = fields["authentication-results"], results.count == 1, authenticated(results[0]),
              let signatures = fields["dkim-signature"], signatures.count == 1,
              signsSenderAndSubject(signatures[0]) else { return nil }

        let pattern = #/
        (?:Re:\s)? \[ ([a-zA-Z0-9][a-zA-Z0-9_-]{0,38}) / ([a-zA-Z0-9._-]{1,100}) \]
        \s .+ \s \( (PR|Issue) \s \# ([1-9][0-9]*) \)
        /#
        guard let match = subject.wholeMatch(of: pattern) else { return nil }
        let (_, owner, repo, kind, number) = match.output
        guard repo != ".", repo != ".." else { return nil }
        let type = kind == "PR" ? "pull" : "issues"
        return URL(string: "https://github.com/\(owner)/\(repo)/\(type)/\(number)")
    }

    private static func signsSenderAndSubject(_ signature: String) -> Bool {
        var tags: [String: String] = [:]
        for tag in signature.split(separator: ";") {
            guard let separator = tag.firstIndex(of: "=") else { return false }
            let key = tag[..<separator].trimmingCharacters(in: .whitespaces)
            guard tags[key] == nil else { return false }
            tags[key] = tag[tag.index(after: separator)...].trimmingCharacters(in: .whitespaces)
        }
        guard tags["d"] == "github.com", let headers = tags["h"] else { return false }
        let names = headers.lowercased().split(separator: ":").map { $0.trimmingCharacters(in: .whitespaces) }
        return names.contains("from") && names.contains("subject")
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
