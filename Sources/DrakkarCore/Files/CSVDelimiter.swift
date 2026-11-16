import Foundation

/// The character that splits the fields of a CSV or TSV file.
package enum CSVDelimiter: String, Sendable, CaseIterable {
    case comma
    case semicolon
    case tab
    case pipe

    /// The byte of the character in UTF-8.
    package var byte: UInt8 {
        switch self {
        case .comma: UInt8(ascii: ",")
        case .semicolon: UInt8(ascii: ";")
        case .tab: UInt8(ascii: "\t")
        case .pipe: UInt8(ascii: "|")
        }
    }

    /// The character itself, which joins a row's fields when it is copied.
    package var character: String {
        switch self {
        case .comma: ","
        case .semicolon: ";"
        case .tab: "\t"
        case .pipe: "|"
        }
    }

    /// The name the status bar and its menu show, as `Comma`.
    package var name: String {
        switch self {
        case .comma: "Comma"
        case .semicolon: "Semicolon"
        case .tab: "Tab"
        case .pipe: "Pipe"
        }
    }

    /// The character as the menu shows it: a tab as `⇥`.
    package var glyph: String {
        self == .tab ? "⇥" : character
    }

    /// How many records of a file the guess reads.
    package static let recordsToDetect = 20

    /// The delimiter a file's extension stands for: Tab for `.tsv`, Comma for any other.
    package static func standard(forPath path: String) -> CSVDelimiter {
        (path as NSString).pathExtension.lowercased() == "tsv" ? .tab : .comma
    }

    /// Guesses the delimiter of `text` from its first ``recordsToDetect`` records.
    ///
    /// The one that the most records hold the same number of times as the first, and at least once,
    /// wins; a tie goes to the one the first record holds more often, then to the earlier in
    /// ``allCases``. Delimiters inside quotes do not count, and a quoted field may hold line breaks.
    ///
    /// - Parameters:
    ///   - text: The file's text.
    ///   - path: The file's path, whose extension decides when nothing is found.
    /// - Returns: The delimiter found, or ``standard(forPath:)`` for an empty text or one no delimiter splits.
    package static func detect(in text: String, path: String) -> CSVDelimiter {
        let counts = CSVScanner.delimiterCounts(in: text, records: recordsToDetect)
        var best: CSVDelimiter?
        var bestScore = 0
        for (column, delimiter) in allCases.enumerated() {
            let perRecord = counts.map { $0[column] }
            guard let first = perRecord.first, first > 0 else { continue }
            let score = perRecord.filter { $0 == first }.count * 100 + first
            if score > bestScore {
                bestScore = score
                best = delimiter
            }
        }
        return best ?? standard(forPath: path)
    }
}

/// True for the files Files shows as a table: `.csv` and `.tsv`, in any case.
package enum TableFile {
    private static let extensions: Set<String> = ["csv", "tsv"]

    /// True for `.csv` and `.tsv`.
    package static func isTable(_ path: String) -> Bool {
        extensions.contains((path as NSString).pathExtension.lowercased())
    }

    /// The language the status bar names: `CSV` or `TSV`; `nil` for any other file.
    package static func languageName(of path: String) -> String? {
        let ext = (path as NSString).pathExtension.lowercased()
        return extensions.contains(ext) ? ext.uppercased() : nil
    }
}
