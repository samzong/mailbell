import AppKit
import Foundation
import OTPX

enum VerificationCode {
    static let concealedType = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")

    private static let extractor = try? OTPXExtractor()

    static func extract(
        subject: String,
        from: String = "",
        body: String = "",
        isHTML: Bool = false,
        isComplete: Bool = true
    ) -> String? {
        guard let code = extractor?.extract(
            subject: subject,
            from: from,
            body: body,
            isHTML: isHTML,
            isComplete: isComplete
        ).code, isValid(code) else {
            return nil
        }
        return code
    }

    static func isValid(_ code: String) -> Bool {
        (4 ... 12).contains(code.utf8.count) && code.utf8.allSatisfy { byte in
            (48 ... 57).contains(byte) || (65 ... 90).contains(byte) || (97 ... 122).contains(byte)
        }
    }

    @MainActor
    static func copy(_ code: String, to pasteboard: NSPasteboard = .general) {
        let item = NSPasteboardItem()
        item.setString(code, forType: .string)
        item.setString("", forType: concealedType)
        pasteboard.prepareForNewContents(with: .currentHostOnly)
        pasteboard.writeObjects([item])
    }
}
