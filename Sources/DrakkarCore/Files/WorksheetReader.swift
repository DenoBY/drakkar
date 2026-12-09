import Foundation

/// A cell as a sheet keeps it, in 16 bytes.
///
/// A sheet of millions of cells stays small this way; a cell's text is made only when it is shown.
struct StoredCell: Sendable {
    enum Kind: UInt8, Sendable {
        /// `payload` is the number's bits.
        case number
        /// A date written as ISO 8601 text, `t="d"`: `payload` is its serial number's bits.
        case isoDate
        /// `payload` is an index into the workbook's shared strings.
        case shared
        /// `payload` is an index into the sheet's own strings.
        case text
        /// `payload` is 1 for true.
        case bool
        /// An error such as `#DIV/0!`: `payload` is an index into the sheet's own strings.
        case error
    }

    var payload: UInt64
    /// The zero-based column.
    var column: UInt16
    /// The cell style, an index into the workbook's cell formats.
    var style: UInt16
    var kind: Kind
}

/// A worksheet part, read into stored cells.
final class WorksheetReader: PartReader {
    /// The cells in the order of the part; ``cellRows`` holds each one's zero-based row.
    private(set) var cells: [StoredCell] = []
    private(set) var cellRows: [UInt32] = []
    /// The strings of inline, formula-string and error cells.
    private(set) var strings: [String] = []
    /// Formulas by ``Worksheet/position(row:column:)``, with the leading `=`.
    private(set) var formulas: [Int: String] = [:]
    /// The rows and columns from A1 to the last cell with a value.
    private(set) var rowCount = 0
    private(set) var columnCount = 0
    /// The cells every sheet read so far holds, against the limit.
    private(set) var cellTotal: Int

    private let part: String
    private let sharedStringCount: Int
    private let cellLimit: Int
    private let date1904: Bool
    private var inSheetData = false
    private var row = -1
    private var column = -1
    private var cell = OpenCell()
    private var capture = Capture.nothing
    private var captured = ""
    private var phonetic = 0
    /// The formula of each shared group by its `si`, and the cell that writes it out.
    private var sharedFormulas: [String: SharedFormula] = [:]

    /// The largest sheet Excel allows.
    static let maximumRows = 1_048_576
    static let maximumColumns = 16_384

    private struct SharedFormula {
        var formula: String
        var row: Int
        var column: Int
    }

    private enum Capture {
        case nothing
        case value
        case formula
        case inlineText
    }

    /// What the cell being read has so far.
    private struct OpenCell {
        var type: String?
        var style = 0
        var value: String?
        var inline: String?
        var formula: String?
        var formulaType: String?
        var sharedIndex: String?
    }

    init(part: String, sharedStringCount: Int, cellLimit: Int, cellsBefore: Int, date1904: Bool) {
        self.part = part
        self.sharedStringCount = sharedStringCount
        self.cellLimit = cellLimit
        self.date1904 = date1904
        cellTotal = cellsBefore
    }

    override func start(_ name: String, attributes: [String: String], parser: XMLParser) {
        switch name {
        case "sheetData":
            inSheetData = true
        case "row" where inSheetData:
            row = attributes["r"].flatMap { Int($0) }.map { $0 - 1 } ?? row + 1
            column = -1
        case "c" where inSheetData:
            startCell(attributes, parser)
        case "v" where inSheetData:
            begin(.value)
        case "f" where inSheetData:
            begin(.formula)
            cell.formulaType = attributes["t"]
            cell.sharedIndex = attributes["si"]
        case "is":
            cell.inline = ""
        case "t" where cell.inline != nil && phonetic == 0:
            begin(.inlineText)
        case "rPh":
            phonetic += 1
        default:
            break
        }
    }

    override func end(_ name: String, parser: XMLParser) {
        switch name {
        case "sheetData":
            inSheetData = false
        case "v" where capture == .value:
            cell.value = captured
            capture = .nothing
        case "f" where capture == .formula:
            cell.formula = captured
            capture = .nothing
        case "t" where capture == .inlineText:
            cell.inline? += captured
            capture = .nothing
        case "rPh":
            phonetic -= 1
        case "c" where inSheetData:
            finishCell(parser)
        default:
            break
        }
    }

    override func text(_ string: String) {
        if capture != .nothing { captured += string }
    }

    private func begin(_ what: Capture) {
        capture = what
        captured = ""
    }

    private func startCell(_ attributes: [String: String], _ parser: XMLParser) {
        cell = OpenCell(type: attributes["t"], style: attributes["s"].flatMap { Int($0) } ?? 0)
        if let reference = attributes["r"] {
            guard let place = Self.place(of: reference) else {
                fail(.unreadable("\(part) has a cell outside the sheet: \(reference)"), parser)
                return
            }
            (row, column) = place
        } else {
            row = max(row, 0)
            column += 1
        }
        guard row < Self.maximumRows, column < Self.maximumColumns else {
            fail(.unreadable("\(part) has a cell outside the sheet"), parser)
            return
        }
    }

    private func finishCell(_ parser: XMLParser) {
        let formula = formulaText()
        guard let (kind, payload) = value() else { return }
        cells.append(
            StoredCell(payload: payload, column: UInt16(column), style: UInt16(clamping: cell.style), kind: kind)
        )
        cellRows.append(UInt32(row))
        rowCount = max(rowCount, row + 1)
        columnCount = max(columnCount, column + 1)
        if let formula { formulas[Worksheet.position(row: row, column: column)] = "=" + formula }
        cellTotal += 1
        if cellTotal > cellLimit { fail(.tooLarge(reason: WorkbookError.cellsReason(cellLimit)), parser) }
    }

    /// The cell's value as it is stored; `nil` for a cell with none, such as a formula Excel never calculated.
    private func value() -> (StoredCell.Kind, UInt64)? {
        switch cell.type {
        case "s": sharedValue()
        case "inlineStr": (cell.inline ?? cell.value).map { (.text, own(Self.unescaped($0))) }
        case "b": cell.value.map { (.bool, $0.trimmingCharacters(in: .whitespaces) == "1" ? 1 : 0) }
        case "str", "e", "d": textValue()
        default: numberValue()
        }
    }

    private func sharedValue() -> (StoredCell.Kind, UInt64)? {
        guard let index = cell.value.flatMap({ Int($0.trimmingCharacters(in: .whitespaces)) }),
            (0..<sharedStringCount).contains(index)
        else { return nil }
        return (.shared, UInt64(index))
    }

    /// A formula's string, an error or an ISO date: none when the text is empty.
    private func textValue() -> (StoredCell.Kind, UInt64)? {
        guard let text = cell.value, !text.isEmpty else { return nil }
        switch cell.type {
        case "e":
            return (.error, own(text))
        case "d":
            guard let serial = ExcelDate.serial(iso: text, date1904: date1904) else { return (.text, own(text)) }
            return (.isoDate, serial.bitPattern)
        default:
            return (.text, own(text))
        }
    }

    private func numberValue() -> (StoredCell.Kind, UInt64)? {
        guard let text = cell.value?.trimmingCharacters(in: .whitespaces), !text.isEmpty else { return nil }
        guard let number = Double(text) else { return (.text, own(text)) }
        return (.number, number.bitPattern)
    }

    private func own(_ text: String) -> UInt64 {
        strings.append(text)
        return UInt64(strings.count - 1)
    }

    /// The cell's formula; a cell of a shared group has only the group's number and takes the group's formula,
    /// moved by its distance from the cell that writes it out.
    private func formulaText() -> String? {
        guard let formula = cell.formula else { return nil }
        guard cell.formulaType == "shared", let index = cell.sharedIndex else { return formula.isEmpty ? nil : formula }
        if !formula.isEmpty {
            sharedFormulas[index] = SharedFormula(formula: formula, row: row, column: column)
            return formula
        }
        guard let group = sharedFormulas[index] else { return nil }
        return FormulaShift.shift(group.formula, rows: row - group.row, columns: column - group.column)
    }

    /// Finds the zero-based row and column of a reference such as `C12`.
    static func place(of reference: String) -> (row: Int, column: Int)? {
        var column = 0
        var row = 0
        var letters = 0
        var digits = 0
        for byte in reference.utf8 {
            switch byte {
            case UInt8(ascii: "A")...UInt8(ascii: "Z") where digits == 0:
                column = column * 26 + Int(byte - UInt8(ascii: "A")) + 1
                letters += 1
            case UInt8(ascii: "a")...UInt8(ascii: "z") where digits == 0:
                column = column * 26 + Int(byte - UInt8(ascii: "a")) + 1
                letters += 1
            case UInt8(ascii: "0")...UInt8(ascii: "9") where letters > 0:
                row = row * 10 + Int(byte - UInt8(ascii: "0"))
                digits += 1
            default:
                return nil
            }
            guard letters <= 3, digits <= 7 else { return nil }
        }
        guard letters > 0, digits > 0, row > 0, column <= maximumColumns, row <= maximumRows else { return nil }
        return (row - 1, column - 1)
    }
}

/// Moves the relative references of a formula, as Excel does for each cell of a shared formula.
enum FormulaShift {
    /// Moves every reference without `$` by `rows` and `columns`.
    ///
    /// - Parameters:
    ///   - formula: The formula without `=`.
    ///   - rows: How many rows down the cell is from the one that writes the formula out.
    ///   - columns: How many columns right it is.
    /// - Returns: The formula as the cell has it; a reference moved off the sheet reads `#REF!`.
    static func shift(_ formula: String, rows: Int, columns: Int) -> String {
        guard rows != 0 || columns != 0 else { return formula }
        let characters = Array(formula)
        var result = ""
        var position = 0
        while position < characters.count {
            let character = characters[position]
            if character == "\"" || character == "'" {
                let end = (characters[(position + 1)...].firstIndex(of: character) ?? characters.count - 1) + 1
                result += String(characters[position..<min(end, characters.count)])
                position = end
                continue
            }
            let previous = position > 0 ? characters[position - 1] : " "
            if !isNamePart(previous), let reference = Reference(characters, at: position) {
                result += reference.moved(rows: rows, columns: columns)
                position = reference.end
                continue
            }
            result.append(character)
            position += 1
        }
        return result
    }

    private static func isNamePart(_ character: Character) -> Bool {
        character.isLetter || character.isNumber || character == "_" || character == "." || character == "$"
    }

    /// A cell reference such as `$C12` in a formula.
    private struct Reference {
        var column: Int
        var row: Int
        var fixedColumn: Bool
        var fixedRow: Bool
        var end: Int

        init?(_ characters: [Character], at start: Int) {
            var position = start
            fixedColumn = characters[position] == "$"
            if fixedColumn { position += 1 }
            let letters = position
            column = 0
            while position < characters.count, let ascii = characters[position].asciiValue, ascii.isLetter {
                guard position - letters < 3 else { return nil }
                column = column * 26 + Int(ascii & 0xDF - UInt8(ascii: "A")) + 1
                position += 1
            }
            guard position > letters, position < characters.count else { return nil }
            fixedRow = characters[position] == "$"
            if fixedRow { position += 1 }
            let digits = position
            row = 0
            while position < characters.count, let digit = characters[position].wholeNumberValue,
                characters[position].isASCII
            {
                guard position - digits < 7 else { return nil }
                row = row * 10 + digit
                position += 1
            }
            guard position > digits else { return nil }
            // A function such as `LOG10(` or a name such as `A1B` is no reference.
            if position < characters.count, isNamePart(characters[position]) || characters[position] == "(" {
                return nil
            }
            end = position
        }

        func moved(rows: Int, columns: Int) -> String {
            let newColumn = fixedColumn ? column : column + columns
            let newRow = fixedRow ? row : row + rows
            guard (1...WorksheetReader.maximumColumns).contains(newColumn),
                (1...WorksheetReader.maximumRows).contains(newRow)
            else { return "#REF!" }
            return (fixedColumn ? "$" : "") + Self.letters(of: newColumn) + (fixedRow ? "$" : "") + String(newRow)
        }

        /// Writes a one-based column as letters: 1 is `A`, 28 is `AB`.
        static func letters(of column: Int) -> String {
            var column = column
            var letters = ""
            while column > 0 {
                let remainder = (column - 1) % 26
                letters.insert(Character(Unicode.Scalar(UInt8(ascii: "A") + UInt8(remainder))), at: letters.startIndex)
                column = (column - 1) / 26
            }
            return letters
        }
    }
}

extension UInt8 {
    fileprivate var isLetter: Bool {
        (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(self) || (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(self)
    }
}
