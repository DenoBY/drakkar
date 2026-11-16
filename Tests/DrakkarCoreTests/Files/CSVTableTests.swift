import DrakkarCore
import Testing

struct CSVTableTests {
    /// The cells of every row, padded to the table's columns.
    private func cells(_ table: CSVTable) -> [[String]] {
        (0..<table.rowCount).map { row in (0..<table.columnCount).map { table.cell(row, $0) } }
    }

    @Test("The first record is the header, the rest are rows with the line each starts on")
    func headerAndRows() {
        let table = CSVTable("id,name\n1,Acme\n2,Globex\n", delimiter: .comma)
        #expect(table.header == ["id", "name"])
        #expect(cells(table) == [["1", "Acme"], ["2", "Globex"]])
        #expect(table.lines == [2, 3])
        #expect(table.columnCount == 2)
        #expect(table.malformedRows.isEmpty)
    }

    @Test("A quoted field holds delimiters, doubled quotes and line breaks; its row starts on its first line")
    func quotes() {
        let text = "id,name,note\n1,\"Smith, Jones & Co\",\"say \"\"hi\"\"\"\n2,\"two\nlines\",x\n3,last,y\n"
        let table = CSVTable(text, delimiter: .comma)
        #expect(
            cells(table) == [["1", "Smith, Jones & Co", "say \"hi\""], ["2", "two\nlines", "x"], ["3", "last", "y"]]
        )
        #expect(table.lines == [2, 3, 5])
        #expect(table.malformedRows.isEmpty)
    }

    @Test("A byte-order mark is skipped and CRLF ends a record, also inside quotes")
    func bomAndCRLF() {
        let table = CSVTable("\u{FEFF}a,b\r\n1,\"x\r\ny\"\r\n2,z\r\n", delimiter: .comma)
        #expect(table.header == ["a", "b"])
        #expect(cells(table) == [["1", "x\ny"], ["2", "z"]])
    }

    @Test("Blank lines are no rows, and the last record needs no line break")
    func blankLines() {
        let table = CSVTable("a;b\n\n1;2\n\n3;4", delimiter: .semicolon)
        #expect(cells(table) == [["1", "2"], ["3", "4"]])
        #expect(table.lines == [3, 5])
    }

    @Test("Each delimiter splits only its own character", arguments: CSVDelimiter.allCases)
    func delimiters(delimiter: CSVDelimiter) {
        let line = ["a", "b,c", "d;e", "f\tg", "h|i"]
        let table = CSVTable("x\n" + line.joined(separator: delimiter.character) + "\n", delimiter: delimiter)
        let expected = line.joined(separator: delimiter.character).components(separatedBy: delimiter.character)
        #expect(cells(table).first == expected)
    }

    @Test("Rows short of the header read empty cells; longer rows add columns labelled by number; both are malformed")
    func malformed() {
        let table = CSVTable("a,b,c\n1,2,3\n4,5\n6,7,8,9\n", delimiter: .comma)
        #expect(table.columnCount == 4)
        #expect(table.malformedRows == [1, 2])
        #expect(cells(table) == [["1", "2", "3", ""], ["4", "5", "", ""], ["6", "7", "8", "9"]])
        #expect(table.fieldCount(ofRow: 1) == 2)
        #expect(table.label(ofColumn: 0) == "a")
        #expect(table.label(ofColumn: 3) == "#4")
    }

    @Test("An empty text has no header and no rows")
    func empty() {
        for text in ["", "\n\n", "\u{FEFF}"] {
            let table = CSVTable(text, delimiter: .comma)
            #expect(table.isEmpty)
            #expect(table.rowCount == 0)
        }
    }

    @Test("A column is numeric when every cell but the empty ones is a number")
    func numericColumns() {
        let table = CSVTable("n,m,t,e\n1,-2.5,a,\n10,,b,\n007,3,1,\n", delimiter: .comma)
        #expect(table.numericColumns == [true, true, false, false])
        #expect(CSVNumber.value(of: "-12.50") == -12.5)
        for text in ["1.", ".5", "1e3", "1,000", "-", "1.2.3", " 1"] { #expect(CSVNumber.value(of: text) == nil) }
    }

    @Test("A row copies as a line of the file: the header's fields, quoted where they need it")
    func lineOfRow() {
        let table = CSVTable("a,b,c\n\"x, y\",\"q\"\"t\",z,extra\n", delimiter: .comma)
        #expect(table.line(ofRow: 0) == "\"x, y\",\"q\"\"t\",z")
        let tabs = CSVTable("a\tb\n1\t\n", delimiter: .tab)
        #expect(tabs.line(ofRow: 0) == "1\t")
    }

    @Test("Widths count the widest of the label with room for the arrow and the cells")
    func widths() {
        let table = CSVTable("id,customer\n1,Northwind\n", delimiter: .comma)
        #expect(table.widestCharacters == [4, 10])
    }

    // MARK: - Delimiter

    @Test(
        "The delimiter is the one most records hold as often as the first",
        arguments: [
            ("a,b,c\n1,2,3\n", CSVDelimiter.comma),
            ("a;b;c\n1;2,5;3\n4;5;6\n", .semicolon),
            ("a\tb\n1\t2\n", .tab),
            ("a|b\n1|2\n", .pipe),
            ("name;note\n\"Smith, Jones\";x\n\"a,b,c\";y\n", .semicolon),
            ("a;b\n\"two\nlines, here\";x\n", .semicolon),
        ]
    )
    func detect(text: String, delimiter: CSVDelimiter) {
        #expect(CSVDelimiter.detect(in: text, path: "data.csv") == delimiter)
    }

    @Test("Without a delimiter in the text the extension decides")
    func detectFallsBack() {
        #expect(CSVDelimiter.detect(in: "", path: "data.tsv") == .tab)
        #expect(CSVDelimiter.detect(in: "single column\nvalue\n", path: "data.csv") == .comma)
        #expect(CSVDelimiter.detect(in: "only\n", path: "DATA.TSV") == .tab)
    }

    @Test("Only the first twenty records count")
    func detectReadsTwentyRecords() {
        let text = "a;b\n" + String(repeating: "1;2\n", count: 19) + String(repeating: "1,2,3,4\n", count: 50)
        #expect(CSVDelimiter.detect(in: text, path: "x.csv") == .semicolon)
    }

    // MARK: - Sort

    @Test("A header click sorts up, then down, then back to the file's order")
    func sortCycle() {
        let up = CSVSort.next(after: nil, column: 2)
        #expect(up == CSVSort(column: 2, direction: .ascending))
        let down = CSVSort.next(after: up, column: 2)
        #expect(down == CSVSort(column: 2, direction: .descending))
        #expect(CSVSort.next(after: down, column: 2) == nil)
        #expect(CSVSort.next(after: down, column: 0) == CSVSort(column: 0, direction: .ascending))
    }

    @Test("Numbers sort as numbers, empty cells last both ways, equal ones in file order")
    func sortNumbers() {
        let withEmpty = CSVTable("n,x\n10,a\n,b\n9,c\n-1,d\n9,e\n100,f\n", delimiter: .comma)
        #expect(withEmpty.numericColumns == [true, false])
        let all = Array(0..<withEmpty.rowCount)
        #expect(withEmpty.sorted(all, by: CSVSort(column: 0, direction: .ascending)) == [3, 2, 4, 0, 5, 1])
        #expect(withEmpty.sorted(all, by: CSVSort(column: 0, direction: .descending)) == [5, 0, 2, 4, 3, 1])
    }

    @Test("Text sorts without case or accents, with the numbers in it as numbers")
    func sortText() {
        let table = CSVTable("t\nitem10\nItem2\nécho\n\nzeta\nitem2\nalpha\n", delimiter: .comma)
        let all = Array(0..<table.rowCount)
        let sorted = table.sorted(all, by: CSVSort(column: 0, direction: .ascending)).map { table.cell($0, 0) }
        #expect(sorted == ["alpha", "écho", "Item2", "item2", "item10", "zeta"])
        let down = table.sorted(all, by: CSVSort(column: 0, direction: .descending)).map { table.cell($0, 0) }
        #expect(down == ["zeta", "item10", "Item2", "item2", "écho", "alpha"])
    }

    @Test("Empty text cells go last whichever way")
    func sortEmptyText() {
        let table = CSVTable("a,b\n,1\nx,2\n,3\nb,4\n", delimiter: .comma)
        let all = Array(0..<table.rowCount)
        #expect(table.sorted(all, by: CSVSort(column: 0, direction: .ascending)) == [3, 1, 0, 2])
        #expect(table.sorted(all, by: CSVSort(column: 0, direction: .descending)) == [1, 3, 0, 2])
    }

    @Test("Leading zeros do not change a number inside text")
    func naturalOrderZeros() {
        #expect(CSVTable.naturalOrder(Array("a007".utf8), Array("a7".utf8)) == 0)
        #expect(CSVTable.naturalOrder(Array("a8".utf8), Array("a10".utf8)) < 0)
        #expect(CSVTable.naturalOrder(Array("b".utf8), Array("a99".utf8)) > 0)
    }

    // MARK: - Filter

    @Test("The filter keeps the rows with a cell that holds the text, without case, in file order")
    func filter() throws {
        let table = CSVTable("id,name,country\n1,Acme,US\n2,Hooli,DE\n3,Delta,UK\n4,x,de\n", delimiter: .comma)
        let search = CSVSearch(table)
        #expect(search.rows(matching: try #require(CSVSearch.query("  DE "))) == [1, 2, 3])
        #expect(search.rows(matching: "acme") == [0])
        #expect(search.rows(matching: "nothing").isEmpty)
        #expect(CSVSearch.query("   ") == nil)
    }

    @Test("A match does not run from one cell into the next")
    func filterStaysInCells() {
        let table = CSVTable("a,b\nab,cd\n", delimiter: .comma)
        #expect(CSVSearch(table).rows(matching: "bc").isEmpty)
        #expect(CSVSearch(table).rows(matching: "cd") == [0])
    }
}
