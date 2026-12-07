import DrakkarCore
import DrakkarState
import Testing

@testable import DrakkarUI

@MainActor
@Suite("CSV table in the status bar")
struct TableSizeTests {
    private func facts(rows: Int, columns: Int, shown: Int? = nil) -> TableFacts {
        TableFacts(rows: rows, columns: columns, shownRows: shown, delimiter: .comma, isDetected: true)
    }

    @Test("The size counts rows and columns, the filter's rows of all, and an empty file's 0 rows")
    func size() {
        #expect(TableSize.text(facts(rows: 30, columns: 6)) == "30 rows × 6 cols")
        #expect(TableSize.text(facts(rows: 30, columns: 6, shown: 11)) == "11 of 30 rows × 6 cols")
        #expect(TableSize.text(facts(rows: 1, columns: 1)) == "1 row × 1 col")
        #expect(TableSize.text(facts(rows: 200_000, columns: 6)) == "200,000 rows × 6 cols")
        #expect(TableSize.text(facts(rows: 0, columns: 0)) == "0 rows")
    }

    @Test("A workbook's sheet counts as a CSV file does: rows under the header, the filter's of all")
    func sheetSize() {
        #expect(TableSize.text(SpreadsheetFacts(rows: 200_000, columns: 6)) == "200,000 rows × 6 cols")
        #expect(TableSize.text(SpreadsheetFacts(rows: 10, columns: 5, shownRows: 0)) == "0 of 10 rows × 5 cols")
        #expect(TableSize.text(SpreadsheetFacts(rows: 0, columns: 3)) == "0 rows × 3 cols")
        #expect(TableSize.text(SpreadsheetFacts(rows: 0, columns: 0)) == "0 rows")
    }

    @Test("The warning's tooltip names the malformed rows, the first few of many, and the next click's line")
    func malformedHint() {
        let one = TableSize.malformedHint([8], nextLine: 9)
        #expect(one.hasPrefix("Row 8 has a different number of fields than the header"))
        #expect(one.hasSuffix("Click: line 9 in the editor"))
        #expect(TableSize.malformedHint([8, 15, 23], nextLine: 16).hasPrefix("Rows 8, 15 and 23 have"))
        let many = TableSize.malformedHint(Array(1...2_000), nextLine: 2)
        #expect(many.hasPrefix("Rows 1, 2, 3, 4, 5, 6, 7, 8, 9, 10 and 1,990 more have"))
    }
}
