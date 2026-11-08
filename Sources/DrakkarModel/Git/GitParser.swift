#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Parsers for the machine-readable output of the git CLI.
///
/// Every parser takes the text git printed, decoded as UTF-8, and never fails:
/// lines and headers it does not understand are skipped.
package enum GitParser {}

extension GitParser {
    /// Splits text on a single byte, keeping empty fields.
    ///
    /// Works on UTF-8 bytes rather than `Character`s: Swift treats `"\r\n"` as one character,
    /// so a character split would miss line breaks in files with CRLF endings.
    static func fields(_ text: String, separator: UInt8) -> [String] {
        text.utf8.split(separator: separator, omittingEmptySubsequences: false).map { String(Substring($0)) }
    }

    /// Splits a NUL-separated `-z` output, dropping the empty field after the final NUL.
    static func nulFields(_ text: String) -> [String] {
        var tokens = fields(text, separator: 0)
        if tokens.last?.isEmpty == true {
            tokens.removeLast()
        }
        return tokens
    }

    /// Parses `git check-attr -z <attribute> -- <paths>`: the value printed for each path, such as
    /// `unspecified`, `set`, `unset` or the attribute's value.
    package static func attributeValues(_ output: String) -> [String: String] {
        let fields = nulFields(output)
        var values: [String: String] = [:]
        for start in stride(from: 0, to: fields.count - fields.count % 3, by: 3) {
            values[fields[start]] = fields[start + 2]
        }
        return values
    }

    /// Parses a list of paths printed with `--name-only -z`, such as `git diff --name-only -z`.
    package static func pathList(_ output: String) -> [String] {
        nulFields(output).filter { !$0.isEmpty }
    }

    private static let simpleEscapes: [UInt8: UInt8] = [
        UInt8(ascii: "a"): 0x07, UInt8(ascii: "b"): 0x08, UInt8(ascii: "f"): 0x0C, UInt8(ascii: "n"): 0x0A,
        UInt8(ascii: "r"): 0x0D, UInt8(ascii: "t"): 0x09, UInt8(ascii: "v"): 0x0B,
    ]

    private static let octalDigits = UInt8(ascii: "0")...UInt8(ascii: "7")

    /// Decodes a path that git wrapped in double quotes with C-style escapes.
    ///
    /// Git quotes paths with control characters, quotes, backslashes and, unless
    /// `core.quotepath=off`, every non-ASCII byte as octal (`"\320\277"`).
    /// Unquoted input, and a name that is not valid UTF-8, is returned unchanged.
    static func unquotePath(_ path: String) -> String {
        guard path.utf8.count >= 2, path.hasPrefix("\""), path.hasSuffix("\"") else {
            return path
        }
        let body = Array(path.utf8.dropFirst().dropLast())
        var bytes: [UInt8] = []
        bytes.reserveCapacity(body.count)
        var index = 0
        while index < body.count {
            let byte = body[index]
            index += 1
            guard byte == UInt8(ascii: "\\"), index < body.count else {
                bytes.append(byte)
                continue
            }
            bytes.append(unescape(body, at: &index))
        }
        return String(validating: bytes, as: UTF8.self) ?? path
    }

    /// Decodes the escape whose first character after the backslash is at `index`, moving past it.
    private static func unescape(_ body: [UInt8], at index: inout Int) -> UInt8 {
        let first = body[index]
        index += 1
        if let simple = simpleEscapes[first] {
            return simple
        }
        guard octalDigits.contains(first) else {
            return first
        }
        var value = Int(first - UInt8(ascii: "0"))
        for _ in 0..<2 where index < body.count && octalDigits.contains(body[index]) {
            value = value * 8 + Int(body[index] - UInt8(ascii: "0"))
            index += 1
        }
        return UInt8(truncatingIfNeeded: value)
    }
}
