#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The YAML header of a Markdown agent, skill or command file, read loosely.
///
/// It takes `key: value`, quoted values, `[a, b]` and `- item` lists, `|` / `>` blocks; anything
/// else is kept as text.
package struct Frontmatter {
    package private(set) var keys: [String] = []
    /// False when a line is not one this reader understands.
    ///
    /// Such a line is neither `key: value` at its start nor inside the block of the key above it:
    /// `? key`, an indented first line, a line break YAML sees and this reader does not. Neither is a
    /// header whose ends an agent may see elsewhere: Claude Code takes a byte order mark before the
    /// first `---`, and ends the header at `---` inside a line. What it makes of such a header is
    /// unknown, so a check of what the header runs fails closed.
    package private(set) var isPlain = true
    private var values: [String: String] = [:]
    private var lists: [String: [String]] = [:]

    /// The header and the text below it, trimmed; a file without a header is all text.
    package static func split(_ text: String) -> (Frontmatter, String) {
        let lines = text.replacing("\r\n", with: "\n").components(separatedBy: "\n")
        guard lines.first?.trimming(.whitespaces) == "---",
            let end = lines.dropFirst().firstIndex(where: { $0.trimming(.whitespaces) == "---" })
        else {
            var none = Frontmatter()
            none.isPlain = !startsWithDashes(text)
            return (none, text.trimming(.whitespacesAndNewlines))
        }
        let body = lines[(end + 1)...].joined(separator: "\n").trimming(.whitespacesAndNewlines)
        var header = parse(Array(lines[1..<end]))
        if lines[1..<end].contains(where: { $0.contains("---") }) { header.isPlain = false }
        return (header, body)
    }

    /// `text` with `name` in its header when that says `old`; as it is when it says another, or has none.
    package static func renamed(_ text: String, from old: String, to name: String) -> String {
        guard split(text).0.value("name") == old else { return text }
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if let index = lines.firstIndex(where: { $0.hasPrefix("name:") }) { lines[index] = "name: \(name)" }
        return lines.joined(separator: "\n")
    }

    private static func startsWithDashes(_ text: String) -> Bool {
        text.drop { $0 == "\u{FEFF}" || $0.isWhitespace }.hasPrefix("---")
    }

    /// `text` with the lines of its header left empty: what is below it keeps its line numbers.
    package static func blankingHeader(in text: String) -> String {
        let lines = text.replacing("\r\n", with: "\n").components(separatedBy: "\n")
        guard lines.first?.trimming(.whitespaces) == "---",
            let end = lines.dropFirst().firstIndex(where: { $0.trimming(.whitespaces) == "---" })
        else { return text }
        return String(repeating: "\n", count: end + 1) + lines[(end + 1)...].joined(separator: "\n")
    }

    private static func parse(_ lines: [String]) -> Frontmatter {
        var header = Frontmatter()
        var current: String?
        var block: [String]?
        for line in lines {
            let indented = line.first?.isWhitespace == true
            let trimmed = line.trimming(.whitespaces)
            // A lone CR or U+2028 starts a line for YAML, not here.
            if line.contains(where: \.isNewline) { header.isPlain = false }
            if let key = current, indented || trimmed.isEmpty {
                header.add(trimmed, inside: key, block: &block)
                continue
            }
            guard !trimmed.isEmpty else { continue }
            block = nil
            guard !indented else {
                header.isPlain = false
                continue
            }
            if trimmed.hasPrefix("#") { continue }
            // A list right under its key, not indented: `tools:` then `- Read`.
            if trimmed == "-" || trimmed.hasPrefix("- ") {
                header.addItem(trimmed, to: current)
                continue
            }
            current = header.addKey(line, block: &block)
        }
        return header
    }

    /// Adds an indented or empty line under `key`: a `- item`, or a line of its `|` / `>` block.
    private mutating func add(_ trimmed: String, inside key: String, block: inout [String]?) {
        if trimmed.hasPrefix("- "), block == nil {
            lists[key, default: []].append(Self.unquoted(String(trimmed.dropFirst(2))))
        } else if block != nil {
            block?.append(trimmed)
            values[key] = block?.joined(separator: "\n").trimming(.newlines)
        }
    }

    /// Adds the `- item` at the start of a line to the list of `key`; with no key above, the header
    /// is not plain.
    private mutating func addItem(_ trimmed: String, to key: String?) {
        guard let key else {
            isPlain = false
            return
        }
        lists[key, default: []].append(Self.unquoted(String(trimmed.dropFirst(2))))
    }

    /// Reads `line` as `key: value` and returns the key; `nil`, the header no longer plain, for a
    /// line that is not one. `block` starts for a `|` or `>` value.
    private mutating func addKey(_ line: String, block: inout [String]?) -> String? {
        guard let colon = line.firstIndex(of: ":"), Self.isKey(line[..<colon]),
            line.index(after: colon) == line.endIndex || line[line.index(after: colon)].isWhitespace
        else {
            isPlain = false
            return nil
        }
        let key = String(line[..<colon])
        let value = line[line.index(after: colon)...].trimming(.whitespaces)
        guard !keys.contains(key) else { return key }
        keys.append(key)
        if value == "|" || value == ">" || value == "|-" || value == ">-" {
            block = []
        } else if value.hasPrefix("["), value.hasSuffix("]") {
            lists[key] = Self.items(String(value.dropFirst().dropLast()))
        } else if !value.isEmpty {
            values[key] = Self.unquoted(value)
        }
        return key
    }

    /// Whether `text` is a plain key: letters, digits, `_` and `-`.
    private static func isKey(_ text: Substring) -> Bool {
        !text.isEmpty && text.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }
    }

    /// The value of `key`, `nil` when missing or empty.
    package func value(_ key: String) -> String? {
        guard let value = values[key] ?? lists[key]?.joined(separator: ", "), !value.isEmpty else { return nil }
        return value
    }

    /// The items of `key`: a list, or a value split at commas; `nil` when the key is missing.
    package func list(_ key: String) -> [String]? {
        if let list = lists[key] { return list }
        return values[key].map(Self.items)
    }

    private static func items(_ text: String) -> [String] {
        text.split(separator: ",").map { unquoted($0.trimming(.whitespaces)) }.filter { !$0.isEmpty }
    }

    private static func unquoted(_ value: String) -> String {
        for quote in ["\"", "'"] where value.count >= 2 && value.hasPrefix(quote) && value.hasSuffix(quote) {
            return String(value.dropFirst().dropLast())
        }
        return value
    }

    /// The text with its lines trimmed and joined by spaces, empty lines left out.
    package static func oneLine(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline).map { $0.trimming(.whitespaces) }
            .filter { !$0.isEmpty }.joined(separator: " ")
    }
}
