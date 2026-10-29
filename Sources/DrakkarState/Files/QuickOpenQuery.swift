import Foundation

/// What is typed or pasted into Open file: a file name or path, with the line to open it on.
///
/// Spaces and quotes around it and a leading `./` go; a line after the path, as compilers and
/// stack traces write it (`:77`, `:77:5`, `(77)`, `(77,5)`, `, line 77`), is split off.
package nonisolated struct QuickOpenQuery: Sendable, Hashable {
    /// The file name or path to look for; `~/` stands for the home folder.
    package var path: String
    /// One-based line to put the caret on.
    package var line: Int?
    /// One-based column on ``line``.
    package var column: Int?

    package init(_ typed: String) {
        let text = Self.unquoted(typed)
        if let found = text.wholeMatch(of: #/(?<path>.+?):(?<line>\d+)(?::(?<column>\d+))?:?/#) {
            self.init(path: found.path, line: found.line, column: found.column)
        } else if let found = text.wholeMatch(of: #/(?<path>.+?)\s*\((?<line>\d+)(?:,\s*(?<column>\d+))?\)/#) {
            self.init(path: found.path, line: found.line, column: found.column)
        } else if let found = text.wholeMatch(
            of: #/(?:File\s+)?(?<path>.+?),\s*line\s+(?<line>\d+)(?:,.*)?/#.ignoresCase()
        ) {
            self.init(path: found.path, line: found.line, column: nil)
        } else {
            self.init(path: Substring(text), line: nil, column: nil)
        }
    }

    private init(path: Substring, line: Substring?, column: Substring?) {
        var path = Self.unquoted(String(path))
        while path.hasPrefix("./") { path.removeFirst(2) }
        if path.hasPrefix("~/") {
            path = FileManager.default.homeDirectoryForCurrentUser.path(percentEncoded: false) + path.dropFirst(2)
        }
        self.path = path
        self.line = line.flatMap { Int($0) }.flatMap { $0 > 0 ? $0 : nil }
        self.column = self.line == nil ? nil : column.flatMap { Int($0) }.flatMap { $0 > 0 ? $0 : nil }
    }

    /// Whether ``path`` starts at the root of the disk, as a path copied from a terminal or a stack trace does.
    package var isAbsolute: Bool {
        path.hasPrefix("/")
    }

    /// The editor's place for ``line`` and ``column``; `nil` without a line.
    package var place: TextReveal.Place? {
        line.map { .line($0, column: max(0, (column ?? 1) - 1), length: 0) }
    }

    /// `text` without the spaces, line breaks and one pair of matching quotes around it.
    private static func unquoted(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2, let first = trimmed.first, "\"'`".contains(first), trimmed.last == first else {
            return trimmed
        }
        return trimmed.dropFirst().dropLast().trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
