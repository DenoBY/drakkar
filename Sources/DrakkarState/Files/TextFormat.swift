import Foundation

/// How a text file is stored, so it is written back the way it was read.
package struct TextFormat: Sendable, Hashable {
    /// Line terminator of the file.
    package enum LineEnding: String, Sendable, Hashable {
        case lf = "LF"
        case crlf = "CRLF"
    }

    package var lineEnding: LineEnding
    /// The file started with a UTF-8 byte order mark.
    package var hasByteOrderMark: Bool
    /// One level of indentation: four spaces, two spaces or a tab.
    package var indentUnit: String

    package init(lineEnding: LineEnding = .lf, hasByteOrderMark: Bool = false, indentUnit: String = "    ") {
        self.lineEnding = lineEnding
        self.hasByteOrderMark = hasByteOrderMark
        self.indentUnit = indentUnit
    }

    /// The status bar words: `UTF-8 · LF · 4 spaces`.
    package var summary: String {
        let indent = indentUnit == "\t" ? "Tab" : "\(indentUnit.count) spaces"
        return "UTF-8 · \(lineEnding.rawValue) · \(indent)"
    }

    /// Why bytes cannot be edited as text.
    package enum Unreadable: Error, Sendable, Hashable {
        /// A NUL byte near the start: an image, an archive, a compiled file.
        case binary
        /// Not valid UTF-8.
        case notUTF8
        /// Larger than the editor opens.
        case tooLarge(bytes: Int)
    }

    /// Files above this size are not opened: the editor and highlighter are not built for them.
    package static let maximumBytes = 8 * 1024 * 1024

    /// Decodes file bytes for the editor: line feeds only, without the byte order mark.
    ///
    /// - Returns: The text and how to write it back.
    /// - Throws: ``Unreadable`` for files that are not UTF-8 text.
    package static func decode(_ data: Data) throws(Unreadable) -> (text: String, format: TextFormat) {
        guard data.count <= maximumBytes else { throw .tooLarge(bytes: data.count) }
        if data.prefix(8000).contains(0) { throw .binary }
        let bom: [UInt8] = [0xEF, 0xBB, 0xBF]
        let hasBOM = data.starts(with: bom)
        guard let decoded = String(data: hasBOM ? data.dropFirst(3) : data, encoding: .utf8) else {
            throw .notUTF8
        }
        let crlf = decoded.utf8.count > 0 && decoded.contains("\r\n")
        let text = crlf ? decoded.replacingOccurrences(of: "\r\n", with: "\n") : decoded
        return (text, TextFormat(lineEnding: crlf ? .crlf : .lf, hasByteOrderMark: hasBOM, indentUnit: indentUnit(of: text)))
    }

    /// Encodes editor text back to the file's bytes.
    package func encode(_ text: String) -> Data {
        let body = lineEnding == .crlf ? text.replacingOccurrences(of: "\n", with: "\r\n") : text
        var data = hasByteOrderMark ? Data([0xEF, 0xBB, 0xBF]) : Data()
        data.append(Data(body.utf8))
        return data
    }

    /// Guesses the indentation unit from the leading whitespace of the first indented lines.
    static func indentUnit(of text: String) -> String {
        var tabs = 0
        var widths: [Int: Int] = [:]
        var previous = 0
        var seen = 0
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            guard seen < 2000 else { break }
            seen += 1
            if line.hasPrefix("\t") {
                tabs += 1
                continue
            }
            let spaces = line.prefix { $0 == " " }.count
            guard spaces < line.count else { continue }
            // The step between neighbouring lines is the unit; the absolute depth is not.
            let step = abs(spaces - previous)
            if step >= 2, step <= 8 { widths[step, default: 0] += 1 }
            previous = spaces
        }
        let spaceVotes = widths.values.reduce(0, +)
        if tabs > spaceVotes { return "\t" }
        guard let best = widths.max(by: { ($0.value, $1.key) < ($1.value, $0.key) }) else { return "    " }
        return String(repeating: " ", count: best.key)
    }
}
