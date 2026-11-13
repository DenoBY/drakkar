import DrakkarCore
import DrakkarModel
import DrakkarServices
import Foundation

/// How a text file is stored, so it is written back the way it was read.
package nonisolated struct TextFormat: Sendable, Hashable {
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
    /// The ending of each line when the file mixes LF and CRLF; `nil` when all are alike.
    package var mixedEndings: [LineEnding]?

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

    /// Why bytes cannot be edited as text: a NUL byte near the start, not UTF-8, or larger than the
    /// editor opens.
    package typealias Unreadable = UnreadableText

    /// Files above this size are not opened: the editor and highlighter are not built for them.
    package static let maximumBytes = DiskSnapshot.largestRead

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
        let endings = Self.endings(of: decoded)
        let crlfCount = endings.count { $0 == .crlf }
        let majority: LineEnding = crlfCount * 2 > endings.count ? .crlf : .lf
        let mixed = crlfCount > 0 && crlfCount < endings.count
        let text = crlfCount > 0 ? decoded.replacingOccurrences(of: "\r\n", with: "\n") : decoded
        var format = TextFormat(lineEnding: majority, hasByteOrderMark: hasBOM, indentUnit: indentUnit(of: text))
        format.mixedEndings = mixed ? endings : nil
        return (text, format)
    }

    /// Encodes editor text back to the file's bytes.
    ///
    /// A file that mixes LF and CRLF keeps the ending of every line that is still there; new
    /// lines get the ending most lines have, so the change on disk is only what was edited.
    /// - Parameters:
    ///   - text: The editor's text, line feeds only.
    ///   - previous: The text this format was read or last written with.
    /// - Returns: The bytes, and the format to keep for the next write.
    package func encode(_ text: String, previous: String) -> (data: Data, format: TextFormat) {
        var data = hasByteOrderMark ? Data([0xEF, 0xBB, 0xBF]) : Data()
        guard let mixedEndings else {
            let body = lineEnding == .crlf ? text.replacingOccurrences(of: "\n", with: "\r\n") : text
            data.append(Data(body.utf8))
            return (data, self)
        }
        let old = previous.split(separator: "\n", omittingEmptySubsequences: false)
        let new = text.split(separator: "\n", omittingEmptySubsequences: false)
        var endings = [LineEnding](repeating: lineEnding, count: max(0, new.count - 1))
        for match in LineDiff.matches(old, new) where match.b < endings.count && match.a < mixedEndings.count {
            endings[match.b] = mixedEndings[match.a]
        }
        for (index, line) in new.enumerated() {
            data.append(Data(line.utf8))
            if index < endings.count { data.append(Data(endings[index] == .crlf ? "\r\n".utf8 : "\n".utf8)) }
        }
        var next = self
        next.mixedEndings = Set(endings).count > 1 ? endings : nil
        if next.mixedEndings == nil, let only = endings.first { next.lineEnding = only }
        return (data, next)
    }

    /// Takes what `.editorconfig` asks a save to write: the indentation and the line endings.
    ///
    /// `cr` is left out: the editor reads a file of those as one line.
    mutating func followForSave(_ settings: EditorConfigSettings) {
        indentUnit = settings.indentUnit(guessed: indentUnit)
        let ending: LineEnding? =
            switch settings.endOfLine {
            case .lf: .lf
            case .crlf: .crlf
            case .cr, nil: nil
            }
        guard let ending else { return }
        lineEnding = ending
        mixedEndings = nil
    }

    /// The terminator of every line of a text, in order.
    private static func endings(of text: String) -> [LineEnding] {
        var endings: [LineEnding] = []
        var previous: UInt8 = 0
        for byte in text.utf8 {
            if byte == UInt8(ascii: "\n") { endings.append(previous == UInt8(ascii: "\r") ? .crlf : .lf) }
            previous = byte
        }
        return endings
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
