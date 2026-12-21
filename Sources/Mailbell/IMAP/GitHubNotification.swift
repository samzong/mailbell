import Foundation

enum GitHubNotification {
    static func url(fields: [String: [String]], sender: String) -> URL? {
        guard fields["from"]?.count == 1, sender == "notifications@github.com",
              let results = fields["authentication-results"], results.count == 1, authenticated(results[0]),
              let lists = fields["list-id"], lists.count == 1,
              let ids = fields["message-id"], ids.count == 1 else { return nil }

        let pattern = #/
            <([A-Za-z0-9][A-Za-z0-9-]{0,38})/([A-Za-z0-9._-]{1,100})/
            (pull|issues?)/([1-9][0-9]*)(?:/([^@<>\s]+))?@github\.com>
            /#
        guard let match = ids[0].wholeMatch(of: pattern) else { return nil }
        let (_, owner, repo, kind, number, detail) = match.output
        guard repo != ".", repo != "..",
              lists[0].lowercased() == "\(owner)/\(repo) <\(repo).\(owner).github.com>".lowercased() else { return nil }

        let type = kind == "pull" ? "pull" : "issues"
        let base = "https://github.com/\(owner)/\(repo)/\(type)/\(number)"
        guard let detail else { return URL(string: base) }
        return URL(string: base + suffix(for: detail, isPull: kind == "pull"))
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

    private static func suffix(for detail: Substring, isPull: Bool) -> String {
        if !isPull {
            return detail.wholeMatch(of: #/[1-9][0-9]*/#) == nil ? "" : "#issuecomment-\(detail)"
        }
        if let comment = detail.wholeMatch(of: #/c([1-9][0-9]*)/#) {
            return "#issuecomment-\(comment.1)"
        }
        if let review = detail.wholeMatch(of: #/review\/([1-9][0-9]*)/#) {
            return "#pullrequestreview-\(review.1)"
        }
        if let event = detail.wholeMatch(of: #/issue_event\/([1-9][0-9]*)/#) {
            return "#event-\(event.1)"
        }
        if let range = detail.wholeMatch(of: #/before\/([a-f0-9]{40})\/after\/([a-f0-9]{40})/#) {
            return "/changes/\(range.1)..\(range.2)"
        }
        return ""
    }
}
