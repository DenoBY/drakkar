#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A file of patterns git ignores paths by, one Drakkar adds a line to.
package enum IgnoreFile: String, Sendable, Hashable, Codable, CaseIterable {
    /// `.gitignore` at the root of the repository: once committed, it ignores for everyone.
    case gitignore
    /// `info/exclude` of the git directory every worktree of the repository shares: this clone only, never
    /// committed.
    case exclude

    /// The file as the menu and notices name it: `.gitignore`, `.git/info/exclude`.
    package var name: String {
        switch self {
        case .gitignore: ".gitignore"
        case .exclude: ".git/info/exclude"
        }
    }
}

/// The pattern that makes git ignore a path, as `git check-ignore -v` finds it.
package struct IgnoreRule: Sendable, Hashable, Codable {
    /// The file the pattern is in: by path from the repository's root (`.gitignore`, `web/.gitignore`),
    /// `.git/info/exclude`, or absolute for a file outside the repository, such as git's global ignore file.
    package var source: String
    /// The line of the pattern in it, from 1.
    package var line: Int
    package var pattern: String

    package init(source: String, line: Int, pattern: String) {
        self.source = source
        self.line = line
        self.pattern = pattern
    }
}

/// What adding a path to an ignore file did.
package enum IgnoreOutcome: Sendable, Hashable, Codable {
    /// `line` ends `file` now: written, or there already.
    case added(line: String, file: URL)
    /// git tracks the path, every file of a folder: a pattern would not hide it. Nothing was written.
    case tracked
    /// git ignores the path already, by `rule`. Nothing was written.
    case ignored(IgnoreRule)
    /// `file` could not be read or written, for `reason`.
    case failed(file: URL, reason: String)
}

/// The lines Drakkar writes to ignore files.
package enum IgnoreLine {
    private static let slashes = ScalarSet(charactersIn: "/")

    /// The line that names exactly the file or folder at `path` of the repository's root and nothing of the same
    /// name deeper down: `/` in front, a folder's `/` at the end, and the characters git would read as a pattern
    /// (`\`, `*`, `?`, `[`), a leading `#` or `!` and trailing spaces escaped with `\`; `nil` for a path with a line
    /// break, which no line of an ignore file can name.
    package static func exact(_ path: String, isFolder: Bool = false) -> String? {
        guard !path.unicodeScalars.contains(where: { $0 == "\n" || $0 == "\r" }) else { return nil }
        var line = ""
        for character in path.trimming(slashes) {
            if "\\*?[".contains(character) || (line.isEmpty && "#!".contains(character)) { line.append("\\") }
            line.append(character)
        }
        let trailing = line.reversed().prefix { $0 == " " }.count
        if trailing > 0 { line = String(line.dropLast(trailing)) + String(repeating: "\\ ", count: trailing) }
        return "/" + line + (isFolder ? "/" : "")
    }

    /// What a line of an ignore file names, to tell the lines that name one path: without a carriage return, the
    /// trailing spaces git drops (escaped ones stay), one leading `/` and a folder's `/` at the end.
    ///
    /// `x`, `/x`, `x/` and `/x/` are one entry, so no writer of ignore files adds one beside another.
    package static func entry(of line: String) -> String {
        var pattern = Substring(withoutTrailingSpaces(line.hasSuffix("\r") ? String(line.dropLast()) : line))
        if pattern.hasPrefix("/") { pattern = pattern.dropFirst() }
        if pattern.hasSuffix("/") { pattern = pattern.dropLast() }
        return String(pattern)
    }

    /// `line` without the trailing spaces git drops from a pattern: those after the last character that is not a
    /// space, a character escaped with `\` included.
    private static func withoutTrailingSpaces(_ line: String) -> String {
        var firstTrailingSpace: String.Index?
        var index = line.startIndex
        while index < line.endIndex {
            if line[index] == " " {
                firstTrailingSpace = firstTrailingSpace ?? index
            } else {
                firstTrailingSpace = nil
                if line[index] == "\\" {
                    index = line.index(after: index)
                    guard index < line.endIndex else { return line }
                }
            }
            index = line.index(after: index)
        }
        return firstTrailingSpace.map { String(line[..<$0]) } ?? line
    }

    /// `text` with `line` added at its end, after a line break when the text does not end with one; `nil` when a
    /// line of the text names the same entry already (``entry(of:)``).
    ///
    /// A text whose lines end with `\r\n` gets the new line with `\r\n` too.
    package static func appending(_ line: String, to text: String) -> String? {
        // Bytes, not `Character`s: Swift reads `\r\n` as one character, which is no `\n`.
        let newline = UInt8(ascii: "\n")
        let wanted = entry(of: line)
        let has = text.utf8.split(separator: newline, omittingEmptySubsequences: false).contains { existing in
            entry(of: String(bytes: existing, encoding: .utf8) ?? "") == wanted
        }
        guard !has else { return nil }
        let breaks = lineBreak(of: text)
        var result = text
        if let last = text.utf8.last, last != newline { result += breaks }
        return result + line + breaks
    }

    /// `\r\n` when the text's first line ends with it, `\n` otherwise.
    private static func lineBreak(of text: String) -> String {
        let bytes = text.utf8
        guard let first = bytes.firstIndex(of: UInt8(ascii: "\n")), first > bytes.startIndex else { return "\n" }
        return bytes[bytes.index(before: first)] == UInt8(ascii: "\r") ? "\r\n" : "\n"
    }
}

extension GitParser {
    /// Parses `git check-ignore -v -z --stdin`: the rule that ignores each path, by the path as it was asked.
    ///
    /// A path whose last matching pattern is a negated one (`!notes/`) is listed by `-v` too, though git does not
    /// ignore it: it has no rule here.
    package static func ignoreRules(_ output: String) -> [String: IgnoreRule] {
        let fields = nulFields(output)
        var rules: [String: IgnoreRule] = [:]
        for start in stride(from: 0, to: fields.count - fields.count % 4, by: 4) {
            // A path no rule ignores (with `-n`) comes with the first three fields empty.
            guard !fields[start].isEmpty, let line = Int(fields[start + 1]), !fields[start + 2].hasPrefix("!")
            else { continue }
            rules[fields[start + 3]] = IgnoreRule(source: fields[start], line: line, pattern: fields[start + 2])
        }
        return rules
    }
}
