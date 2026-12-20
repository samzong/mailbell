import AppKit

enum NotificationText {
    static func singleLine(_ text: String) -> String {
        let scalars = text.unicodeScalars.filter { !$0.properties.isBidiControl }
        return String(scalars).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static func title(for header: MessageHeader, account: MailAccount, accounts: [MailAccount]) -> String {
        let recipient = recipientLabel(for: account, accounts: accounts).map { " · \($0)" } ?? ""
        let from = singleLine(header.from)
        guard let address = header.senderAddress,
              from.hasSuffix("<\(address)>"),
              let domain = address.split(separator: "@").last else {
            return (from.isEmpty ? "Unknown sender" : from) + recipient
        }

        var name = from.dropLast(address.count + 2).trimmingCharacters(in: .whitespaces)
        if name.count >= 2, name.first == "\"", name.last == "\"" {
            name = String(name.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
        }
        guard !name.isEmpty, !name.contains(where: { "@<>".contains($0) }) else {
            return address + recipient
        }
        let suffix = " (\(domain.lowercased()))" + recipient
        return shortened(name, suffix: suffix) + suffix
    }

    private static func recipientLabel(for account: MailAccount, accounts: [MailAccount]) -> String? {
        let others = accounts.filter { $0.isEnabled && $0.id != account.id }
        guard !others.isEmpty else { return nil }
        let local = account.email.prefix { $0 != "@" }
        let collision = others.contains { $0.email.prefix { $0 != "@" }.lowercased() == local.lowercased() }
        return collision || local.isEmpty ? account.email : String(local)
    }

    private static func shortened(_ name: String, suffix: String) -> String {
        let font = NSFont.systemFont(ofSize: 13, weight: .bold)
        func width(_ text: String) -> CGFloat {
            (text as NSString).size(withAttributes: [.font: font]).width
        }
        let available = max(48, 234 - width(suffix))
        guard width(name) > available else { return name }
        var prefix = name.prefix(32)
        while prefix.count > 1, width(prefix + "…") > available {
            prefix = prefix.dropLast()
        }
        return prefix + "…"
    }
}
