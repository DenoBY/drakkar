import Foundation

/// A CSV or TSV file read as a table: its first record is the header, the rest are rows; or a worksheet of a workbook
/// read the same way, its row 1 the header.
///
/// A row with fewer fields than the header reads its missing cells as empty; one with more adds columns past the
/// header's, which have no name. Both are malformed. A worksheet has neither: its header spans all its columns.
package struct CSVTable: Sendable {
    /// The delimiter the text was read with; a worksheet's rows are copied with tabs.
    package let delimiter: CSVDelimiter
    /// The header's fields, as many as it has.
    package let header: [String]
    /// Columns of the widest record: the header's and those rows with more fields add.
    package let columnCount: Int
    /// The file line each row starts on, one-based.
    ///
    /// A quoted line break makes a row span more lines. Empty for a worksheet, whose rows are its own:
    /// ``number(ofRow:)``.
    package let lines: [Int]
    /// The file line the header starts on.
    package let headerLine: Int
    /// The rows with another number of fields than the header, in file order.
    package let malformedRows: [Int]
    /// True for each column whose cells are all numbers, empty ones aside, and at least one is.
    ///
    /// Such a column aligns right. A worksheet's column by its cells' types, Excel's errors aside.
    package let numericColumns: [Bool]
    /// The characters the widest of each column's label and its first ``widthSample`` cells needs, with room for
    /// the sort arrow beside the label.
    package let widestCharacters: [Int]
    /// The number of rows under the header.
    package let rowCount: Int
    /// True for each column that sorts by the numbers under its cells, not by its text: a numeric column, and a
    /// worksheet's column of dates and booleans too.
    let keyedColumns: [Bool]
    let cells: Cells

    /// Where a table's cells come from.
    enum Cells: Sendable {
        /// The rows' fields one after another, and where each row's begin, with one more for the end.
        case fields([String], starts: [Int])
        /// A worksheet: the table's row 0 is the sheet's row 2.
        case sheet(Worksheet)
    }

    /// The cells the widths are measured on: enough to size a column without reading every row.
    package static let widthSample = 2000

    /// True for a text with no records, or a sheet without a value: nothing to show.
    package var isEmpty: Bool { header.isEmpty }

    /// True for a worksheet's table: its rows are numbered as Excel numbers them.
    package var isSheet: Bool {
        if case .sheet = cells { return true }
        return false
    }

    /// The number a row shows beside it: its place under the header from 1, or a worksheet's row as Excel numbers
    /// it, the header being row 1.
    package func number(ofRow row: Int) -> Int {
        isSheet ? row + 2 : row + 1
    }

    /// The number of the header row shown over the row numbers: 1 for a worksheet; `nil` for a text, whose header
    /// is no row.
    package var headerNumber: Int? {
        isSheet ? 1 : nil
    }

    /// The largest number beside a row.
    package var largestNumber: Int {
        number(ofRow: max(0, rowCount - 1))
    }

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
        cells = .fields(records.fields, starts: records.rowStarts)
        lines = records.lines
        rowCount = records.lines.count
        columnCount = records.columnCount
        malformedRows = records.malformed
        let numeric = (0..<records.columnCount).map { column in
            Self.isNumeric(column, fields: records.fields, starts: records.rowStarts)
        }
        numericColumns = numeric
        keyedColumns = numeric
        widestCharacters = (0..<records.columnCount).map { column in
            Self.widest(column, header: records.header, fields: records.fields, starts: records.rowStarts)
        }
    }

    /// Reads a worksheet as a table: its row 1 is the header, as wide as the sheet, the rest are rows.
    ///
    /// The cells are read from the sheet as they are shown, not copied: a sheet of hundreds of thousands of rows
    /// makes its table at once.
    package init(sheet: Worksheet) {
        delimiter = .tab
        header = sheet.isEmpty ? [] : sheet.row(0).map(\.text)
        headerLine = 1
        lines = []
        malformedRows = []
        rowCount = max(0, sheet.rowCount - 1)
        columnCount = sheet.isEmpty ? 0 : sheet.columnCount
        cells = .sheet(sheet)
        let kinds = sheet.columnKinds(from: 1)
        numericColumns = kinds.map { kinds in
            kinds.contains(.number) && kinds.isSubset(of: [.number, .error])
        }
        keyedColumns = kinds.map { kinds in
            !kinds.subtracting([.error]).isEmpty && kinds.isSubset(of: [.number, .date, .bool, .error])
        }
        var widest = header.map { $0.count + 2 }
        for row in 1..<max(1, min(sheet.rowCount, Self.widthSample + 1)) {
            for (column, cell) in sheet.row(row).enumerated() where cell.text.count > widest[column] {
                widest[column] = cell.text.count
            }
        }
        widestCharacters = widest
    }

    /// The number of fields `row` has in the file; a worksheet's every row has all its columns.
    package func fieldCount(ofRow row: Int) -> Int {
        switch cells {
        case .fields(_, let starts): starts[row + 1] - starts[row]
        case .sheet: columnCount
        }
    }

    /// The text of a cell; empty past the end of a short row.
    package func cell(_ row: Int, _ column: Int) -> String {
        switch cells {
        case .fields(let fields, let starts): Self.cell(row, column, fields: fields, starts: starts)
        case .sheet(let sheet): sheet.cell(row: row + 1, column: column).text
        }
    }

    /// The text of each cell of a row, as many as it has fields.
    package func texts(ofRow row: Int) -> [String] {
        switch cells {
        case .fields(let fields, let starts): Array(fields[starts[row]..<starts[row + 1]])
        case .sheet(let sheet): sheet.row(row + 1).map(\.text)
        }
    }

    /// The formula of a worksheet's cell, with its leading `=`; `nil` for a cell without one and for a text.
    package func formula(_ row: Int, _ column: Int) -> String? {
        guard case .sheet(let sheet) = cells else { return nil }
        return sheet.cell(row: row + 1, column: column).formula
    }

    /// The number a keyed column sorts a cell by: a text's number, a worksheet cell's ``SheetCell/sortKey``.
    func sortKey(_ row: Int, _ column: Int) -> Double? {
        switch cells {
        case .fields: CSVNumber.value(of: cell(row, column))
        case .sheet(let sheet): sheet.sortKey(row: row + 1, column: column)
        }
    }

    /// The label of a column's header: the header's field, or `#7` for a column past the header's.
    package func label(ofColumn column: Int) -> String {
        column < header.count ? header[column] : "#\(column + 1)"
    }

    /// The row as a line of the file: the header's number of fields, in quotes where the delimiter, a quote or a
    /// line break needs them, joined by the delimiter; a worksheet's row as its cells joined by tabs.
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
