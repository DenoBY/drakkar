import Foundation

/// A CSV or TSV file read as a table: its first record is the header, the rest are rows.
///
/// A row with fewer fields than the header reads its missing cells as empty; one with more adds columns past the
/// header's, which have no name. Both are malformed.
package struct CSVTable: Sendable {
    /// The delimiter the text was read with.
    package let delimiter: CSVDelimiter
    /// The header's fields, as many as it has.
    package let header: [String]
    /// Columns of the widest record: the header's and those rows with more fields add.
    package let columnCount: Int
    /// The file line each row starts on, one-based: a quoted line break makes a row span more lines.
    package let lines: [Int]
    /// The file line the header starts on.
    package let headerLine: Int
    /// The rows with another number of fields than the header, in file order.
    package let malformedRows: [Int]
    /// True for each column whose cells are all numbers, empty ones aside, and at least one is.
    package let numericColumns: [Bool]
    /// The characters the widest of each column's label and its first ``widthSample`` cells needs, with room for
    /// the sort arrow beside the label.
    package let widestCharacters: [Int]
    /// The rows' fields one after another; ``rowStarts`` tells where each row's begin.
    private let fields: [String]
    /// Where each row's fields begin in ``fields``, and one more for the end.
    private let rowStarts: [Int]

    /// The cells the widths are measured on: enough to size a column without reading every row.
    package static let widthSample = 2000

    /// True for a text with no records: nothing to show.
    package var isEmpty: Bool { header.isEmpty }

    /// The number of rows under the header.
    package var rowCount: Int { lines.count }

    /// Reads `text` with `delimiter`.
    package init(_ text: String, delimiter: CSVDelimiter) {
        var text = text
        text.makeContiguousUTF8()
        var records = Records()
        text.utf8.withContiguousStorageIfAvailable { bytes in
            var scanner = CSVScanner(bytes, delimiter: delimiter.byte)
            var record: [String] = []
            while let line = scanner.next(into: &record) { records.add(record, at: line) }
        }
        self.delimiter = delimiter
        header = records.header
        headerLine = records.headerLine
        fields = records.fields
        rowStarts = records.rowStarts
        lines = records.lines
        columnCount = records.columnCount
        malformedRows = records.malformed
        numericColumns = (0..<records.columnCount).map { column in
            Self.isNumeric(column, fields: records.fields, starts: records.rowStarts)
        }
        widestCharacters = (0..<records.columnCount).map { column in
            Self.widest(column, header: records.header, fields: records.fields, starts: records.rowStarts)
        }
    }

    /// The number of fields `row` has in the file.
    package func fieldCount(ofRow row: Int) -> Int {
        rowStarts[row + 1] - rowStarts[row]
    }

    /// The text of a cell; empty past the end of a short row.
    package func cell(_ row: Int, _ column: Int) -> String {
        Self.cell(row, column, fields: fields, starts: rowStarts)
    }

    /// The label of a column's header: the header's field, or `#7` for a column past the header's.
    package func label(ofColumn column: Int) -> String {
        column < header.count ? header[column] : "#\(column + 1)"
    }

    /// The row as a line of the file: the header's number of fields, in quotes where the delimiter, a quote or a
    /// line break needs them, joined by the delimiter.
    package func line(ofRow row: Int) -> String {
        let count = max(header.count, 1)
        return (0..<count).map { quoted(cell(row, $0)) }.joined(separator: delimiter.character)
    }

    private func quoted(_ value: String) -> String {
        guard value.contains(delimiter.character) || value.contains("\"") || value.contains("\n") else { return value }
        return "\"" + value.replacing("\"", with: "\"\"") + "\""
    }

    private static func cell(_ row: Int, _ column: Int, fields: [String], starts: [Int]) -> String {
        let index = starts[row] + column
        return index < starts[row + 1] ? fields[index] : ""
    }

    private static func isNumeric(_ column: Int, fields: [String], starts: [Int]) -> Bool {
        var any = false
        for row in 0..<(starts.count - 1) {
            let value = cell(row, column, fields: fields, starts: starts)
            guard !value.isEmpty else { continue }
            guard CSVNumber.isNumber(value) else { return false }
            any = true
        }
        return any
    }

    private static func widest(_ column: Int, header: [String], fields: [String], starts: [Int]) -> Int {
        let label = column < header.count ? header[column] : "#\(column + 1)"
        var widest = label.count + 2
        for row in 0..<min(starts.count - 1, widthSample) {
            widest = max(widest, cell(row, column, fields: fields, starts: starts).count)
        }
        return widest
    }
}

/// The records of a text as they are read: the first is the header.
private struct Records {
    var header: [String] = []
    var headerLine = 1
    var fields: [String] = []
    var rowStarts = [0]
    var lines: [Int] = []
    var malformed: [Int] = []
    var columnCount = 0

    mutating func add(_ record: [String], at line: Int) {
        columnCount = max(columnCount, record.count)
        guard !header.isEmpty else {
            header = record
            headerLine = line
            return
        }
        if record.count != header.count { malformed.append(lines.count) }
        fields.append(contentsOf: record)
        rowStarts.append(fields.count)
        lines.append(line)
    }
}

/// Numbers as a table compares them: `-12`, `3.50`; nothing else.
package enum CSVNumber {
    /// The value of `text` when it is an optional minus, digits, and optionally a point and more digits.
    package static func value(of text: String) -> Double? {
        isNumber(text) ? Double(text) : nil
    }

    /// True for an optional minus, digits, and optionally a point and more digits.
    package static func isNumber(_ text: String) -> Bool {
        var digits = 0
        var afterPoint: Int?
        for (index, byte) in text.utf8.enumerated() {
            switch byte {
            case UInt8(ascii: "0")...UInt8(ascii: "9"):
                if let count = afterPoint { afterPoint = count + 1 } else { digits += 1 }
            case UInt8(ascii: "-") where index == 0:
                continue
            case UInt8(ascii: ".") where afterPoint == nil && digits > 0:
                afterPoint = 0
            default:
                return false
            }
        }
        return digits > 0 && afterPoint != 0
    }
}
