#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A line `git grep` found.
package struct GrepLine: Codable, Sendable, Hashable {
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
    /// every match of the line themselves. A path may hold a line feed, so a record is read field by field, not split
    /// at line feeds first. A record that does not have this shape is skipped up to the line feed after its start.
    package static func grep(_ output: String) -> [GrepLine] {
        let bytes = output.utf8
        var lines: [GrepLine] = []
        var start = bytes.startIndex
        while start < bytes.endIndex {
            if let (line, next) = grepRecord(in: bytes, from: start) {
                lines.append(line)
                start = next
            } else {
                start = bytes[start...].firstIndex(of: UInt8(ascii: "\n")).map(bytes.index(after:)) ?? bytes.endIndex
            }
        }
        return lines
    }

    /// The record that starts at `start`, with where the next one starts; `nil` when it does not have the shape.
    private static func grepRecord(in bytes: String.UTF8View, from start: String.Index) -> (GrepLine, String.Index)? {
        var fields: [String] = []
        var index = start
        for _ in 0..<3 {
            guard let end = bytes[index...].firstIndex(of: 0) else { return nil }
            fields.append(String(Substring(bytes[index..<end])))
            index = bytes.index(after: end)
        }
        let end = bytes[index...].firstIndex(of: UInt8(ascii: "\n")) ?? bytes.endIndex
        var textEnd = end
        // A CRLF file keeps its carriage return before the line feed git split on.
        if end > index, bytes[bytes.index(before: end)] == UInt8(ascii: "\r") { textEnd = bytes.index(before: end) }
        guard let number = Int(fields[1]), Int(fields[2]) != nil, !fields[0].isEmpty else { return nil }
        let text = String(Substring(bytes[index..<textEnd]))
        let next = end < bytes.endIndex ? bytes.index(after: end) : end
        return (GrepLine(path: fields[0], line: number, text: text), next)
    }
}
