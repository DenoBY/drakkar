import DrakkarCore
import Foundation

/// Markdown of Claude's answers as transcript lines: headings, lists, inline code, code blocks, tables.
///
/// Parsed line by line and on purpose roughly, the way the answers are written: no nesting of inline
/// styles and no links. Lines do not depend on the width of the view; tables and code blocks keep their
/// natural width and are cut at the edge instead of wrapped. Scanning is by hand: a long session has tens of
/// thousands of lines, and `Regex` per line is too slow for that.
nonisolated enum TranscriptMarkdown {
    /// Lines of `markdown` with the text column at `level`.
    static func lines(_ markdown: String, level: Int, base: TranscriptInk = .terminal) -> [TranscriptLine] {
        var parser = Parser(level: level, base: base)
        parser.parse(markdown)
        return parser.out
    }

    /// Runs for `**bold**`, `__bold__`, `*italic*` and `` `code` `` in `text`; markers are removed.
    ///
    /// The first marker that closes wins; styles do not nest. Markers are ASCII, so the scan is over
    /// UTF-8 bytes; any byte of a multi-byte character counts as part of a word.
    static func inline(_ text: String, base: TranscriptInk, bold: Bool = false) -> [TranscriptRun] {
        let bytes = Array(text.utf8)
        guard bytes.contains(where: { $0 == .backtick || $0 == .star || $0 == .underscore }) else {
            return [TranscriptRun(text: text, ink: base, isBold: bold)]
        }
        var runs: [TranscriptRun] = []
        var plainStart = 0
        var index = 0
        while index < bytes.count {
            guard let (run, end) = styledRun(bytes, at: index, base: base, bold: bold) else {
                index += 1
                continue
            }
            if index > plainStart {
                runs.append(TranscriptRun(text: string(bytes[plainStart..<index]), ink: base, isBold: bold))
            }
            runs.append(run)
            index = end
            plainStart = end
        }
        if plainStart < bytes.count || runs.isEmpty {
            runs.append(TranscriptRun(text: string(bytes[plainStart...]), ink: base, isBold: bold))
        }
        return runs
    }

    /// The styled run that opens at `start` and the index after its closing marker.
    private static func styledRun(
        _ bytes: [UInt8],
        at start: Int,
        base: TranscriptInk,
        bold: Bool
    ) -> (TranscriptRun, Int)? {
        let byte = bytes[start]
        if byte == .backtick {
            guard let close = find(byte, in: bytes, from: start + 1), close > start + 1 else { return nil }
            let text = string(bytes[(start + 1)..<close])
            return (TranscriptRun(text: text, ink: .body, isBold: bold, mark: .inlineCode), close + 1)
        }
        if byte == .star || byte == .underscore, start + 1 < bytes.count, bytes[start + 1] == byte {
            guard let close = findPair(byte, in: bytes, from: start + 2), close > start + 2 else { return nil }
            // `__init__` in prose is a name, not bold.
            if byte == .underscore, isWord(bytes, start - 1) || isWord(bytes, close + 2) {
                return nil
            }
            let text = string(bytes[(start + 2)..<close])
            return (TranscriptRun(text: text, ink: .primary, isBold: true), close + 2)
        }
        if byte == .star {
            // `*italic*` only between word boundaries, so `a * b * c` stays arithmetic.
            guard !isWord(bytes, start - 1), start - 1 < 0 || bytes[start - 1] != .star,
                start + 1 < bytes.count, !isSpace(bytes[start + 1]), bytes[start + 1] != .star,
                let close = find(.star, in: bytes, from: start + 1),
                !isWord(bytes, close + 1), close + 1 >= bytes.count || bytes[close + 1] != .star
            else { return nil }
            let text = string(bytes[(start + 1)..<close])
            return (TranscriptRun(text: text, ink: base, isBold: bold, isItalic: true), close + 1)
        }
        return nil
    }

    /// Text of a slice cut at ASCII bytes, which is always valid UTF-8.
    fileprivate static func string(_ bytes: ArraySlice<UInt8>) -> String {
        String(validating: bytes, as: UTF8.self) ?? ""
    }

    /// True for a letter, digit, `_` or any byte of a non-ASCII character at `index`; false off the ends.
    private static func isWord(_ bytes: [UInt8], _ index: Int) -> Bool {
        guard bytes.indices.contains(index) else { return false }
        let byte = bytes[index]
        return byte >= 0x80 || byte == .underscore || (byte >= 0x30 && byte <= 0x39)
            || (byte | 0x20 >= 0x61 && byte | 0x20 <= 0x7A)
    }

    private static func isSpace(_ byte: UInt8) -> Bool {
        byte == .space || byte == .tab
    }

    private static func find(_ byte: UInt8, in bytes: [UInt8], from start: Int) -> Int? {
        var index = start
        while index < bytes.count {
            if bytes[index] == byte { return index }
            index += 1
        }
        return nil
    }

    private static func findPair(_ byte: UInt8, in bytes: [UInt8], from start: Int) -> Int? {
        var index = start
        while index + 1 < bytes.count {
            if bytes[index] == byte, bytes[index + 1] == byte { return index }
            index += 1
        }
        return nil
    }

    private struct Parser {
        let level: Int
        let base: TranscriptInk
        var out: [TranscriptLine] = []
        private var paragraph: [Substring] = []
        /// The next line starts a new paragraph and gets a gap above it.
        private var gapPending = false
        private var fence: Fence?

        init(level: Int, base: TranscriptInk) {
            self.level = level
            self.base = base
        }

        mutating func parse(_ text: String) {
            let raws = text.utf8.split(separator: .newline, omittingEmptySubsequences: false).map(Substring.init)
            var index = 0
            while index < raws.count {
                let raw = raws[index]
                index += 1
                if let tag = Self.fenceTag(raw) {
                    flush()
                    if let fence {
                        emitCode(fence)
                        self.fence = nil
                    } else {
                        fence = Fence(language: SyntaxLanguage.forFenceTag(tag))
                    }
                    gapPending = true
                    continue
                }
                if fence != nil {
                    fence?.lines.append(String(raw))
                    continue
                }
                if raw.utf8.allSatisfy({ $0 == .space || $0 == .tab || $0 == .carriageReturn }) {
                    flush()
                    gapPending = true
                    continue
                }
                let tableEnd = Self.tableEnd(raws, start: index - 1)
                if tableEnd > index - 1 {
                    flush()
                    table(raws[(index - 1)..<tableEnd].map { String($0) })
                    index = tableEnd
                    continue
                }
                if !block(raw) {
                    let start = raw.utf8.firstIndex { $0 != .space && $0 != .tab } ?? raw.endIndex
                    paragraph.append(raw[start...])
                }
            }
            flush()
            if let fence {
                emitCode(fence)
            }
        }

        /// The info string of a code fence line (`python` in ```` ```python ````), `nil` for other lines.
        private static func fenceTag(_ raw: Substring) -> String? {
            guard raw.utf8.contains(.backtick) else { return nil }
            let trimmed = raw.drop(while: \.isWhitespace)
            guard trimmed.hasPrefix("```") else { return nil }
            let info = trimmed.drop(while: { $0 == "`" }).trimmingCharacters(in: .whitespaces)
            return info.contains("`") || info.contains(" ") ? nil : info
        }

        /// The lines of an open code block.
        private struct Fence {
            var language: SyntaxLanguage?
            var lines: [String] = []
        }

        private mutating func emitCode(_ fence: Fence) {
            for runs in TranscriptSyntax.lines(fence.lines, language: fence.language) {
                let line = [TranscriptRun(text: "  ", ink: .terminal)] + runs
                emit(TranscriptLine(line, level: level, fill: .code, wraps: false))
            }
        }

        /// Emits a heading, list item, quote or rule; false for paragraph text.
        ///
        /// Every such block starts with ASCII after its indent, so the checks run on bytes.
        private mutating func block(_ raw: Substring) -> Bool {
            let bytes = Array(raw.utf8)
            var start = 0
            while start < bytes.count, bytes[start] == .space || bytes[start] == .tab {
                start += 1
            }
            guard start < bytes.count else { return false }
            let lead = bytes[start]
            // Prose: a letter or any other script.
            if lead >= 0x80 || (lead | 0x20 >= 0x61 && lead | 0x20 <= 0x7A) { return false }
            let indent = TranscriptMarkdown.string(bytes[..<start])
            func rest(from index: Int) -> Substring {
                Substring(TranscriptMarkdown.string(bytes[min(index, bytes.count)...]))
            }
            if start == 0, let text = Self.heading(bytes) {
                flush()
                emit(TranscriptLine(inline(text, base: .primary, bold: true), level: level))
                return true
            }
            if Self.isRule(bytes[start...]) {
                flush()
                emit(TranscriptLine([TranscriptRun(text: "───", ink: .faint)], level: level))
                return true
            }
            let next = start + 1 < bytes.count ? bytes[start + 1] : 0
            if lead == .dash || lead == .star || lead == .plus, next == .space {
                flush()
                item(marker: Substring(indent + "• "), text: rest(from: start + 2).drop(while: { $0 == " " }))
                return true
            }
            var digitsEnd = start
            while digitsEnd < bytes.count, bytes[digitsEnd] >= 0x30, bytes[digitsEnd] <= 0x39 { digitsEnd += 1 }
            if digitsEnd > start, digitsEnd + 1 < bytes.count, bytes[digitsEnd] == .dot || bytes[digitsEnd] == .paren,
                bytes[digitsEnd + 1] == .space
            {
                flush()
                let marker = indent + TranscriptMarkdown.string(bytes[start...digitsEnd]) + " "
                item(marker: Substring(marker), text: rest(from: digitsEnd + 2))
                return true
            }
            if lead == .greater {
                flush()
                let text = rest(from: start + 1).drop(while: { $0 == " " })
                let runs = [TranscriptRun(text: "│ ", ink: .faint)] + inline(String(text), base: .muted)
                emit(TranscriptLine(runs, level: level, hanging: 2))
                return true
            }
            return false
        }

        /// The text of `# Heading` up to `###### Heading`.
        private static func heading(_ bytes: [UInt8]) -> String? {
            var end = 0
            while end < bytes.count, bytes[end] == .hash { end += 1 }
            guard (1...6).contains(end), end < bytes.count, bytes[end] == .space else { return nil }
            return TranscriptMarkdown.string(bytes[(end + 1)...]).trimmingCharacters(in: .whitespaces)
        }

        /// `---`, `***`, `___` and spaced variants.
        private static func isRule(_ bytes: ArraySlice<UInt8>) -> Bool {
            guard let first = bytes.first, first == .dash || first == .star || first == .underscore else {
                return false
            }
            var count = 0
            for byte in bytes where byte != .space && byte != .tab {
                guard byte == first else { return false }
                count += 1
            }
            return count >= 3
        }

        private mutating func item(marker: Substring, text: Substring) {
            let runs = [TranscriptRun(text: String(marker), ink: base)] + inline(String(text), base: base)
            emit(TranscriptLine(runs, level: level, hanging: marker.count))
        }

        /// Paragraph text is joined first: `**bold**` is often split across source lines.
        private mutating func flush() {
            guard !paragraph.isEmpty else { return }
            emit(TranscriptLine(inline(paragraph.joined(separator: " "), base: base), level: level))
            paragraph = []
        }

        private mutating func emit(_ line: TranscriptLine) {
            var line = line
            if gapPending, !out.isEmpty {
                line.gap = .item
            }
            gapPending = false
            out.append(line)
        }

        // MARK: - Tables

        /// The index after a table starting at `start`; `start` when there is none.
        private static func tableEnd(_ raws: [Substring], start: Int) -> Int {
            guard isTableRow(raws[start]), start + 1 < raws.count, isTableRule(raws[start + 1]) else { return start }
            var end = start + 2
            while end < raws.count, isTableRow(raws[end]) {
                end += 1
            }
            return end
        }

        private static func isTableRow(_ raw: Substring) -> Bool {
            guard raw.utf8.contains(.bar) else { return false }
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            return trimmed.count >= 2 && trimmed.hasPrefix("|") && trimmed.hasSuffix("|")
        }

        private static func isTableRule(_ raw: Substring) -> Bool {
            isTableRow(raw) && raw.contains("--") && raw.allSatisfy { "|-: \t".contains($0) }
        }

        private static func cells(_ raw: String) -> [String] {
            var body = Substring(raw.trimmingCharacters(in: .whitespaces))
            if body.hasPrefix("|") { body = body.dropFirst() }
            if body.hasSuffix("|") { body = body.dropLast() }
            return body.split(separator: "|", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) }
        }

        /// A box-drawn table at the natural width of its columns, with a rule between body rows
        /// so that rows stay apart, as in Claude Code.
        private mutating func table(_ raws: [String]) {
            let head = Self.cells(raws[0])
            let body = raws.dropFirst(2).map(Self.cells)
            let columns = ([head] + body).map(\.count).max() ?? 0
            let rows = ([head] + body).map { row in
                (0..<columns).map { $0 < row.count ? TranscriptMarkdown.inline(row[$0], base: base) : [] }
            }
            let widths = (0..<columns).map { column in
                rows.map { $0[column].reduce(0) { $0 + $1.text.count } }.max() ?? 0
            }
            func rule(_ left: String, _ middle: String, _ right: String) -> TranscriptLine {
                let text = left + widths.map { String(repeating: "─", count: $0 + 2) }.joined(separator: middle) + right
                return TranscriptLine([TranscriptRun(text: text, ink: .faint)], level: level, wraps: false)
            }
            func row(_ cells: [[TranscriptRun]], isHead: Bool) -> TranscriptLine {
                var runs: [TranscriptRun] = []
                for (column, cell) in cells.enumerated() {
                    runs.append(TranscriptRun(text: "│ ", ink: .faint))
                    runs += isHead ? cell.map { TranscriptRun(text: $0.text, ink: .primary, isBold: true) } : cell
                    let used = cell.reduce(0) { $0 + $1.text.count }
                    runs.append(
                        TranscriptRun(text: String(repeating: " ", count: widths[column] - used + 1), ink: base)
                    )
                }
                runs.append(TranscriptRun(text: "│", ink: .faint))
                return TranscriptLine(runs, level: level, wraps: false)
            }
            emit(rule("┌", "┬", "┐"))
            emit(row(rows[0], isHead: true))
            for cells in rows.dropFirst() {
                emit(rule("├", "┼", "┤"))
                emit(row(cells, isHead: false))
            }
            emit(rule("└", "┴", "┘"))
        }
    }
}

nonisolated extension UInt8 {
    fileprivate static let newline = UInt8(ascii: "\n")
    fileprivate static let carriageReturn = UInt8(ascii: "\r")
    fileprivate static let space = UInt8(ascii: " ")
    fileprivate static let tab = UInt8(ascii: "\t")
    fileprivate static let backtick = UInt8(ascii: "`")
    fileprivate static let star = UInt8(ascii: "*")
    fileprivate static let underscore = UInt8(ascii: "_")
    fileprivate static let bar = UInt8(ascii: "|")
    fileprivate static let hash = UInt8(ascii: "#")
    fileprivate static let dash = UInt8(ascii: "-")
    fileprivate static let plus = UInt8(ascii: "+")
    fileprivate static let dot = UInt8(ascii: ".")
    fileprivate static let paren = UInt8(ascii: ")")
    fileprivate static let greater = UInt8(ascii: ">")
}
