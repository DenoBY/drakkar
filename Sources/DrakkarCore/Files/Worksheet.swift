import Foundation

/// A worksheet of a workbook as a grid from A1 to its last cell with a value.
///
/// Row 0 is the sheet's row 1, column 0 its column A. A merged cell keeps its value in its top left cell; the
/// cells it covers are empty, as Excel stores them. Cells are kept compact and read as text only when asked.
package struct Worksheet: Sendable {
    /// The name on the sheet's tab.
    package let name: String
    /// Rows from row 1 to the last row with a value.
    package let rowCount: Int
    /// Columns from column A to the last column with a value.
    package let columnCount: Int
    /// The stored cells, row by row, each row's in column order.
    private let cells: [StoredCell]
    /// Where each row's cells begin in ``cells``, and one more for the end.
    private let rowStarts: [Int32]
    private let strings: [String]
    private let shared: [String]
    private let formats: [CellFormat]
    private let formulas: [Int: String]
    private let date1904: Bool

    /// True for a sheet without a single value.
    package var isEmpty: Bool { rowCount == 0 }

    init(name: String, reader: WorksheetReader, shared: [String], formats: [CellFormat], date1904: Bool) {
        self.name = name
        self.shared = shared
        self.formats = formats
        self.date1904 = date1904
        strings = reader.strings
        formulas = reader.formulas
        rowCount = reader.rowCount
        columnCount = reader.columnCount
        let (cells, rows) = Self.inOrder(reader.cells, rows: reader.cellRows)
        self.cells = cells
        var starts = [Int32](repeating: 0, count: rowCount + 1)
        for row in rows { starts[Int(row) + 1] += 1 }
        for row in 0..<rowCount { starts[row + 1] += starts[row] }
        rowStarts = starts
    }

    /// Sorts the cells by row and column, keeping the last of a cell written twice; a sheet in order, as writers
    /// leave it, is kept as is.
    private static func inOrder(_ cells: [StoredCell], rows: [UInt32]) -> ([StoredCell], [UInt32]) {
        let key = { (index: Int) in UInt64(rows[index]) << 16 | UInt64(cells[index].column) }
        guard cells.indices.dropFirst().contains(where: { key($0 - 1) >= key($0) }) else { return (cells, rows) }
        var order = Array(cells.indices)
        order.sort { (key($0), $0) < (key($1), $1) }
        var sortedCells: [StoredCell] = []
        var sortedRows: [UInt32] = []
        for (place, index) in order.enumerated() where place + 1 == order.count || key(order[place + 1]) != key(index) {
            sortedCells.append(cells[index])
            sortedRows.append(rows[index])
        }
        return (sortedCells, sortedRows)
    }

    /// Reads a cell.
    ///
    /// - Parameters:
    ///   - row: The zero-based row: 0 is the sheet's row 1.
    ///   - column: The zero-based column: 0 is column A.
    /// - Returns: The cell as shown; an empty cell past the sheet's last value or without one.
    package func cell(row: Int, column: Int) -> SheetCell {
        guard row >= 0, row < rowCount, column >= 0, let index = index(row: row, column: column) else {
            return .empty
        }
        return shown(cells[index], formula: formulas.isEmpty ? nil : formulas[Self.position(row: row, column: column)])
    }

    /// Reads a row's cells, as many as the sheet has columns.
    ///
    /// - Parameter row: The zero-based row: 0 is the sheet's row 1.
    /// - Returns: ``columnCount`` cells, empty where the row has no value.
    package func row(_ row: Int) -> [SheetCell] {
        var result = [SheetCell](repeating: .empty, count: columnCount)
        guard row >= 0, row < rowCount else { return result }
        for index in Int(rowStarts[row])..<Int(rowStarts[row + 1]) {
            let column = Int(cells[index].column)
            let formula = formulas.isEmpty ? nil : formulas[Self.position(row: row, column: column)]
            result[column] = shown(cells[index], formula: formula)
        }
        return result
    }

    /// Reads the number under a cell without formatting it: what a sort compares.
    ///
    /// - Parameters:
    ///   - row: The zero-based row: 0 is the sheet's row 1.
    ///   - column: The zero-based column: 0 is column A.
    /// - Returns: The cell's ``SheetCell/sortKey``.
    package func sortKey(row: Int, column: Int) -> Double? {
        guard row >= 0, row < rowCount, column >= 0, let index = index(row: row, column: column) else { return nil }
        let cell = cells[index]
        switch cell.kind {
        case .number, .isoDate: return Double(bitPattern: cell.payload)
        case .bool: return cell.payload == 1 ? 1 : 0
        case .shared, .text, .error: return nil
        }
    }

    /// Reads the kinds of value each column holds from `row` down, without formatting a cell.
    ///
    /// A number counts as a date when its cell's format is a date's.
    ///
    /// - Parameter row: The zero-based first row read.
    /// - Returns: ``columnCount`` sets, empty for a column without a value from `row`.
    package func columnKinds(from row: Int) -> [Set<SheetCell.Kind>] {
        var kinds = [Set<SheetCell.Kind>](repeating: [], count: columnCount)
        guard row < rowCount else { return kinds }
        for index in Int(rowStarts[max(0, row)])..<cells.count {
            let cell = cells[index]
            let kind: SheetCell.Kind =
                switch cell.kind {
                case .number:
                    Int(cell.style) < formats.count && formats[Int(cell.style)].isDate ? .date : .number
                case .isoDate: .date
                case .shared, .text: .text
                case .bool: .bool
                case .error: .error
                }
            kinds[Int(cell.column)].insert(kind)
        }
        return kinds
    }

    /// The key of a cell in the formulas of a sheet.
    static func position(row: Int, column: Int) -> Int {
        row * WorksheetReader.maximumColumns + column
    }

    private func index(row: Int, column: Int) -> Int? {
        var low = Int(rowStarts[row])
        var high = Int(rowStarts[row + 1])
        while low < high {
            let middle = (low + high) / 2
            let found = Int(cells[middle].column)
            if found == column { return middle }
            if found < column { low = middle + 1 } else { high = middle }
        }
        return nil
    }

    private func shown(_ cell: StoredCell, formula: String?) -> SheetCell {
        let format = Int(cell.style) < formats.count ? formats[Int(cell.style)] : .general
        switch cell.kind {
        case .number:
            let value = Double(bitPattern: cell.payload)
            let (text, isDate) = format.format(value, date1904: date1904)
            return SheetCell(text: text, sortKey: value, formula: formula, kind: isDate ? .date : .number)
        case .isoDate:
            let value = Double(bitPattern: cell.payload)
            let layout = format.isDate ? format : .date(DateLayout(dateWithTime: value != value.rounded(.down)))
            let (text, _) = layout.format(value, date1904: date1904)
            return SheetCell(text: text, sortKey: value, formula: formula, kind: .date)
        case .shared:
            return SheetCell(text: shared[Int(cell.payload)], sortKey: nil, formula: formula, kind: .text)
        case .text:
            return SheetCell(text: strings[Int(cell.payload)], sortKey: nil, formula: formula, kind: .text)
        case .bool:
            let isTrue = cell.payload == 1
            return SheetCell(text: isTrue ? "TRUE" : "FALSE", sortKey: isTrue ? 1 : 0, formula: formula, kind: .bool)
        case .error:
            return SheetCell(text: strings[Int(cell.payload)], sortKey: nil, formula: formula, kind: .error)
        }
    }
}

/// A cell of a worksheet as it is shown.
package struct SheetCell: Sendable, Hashable {
    /// What the cell holds.
    package enum Kind: Sendable, Hashable {
        case empty
        case text
        case number
        /// A number formatted as a date or a time.
        case date
        case bool
        /// An error value Excel calculated, such as `#DIV/0!`.
        case error
    }

    /// The text as Excel shows it, by the cell's number format: `1,234.50`, `12.5%`, `2026-01-15 14:30`.
    package var text: String
    /// The number under a number, a date (its serial number) or a boolean (1 or 0); `nil` for text, errors and
    /// empty cells.
    package var sortKey: Double?
    /// The formula with its leading `=`, when the cell has one; its value is the one Excel saved.
    package var formula: String?
    package var kind: Kind

    /// True for a number that is not a date: it lines up to the right and sorts as a number.
    package var isNumber: Bool { kind == .number }

    /// A cell without a value.
    package static let empty = SheetCell(text: "", sortKey: nil, formula: nil, kind: .empty)
}
