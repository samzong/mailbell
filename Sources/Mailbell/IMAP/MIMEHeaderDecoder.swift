import Foundation

/// Best-effort RFC 2047 decoder for encoded-words in headers, e.g.
/// `=?UTF-8?B?...?=` and `=?UTF-8?Q?...?=`. Falls back to the raw text.
enum MIMEHeaderDecoder {
    static func decode(_ input: String) -> String {
        var result = ""
        var remainder = Substring(input)
        var followsEncodedWord = false

        while let start = remainder.range(of: "=?") {
            let parts = remainder[start.upperBound...]
                .split(separator: "?", maxSplits: 2, omittingEmptySubsequences: false)
            guard parts.count == 3, isToken(parts[0]), isToken(parts[1]) else {
                // A literal `=?`, not an encoded-word: keep it and look for the next one.
                result += remainder[..<start.upperBound]
                remainder = remainder[start.upperBound...]
                followsEncodedWord = false
                continue
            }
            // Stop at the first unterminated word: rescanning for every `=?` is quadratic.
            guard let end = parts[2].range(of: "?=") else { break }
            let decoded = decodeWord(charset: parts[0], encoding: parts[1], text: parts[2][..<end.lowerBound])
            let text = remainder[..<start.lowerBound]
            // RFC 2047 6.2: whitespace between adjacent encoded-words is not displayed.
            if !followsEncodedWord || decoded == nil || !text.allSatisfy(\.isWhitespace) {
                result += text
            }
            result += decoded ?? String(remainder[start.lowerBound..<end.upperBound])
            remainder = parts[2][end.upperBound...]
            followsEncodedWord = decoded != nil
        }
        result += remainder
        return result.isEmpty ? input : result
    }

    /// The charset and encoding of an encoded-word hold no whitespace (RFC 2047 2).
    private static func isToken(_ field: Substring) -> Bool {
        !field.isEmpty && field.allSatisfy { $0.isASCII && !$0.isWhitespace }
    }

    private static func decodeWord(charset: Substring, encoding: Substring, text: Substring) -> String? {
        let stringEncoding = stringEncoding(forCharset: charset)
        switch encoding.uppercased() {
        case "B":
            return Data(base64Encoded: String(text)).flatMap { String(data: $0, encoding: stringEncoding) }
        case "Q":
            return decodeQ(String(text), encoding: stringEncoding)
        default:
            return nil
        }
    }

    private static func decodeQ(_ text: String, encoding: String.Encoding) -> String? {
        var bytes = [UInt8]()
        let chars = Array(text)
        var index = 0
        while index < chars.count {
            let character = chars[index]
            if character == "_" {
                bytes.append(0x20)
                index += 1
            } else if character == "=", index + 2 < chars.count,
                      let highNibble = chars[index + 1].hexDigitValue,
                      let lowNibble = chars[index + 2].hexDigitValue {
                bytes.append(UInt8(highNibble * 16 + lowNibble))
                index += 3
            } else {
                bytes.append(contentsOf: Array(String(character).utf8))
                index += 1
            }
        }
        return String(data: Data(bytes), encoding: encoding)
    }

    private static func stringEncoding(forCharset charset: Substring) -> String.Encoding {
        // RFC 2231 allows a language suffix, e.g. `UTF-8*en`.
        let name = charset.prefix { $0 != "*" }.uppercased()
        let encoding = CFStringConvertIANACharSetNameToEncoding(name as CFString)
        guard encoding != kCFStringEncodingInvalidId else { return .utf8 }
        return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(encoding))
    }
}
