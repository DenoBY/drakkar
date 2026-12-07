import Foundation
import Testing

@testable import DrakkarCore

struct SheetTableTests {
    private static let styles = """
        <styleSheet xmlns="\(WorkbookTests.main)"><numFmts>\
        <numFmt numFmtId="164" formatCode="&quot;$&quot;#,##0.00"/></numFmts><cellXfs>\
        <xf numFmtId="0"/><xf numFmtId="3"/><xf numFmtId="164"/><xf numFmtId="14"/><xf numFmtId="22"/>\
        </cellXfs></styleSheet>
        """

    /// A cell of a test sheet: a number in a style, inline text, or Excel's error.
    private enum Value {
        case number(Double, style: Int = 0)
        case text(String)
        case error(String)
        case formula(String, cached: Double)
    }

    /// A table of the first sheet of a workbook with `rows`, the first of them the header.
    private func table(_ rows: [[Value?]]) throws -> CSVTable {
        var book = WorkbookTests.book()
        book.add("xl/styles.xml", Self.styles)
        book.sheet(Self.rowsXML(rows))
        return CSVTable(sheet: try Workbook(data: book.build()).worksheets[0])
    }

    private static func rowsXML(_ rows: [[Value?]]) -> String {
        rows.enumerated().map { index, cells in
            let row = index + 1
            let parts = cells.enumerated().compactMap { column, value -> String? in
                guard let value else { return nil }
                let place = "\(Character(UnicodeScalar(UInt8(65 + column))))\(row)"
                switch value {
                case .number(let number, let style): return "<c r=\"\(place)\" s=\"\(style)\"><v>\(number)</v></c>"
                case .text(let text): return "<c r=\"\(place)\" t=\"inlineStr\"><is><t>\(text)</t></is></c>"
                case .error(let error): return "<c r=\"\(place)\" t=\"e\"><v>\(error)</v></c>"
                case .formula(let formula, let cached):
                    return "<c r=\"\(place)\" s=\"1\"><f>\(formula)</f><v>\(cached)</v></c>"
                }
            }
            return "<row r=\"\(row)\">\(parts.joined())</row>"
        }
        .joined()
    }

    private func column(_ table: CSVTable, _ column: Int, sortedBy direction: CSVSort.Direction) -> [String] {
        table.sorted(Array(0..<table.rowCount), by: CSVSort(column: column, direction: direction))
            .map { table.cell($0, column) }
    }

    @Test("Row 1 is the header as wide as the sheet; the rows under it show their cells as Excel formats them")
    func headerAndCells() throws {
        let table = try table([
            [.text("name"), .text("amount")],
            [.text("Cloud"), .number(1500, style: 1), .text("past the header")],
            [.text("Office")],
        ])
        #expect(table.isSheet)
        #expect(table.header == ["name", "amount", ""])
        #expect(table.columnCount == 3)
        #expect(table.rowCount == 2)
        #expect(table.cell(0, 1) == "1,500")
        #expect(table.cell(1, 2).isEmpty)
        #expect(table.malformedRows.isEmpty)
        #expect(table.label(ofColumn: 2).isEmpty)
        #expect(table.texts(ofRow: 0) == ["Cloud", "1,500", "past the header"])
    }

    @Test("Rows are numbered as Excel numbers them: the header 1, the first row 2; a CSV's from 1 under no number")
    func numbering() throws {
        let table = try table([[.text("a")], [.text("x")], [.text("y")]])
        #expect(table.headerNumber == 1)
        #expect(table.number(ofRow: 0) == 2)
        #expect(table.number(ofRow: 1) == 3)
        #expect(table.largestNumber == 3)
        let csv = CSVTable("a\nx\ny\n", delimiter: .comma)
        #expect(csv.headerNumber == nil)
        #expect(csv.number(ofRow: 0) == 1)
        #expect(csv.largestNumber == 2)
    }

    @Test("A row copies as its cells joined by tabs, all the sheet's columns, quoted where a tab or a quote needs it")
    func copiedRow() throws {
        let table = try table([
            [.text("a"), .text("b"), .text("c")],
            [.text("x"), .number(1234.5, style: 2)],
            [.text("say \"hi\""), .text("two\tparts"), .text("z")],
        ])
        #expect(table.line(ofRow: 0) == "x\t$1,234.50\t")
        #expect(table.line(ofRow: 1) == "\"say \"\"hi\"\"\"\t\"two\tparts\"\tz")
    }

    @Test("A column of numbers aligns right, errors aside; dates, booleans and text do not")
    func numericColumns() throws {
        let table = try table([
            [.text("n"), .text("day"), .text("label"), .text("mixed")],
            [.number(1, style: 1), .number(46037, style: 3), .text("x"), .number(1)],
            [.error("#DIV/0!"), .number(46038, style: 3), .text("y"), .text("n/a")],
        ])
        #expect(table.numericColumns == [true, false, false, false])
        #expect(table.keyedColumns == [true, true, false, false])
    }

    @Test("Thousands sort by their numbers, not their text, both ways; an error goes last")
    func thousands() throws {
        let table = try table([
            [.text("amount")],
            [.number(1200, style: 1)], [.number(10000, style: 1)], [.error("#DIV/0!")], [.number(950, style: 1)],
        ])
        #expect(column(table, 0, sortedBy: .ascending) == ["950", "1,200", "10,000", "#DIV/0!"])
        #expect(column(table, 0, sortedBy: .descending) == ["10,000", "1,200", "950", "#DIV/0!"])
    }

    @Test("Currency with a sign before it sorts by the numbers, a negative one first")
    func currency() throws {
        let table = try table([
            [.text("price")], [.number(5, style: 2)], [.number(1234.5, style: 2)], [.number(-20, style: 2)],
        ])
        #expect(column(table, 0, sortedBy: .ascending) == ["-$20.00", "$5.00", "$1,234.50"])
    }

    @Test("Dates sort by their moments, not their text: a day shown without its evening goes after its noon")
    func dates() throws {
        let table = try table([
            [.text("when")],
            [.number(46037.75, style: 3)], [.number(46037.5, style: 4)], [.number(46036, style: 3)],
        ])
        #expect(column(table, 0, sortedBy: .ascending) == ["2026-01-14", "2026-01-15 12:00", "2026-01-15"])
        #expect(!table.numericColumns[0])
    }

    @Test("A formula shows its saved value and keeps its text; a text's table has no formulas")
    func formulas() throws {
        let table = try table([[.text("sum")], [.formula("SUM(B2:B3)", cached: 2500)]])
        #expect(table.cell(0, 0) == "2,500")
        #expect(table.formula(0, 0) == "=SUM(B2:B3)")
        #expect(table.formula(0, 1) == nil)
        #expect(CSVTable("a\n1\n", delimiter: .comma).formula(0, 0) == nil)
    }

    @Test("The filter finds a cell by the text it shows")
    func filter() throws {
        let table = try table([[.text("amount")], [.number(1200, style: 1)], [.number(950, style: 1)]])
        #expect(CSVSearch(table).rows(matching: "1,2") == [0])
    }

    @Test("A sheet without a value is empty; one with only its header has no rows")
    func emptySheets() throws {
        let empty = try table([])
        #expect(empty.isEmpty)
        #expect(empty.rowCount == 0)
        #expect(empty.columnCount == 0)
        let header = try table([[.text("a"), .text("b")]])
        #expect(!header.isEmpty)
        #expect(header.rowCount == 0)
        #expect(header.widestCharacters == [3, 3])
    }

    @Test("A sheet of 200,000 rows makes its table, sorts and filters in reasonable time")
    func largeSheet() throws {
        var rows = ""
        rows.reserveCapacity(200_000 * 140)
        for row in 1...200_000 {
            rows += "<row r=\"\(row)\"><c r=\"A\(row)\"><v>\(row)</v></c><c r=\"B\(row)\" t=\"inlineStr\"><is><t>event"
            rows += " \(row % 997)</t></is></c><c r=\"C\(row)\" s=\"4\"><v>\(46037 + Double(row % 1000) / 7)</v></c>"
            rows += "<c r=\"D\(row)\" s=\"1\"><v>\((row * 7919) % 100_000)</v></c></row>"
        }
        var book = WorkbookTests.book()
        book.add("xl/styles.xml", Self.styles)
        book.sheet(rows)
        let data = book.build()
        let clock = ContinuousClock()
        var parsed: Worksheet?
        let parse = try clock.measure { parsed = try Workbook(data: data).worksheets[0] }
        let sheet = try #require(parsed)
        var made: CSVTable?
        let build = clock.measure { made = CSVTable(sheet: sheet) }
        let table = try #require(made)
        let all = Array(0..<table.rowCount)
        let sort = clock.measure { _ = table.sorted(all, by: CSVSort(column: 3, direction: .descending)) }
        var found: [Int] = []
        let filter = clock.measure { found = CSVSearch(table).rows(matching: "event 99") }
        print("200,000 rows: parse \(parse), table \(build), sort \(sort), filter \(filter)")
        #expect(table.rowCount == 199_999)
        #expect(table.numericColumns == [true, false, false, true])
        #expect(table.number(ofRow: 199_998) == 200_000)
        #expect(!found.isEmpty)
        #expect(build < .seconds(5))
    }
}
