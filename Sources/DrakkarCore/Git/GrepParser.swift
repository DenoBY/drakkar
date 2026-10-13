import Foundation

/// A line `git grep` found.
package struct GrepLine: Sendable, Hashable {
    /// Path relative to the folder git ran in.
    package var path: String
    /// One-based line number.
    package var line: Int
    /// The line without its terminator.
    package var text: String

    package init(path: String, line: Int, text: String) {
        self.path = path
        self.line = line
        self.text = text
    }
}

extension GitParser {
    /// Arguments after `git grep` whose output ``grep(_:)`` reads; the query options and the
    /// pattern come after them.
    package static let grepArguments = ["grep", "-z", "-n", "--column", "-I", "--no-color", "--full-name"]

    /// Parses `git grep -z -n --column` output: `path NUL line NUL column NUL text LF` per line.
    ///
    /// The column is git's byte offset of the first match only, so it is skipped: callers find
    /// every match of the line themselves. A record that does not have this shape is skipped.
    package static func grep(_ output: String) -> [GrepLine] {
        var lines: [GrepLine] = []
        for record in fields(output, separator: UInt8(ascii: "\n")) where !record.isEmpty {
            let parts = record.utf8.split(separator: 0, maxSplits: 3, omittingEmptySubsequences: false)
                .map { String(Substring($0)) }
            guard parts.count == 4, let number = Int(parts[1]), Int(parts[2]) != nil, !parts[0].isEmpty else {
                continue
            }
            // A CRLF file keeps its carriage return before the line feed git split on.
            let text = parts[3].hasSuffix("\r") ? String(parts[3].utf8.dropLast()) ?? parts[3] : parts[3]
            lines.append(GrepLine(path: parts[0], line: number, text: text))
        }
        return lines
    }

    /// Parses NUL-separated paths, as `git ls-files -z` prints them.
    package static func paths(_ output: String) -> [String] {
        nulFields(output).filter { !$0.isEmpty }
    }
}
