import Foundation
import Testing

@testable import DrakkarCore

struct WorkbookTests {
    private static let fixtures = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "Fixtures")

    private func fixture(_ name: String) throws -> Workbook {
        try Workbook(data: try Data(contentsOf: Self.fixtures.appending(path: name)))
    }

    private func texts(_ sheet: Worksheet) -> [[String]] {
        (0..<sheet.rowCount).map { sheet.row($0).map(\.text) }
    }

    private func failure(_ data: Data, limits: Workbook.Limits = .standard) -> WorkbookError? {
        do {
            _ = try Workbook(data: data, limits: limits)
            return nil
        } catch {
            return error
        }
    }

    // MARK: - Fixtures

    @Test("openpyxl: inline and rich strings, formats, a formula without its value, merged cells, hidden sheet")
    func openpyxl() throws {
        let book = try fixture("openpyxl.xlsx")
        #expect(book.sheets.map(\.name) == ["Summary", "Secret", "Data", "Notes"])
        #expect(book.sheets.map(\.isVisible) == [true, false, true, true])
        #expect(book.worksheets.map(\.name) == ["Summary", "Data", "Notes"])
        #expect(book.activeWorksheet == 1)
        let summary = book.worksheets[0]
        #expect(summary.rowCount == 6)
        #expect(summary.columnCount == 5)
        #expect(
            texts(summary) == [
                ["department", "budget", "spent", "used", "date"],
                ["Engineering", "420,000", "$312,450.50", "", "2026-01-15"],
                ["Marketing", "180,000", "$151,200.00", "", "2026-01-15 14:30"],
                ["Bold and plain", "", "", "", ""],
                ["Merged", "", "", "", ""],
                ["", "25%", "€ 1,234.50", "-1,235 ₽", "TRUE"],
            ]
        )
        #expect(summary.cell(row: 1, column: 3) == .empty)
        #expect(summary.cell(row: 1, column: 1).sortKey == 420_000)
        #expect(summary.cell(row: 1, column: 1).isNumber)
        let date = summary.cell(row: 1, column: 4)
        #expect(date.kind == .date)
        #expect(date.sortKey == 46037)
        #expect(!date.isNumber)
        #expect(summary.cell(row: 5, column: 4).kind == .bool)
        #expect(book.worksheets[1].cell(row: 1, column: 1).text == "09:12:05")
        #expect(book.worksheets[2].isEmpty)
        #expect(book.worksheets[2].row(0).isEmpty)
    }

    @Test("xlsxwriter: shared and rich strings, cached formulas, an error, a chart sheet and a hidden sheet")
    func xlsxwriter() throws {
        let book = try fixture("xlsxwriter.xlsx")
        #expect(book.sheets.map(\.kind) == [.worksheet, .chartsheet, .worksheet, .worksheet])
        #expect(book.worksheets.map(\.name) == ["Q1", "Q2"])
        #expect(book.activeWorksheet == 1)
        let first = book.worksheets[0]
        #expect(
            texts(first) == [
                ["account", "amount", "share", "day", "ok", "ratio"],
                ["Cloud", "1,500", "60.0%", "2026-03-02", "TRUE", "#DIV/0!"],
                ["Office", "1,000", "40.0%", "2026-03-02 08:05:09", "FALSE", ""],
                ["Total sum", "2,500", "", "", "", ""],
                ["Merged across", "", "", "", "", ""],
            ]
        )
        let share = first.cell(row: 1, column: 2)
        #expect(share.formula == "=B2/B4")
        #expect(share.sortKey == 0.6)
        let error = first.cell(row: 1, column: 5)
        #expect(error.kind == .error)
        #expect(error.formula == "=B2/0")
        #expect(error.sortKey == nil)
        #expect(first.cell(row: 3, column: 1).formula == "=SUM(B2:B3)")
        #expect(first.cell(row: 1, column: 0).formula == nil)
        let second = book.worksheets[1]
        #expect(second.rowCount == 6)
        #expect(second.columnCount == 4)
        #expect(second.cell(row: 5, column: 3).text == "far")
    }

    @Test("The 1904 date system, with strings written inline")
    func date1904() throws {
        let book = try fixture("xlsxwriter-1904.xlsx")
        #expect(book.date1904)
        #expect(
            texts(book.worksheets[0]) == [["label", "when"], ["start", "2026-01-15"], ["serial 0", "1904-01-01"]]
        )
    }

    @Test("A workbook repacked with ZIP64 records reads the same")
    func zip64() throws {
        let packed = try fixture("zip64.xlsx")
        let plain = try fixture("xlsxwriter.xlsx")
        #expect(texts(packed.worksheets[0]) == texts(plain.worksheets[0]))
        #expect(packed.worksheets.map(\.name) == plain.worksheets.map(\.name))
    }

    @Test("A workbook locked with a password is locked; an old .xls under the name is no spreadsheet")
    func compoundFiles() throws {
        #expect(throws: WorkbookError.locked) { try fixture("locked.xlsx") }
        let legacy = try Data(contentsOf: Self.fixtures.appending(path: "legacy-xls.xlsx"))
        let error = try #require(failure(legacy))
        #expect(error == .unreadable("The file is an OLE document, such as an old .xls workbook, not an .xlsx one"))
        #expect(error.sentence(name: "legacy.xlsx") == "legacy.xlsx can't be shown as a spreadsheet")
        #expect(WorkbookError.locked.sentence(name: "s.xlsx") == "s.xlsx is locked with a password")
        #expect(WorkbookError.locked.detail == nil)
    }

    @Test("The directory of a compound file tells a locked package by its stream names")
    func compoundDirectory() {
        #expect(failure(Self.compoundFile(streams: ["EncryptionInfo", "EncryptedPackage"])) == .locked)
        #expect(failure(Self.compoundFile(streams: ["EncryptedPackage"])) == .locked)
        let workbook = failure(Self.compoundFile(streams: ["Workbook", "SummaryInformation"]))
        #expect(workbook?.detail == "The file is an OLE document, such as an old .xls workbook, not an .xlsx one")
        #expect(failure(Self.compoundFile(streams: ["Workbook"]).prefix(600))?.detail?.contains("OLE") == true)
    }

    // MARK: - Built packages

    @Test("Shared strings join rich text runs and leave out phonetic guides; escapes are decoded")
    func sharedStrings() throws {
        var book = Self.book()
        book.add(
            "xl/sharedStrings.xml",
            """
            <sst xmlns="\(Self.main)"><si><t>plain</t></si>\
            <si><r><rPr><b/></rPr><t>bold</t></r><r><t xml:space="preserve"> rest</t></r></si>\
            <si><t>漢字</t><rPh sb="0" eb="2"><t>かんじ</t></rPh></si>\
            <si><t>a_x000D_b</t></si></sst>
            """
        )
        book.sheet(
            """
            <row r="1"><c r="A1" t="s"><v>0</v></c><c r="B1" t="s"><v>1</v></c>\
            <c r="C1" t="s"><v>2</v></c><c r="D1" t="s"><v>3</v></c><c r="E1" t="s"><v>9</v></c></row>
            """
        )
        let sheet = try Workbook(data: book.build()).worksheets[0]
        #expect(sheet.row(0).map(\.text) == ["plain", "bold rest", "漢字", "a\rb"])
        #expect(sheet.columnCount == 4)
    }

    @Test("Cell types: inline rich text, a formula's string, booleans, ISO dates, an error, a number as text")
    func cellTypes() throws {
        var book = Self.book()
        book.sheet(
            """
            <row r="1"><c r="A1" t="inlineStr"><is><r><t>in</t></r><r><t>line</t></r></is></c>\
            <c r="B1" t="str"><f>A1&amp;"!"</f><v>inline!</v></c><c r="C1" t="b"><v>0</v></c>\
            <c r="D1" t="d"><v>2026-01-15T14:30:00</v></c><c r="E1" t="d"><v>2026-01-15</v></c>\
            <c r="F1" t="e"><v>#N/A</v></c><c r="G1"><v>  </v></c><c r="H1" t="n"><v>12.5</v></c></row>
            """
        )
        let row = try Workbook(data: book.build()).worksheets[0].row(0)
        #expect(
            row.map(\.text) == ["inline", "inline!", "FALSE", "2026-01-15 14:30:00", "2026-01-15", "#N/A", "", "12.5"]
        )
        #expect(row[1].formula == "=A1&\"!\"")
        #expect(row[2].sortKey == 0)
        #expect(row[3].kind == .date)
        #expect(row[3].sortKey == 46037 + 14.5 / 24)
        #expect(row[5].kind == .error)
        #expect(row[7].sortKey == 12.5)
    }

    @Test("A formula keeps its saved value; without one the cell is empty; a shared formula moves with its cell")
    func formulas() throws {
        var book = Self.book()
        book.sheet(
            """
            <row r="1"><c r="A1"><v>2</v></c><c r="B1"><f>A1*2</f><v>4</v></c><c r="C1"><f>A1*3</f></c></row>\
            <row r="2"><c r="A2"><v>3</v></c><c r="B2"><f t="shared" ref="B2:B3" si="0">A2+$A$1+SUM(A$1:A2)</f>\
            <v>8</v></c></row>\
            <row r="3"><c r="A3"><v>4</v></c><c r="B3"><f t="shared" si="0"/><v>13</v></c></row>
            """
        )
        let sheet = try Workbook(data: book.build()).worksheets[0]
        #expect(sheet.cell(row: 0, column: 1).text == "4")
        #expect(sheet.cell(row: 0, column: 1).formula == "=A1*2")
        #expect(sheet.cell(row: 0, column: 2) == .empty)
        #expect(sheet.columnCount == 2)
        #expect(sheet.cell(row: 1, column: 1).formula == "=A2+$A$1+SUM(A$1:A2)")
        #expect(sheet.cell(row: 2, column: 1).formula == "=A3+$A$1+SUM(A$1:A3)")
        #expect(
            FormulaShift.shift("LOG10(A1)&'My Sheet'!B2&\"C3\"", rows: 1, columns: 1)
                == "LOG10(B2)&'My Sheet'!C3&\"C3\""
        )
        #expect(FormulaShift.shift("A1", rows: -1, columns: 0) == "#REF!")
    }

    @Test("Shifting a formula leaves a long function name and a long number as they are")
    func shiftLongWords() {
        #expect(FormulaShift.shift("CUBEMEMBERPROPERTY(A1)", rows: 1, columns: 0) == "CUBEMEMBERPROPERTY(A2)")
        #expect(FormulaShift.shift("A12345678901234567890+B1", rows: 1, columns: 0) == "A12345678901234567890+B2")
    }

    @Test("The sheet spans A1 to its last value; merged and empty styled cells add nothing")
    func extent() throws {
        var book = Self.book()
        book.sheet(
            """
            <row r="2"><c r="B2" t="inlineStr"><is><t>merged</t></is></c><c r="C2" s="1"/></row>\
            <row r="4"><c r="C4"><v>1</v></c><c r="F4" s="1"/></row><row r="900"><c r="Z900" s="1"/></row>
            """,
            after: "<mergeCells count=\"1\"><mergeCell ref=\"B2:C3\"/></mergeCells>"
        )
        let sheet = try Workbook(data: book.build()).worksheets[0]
        #expect(sheet.rowCount == 4)
        #expect(sheet.columnCount == 3)
        #expect(sheet.cell(row: 1, column: 1).text == "merged")
        #expect(sheet.cell(row: 1, column: 2) == .empty)
        #expect(sheet.cell(row: 0, column: 0) == .empty)
        #expect(sheet.cell(row: 3, column: 2).text == "1")
    }

    @Test("Cells without references follow the one before; cells out of order are put in order")
    func order() throws {
        var book = Self.book()
        book.sheet(
            """
            <row r="3"><c r="B3"><v>2</v></c><c r="A3"><v>1</v></c></row>\
            <row r="1"><c><v>10</v></c><c><v>11</v></c></row><row><c r="B2"><v>5</v></c><c r="B2"><v>6</v></c></row>
            """
        )
        let sheet = try Workbook(data: book.build()).worksheets[0]
        #expect(texts(sheet) == [["10", "11"], ["", "6"], ["1", "2"]])
    }

    @Test("Hidden sheets and chart sheets are left out; an open tab among them falls back to the first shown")
    func activeSheet() throws {
        for (tab, expected) in [(0, 0), (1, 0), (2, 1), (3, 0), (9, 0)] {
            var book = Self.book(
                sheets: [
                    SheetSpec("One"), SheetSpec("Hidden", state: "hidden"), SheetSpec("Two"),
                    SheetSpec("Chart", kind: "chartsheet"),
                ],
                activeTab: tab
            )
            book.add("xl/worksheets/sheet3.xml", Self.sheetXML("<row r=\"1\"><c r=\"A1\"><v>2</v></c></row>"))
            book.add("xl/chartsheets/sheet4.xml", "<chartsheet xmlns=\"\(Self.main)\"/>")
            book.sheet("<row r=\"1\"><c r=\"A1\"><v>1</v></c></row>")
            let workbook = try Workbook(data: book.build())
            #expect(workbook.worksheets.map(\.name) == ["One", "Two"])
            #expect(workbook.activeWorksheet == expected, "activeTab \(tab)")
        }
    }

    @Test("Targets resolve from the workbook's folder or, with a leading slash, from the root; prefixes are dropped")
    func targetsAndPrefixes() throws {
        var book = ZipBuilder()
        book.add("[Content_Types].xml", "<Types/>")
        book.add(
            "_rels/.rels",
            Self.relationships([Target("rId1", "officeDocument", "/book/main.xml")])
        )
        book.add(
            "book/main.xml",
            """
            <x:workbook xmlns:x="\(Self.main)" xmlns:rel="\(Self.relationshipsNamespace)"><x:sheets>\
            <x:sheet name="Abs" sheetId="1" rel:id="a"/><x:sheet name="Rel" sheetId="2" rel:id="b"/></x:sheets></x:workbook>
            """
        )
        book.add(
            "book/_rels/main.xml.rels",
            Self.relationships([
                Target("a", "worksheet", "/sheets/one.xml"), Target("b", "worksheet", "../sheets/two.xml"),
            ])
        )
        book.add(
            "sheets/one.xml",
            "<x:worksheet xmlns:x=\"\(Self.main)\"><x:sheetData><x:row><x:c r=\"A1\"><x:v>1</x:v></x:c></x:row></x:sheetData></x:worksheet>"
        )
        book.add("sheets/two.xml", Self.sheetXML("<row><c r=\"A1\"><v>2</v></c></row>"))
        let workbook = try Workbook(data: book.build())
        #expect(workbook.worksheets.map { $0.cell(row: 0, column: 0).text } == ["1", "2"])
    }

    @Test("A ZIP64 offset near the largest integer makes the workbook unreadable")
    func zip64OffsetPastEnd() {
        var builder = ZipBuilder()
        builder.zip64 = true
        builder.add("[Content_Types].xml", "<Types/>")
        var archive = builder.build()
        // The offset is the last value of the part's extra field, before the ZIP64 end record and its locator.
        let field = archive.count - 22 - 20 - 56 - 8
        var offset = UInt64(Int.max - 4).littleEndian
        withUnsafeBytes(of: &offset) { archive.replaceSubrange(field..<(field + 8), with: $0) }
        let reason = "The ZIP archive is damaged: the local header of [Content_Types].xml is missing"
        #expect(failure(archive) == .unreadable(reason))
    }

    @Test("Workbooks packed with data descriptors and ZIP64 records read")
    func packing() throws {
        var book = Self.book(descriptor: true)
        book.zip64 = true
        book.sheet("<row r=\"1\"><c r=\"A1\"><v>7</v></c></row>")
        #expect(try Workbook(data: book.build()).worksheets[0].cell(row: 0, column: 0).text == "7")
    }

    @Test("What is missing or broken is named in the reason")
    func reasons() throws {
        var noBook = ZipBuilder()
        noBook.add("[Content_Types].xml", "<Types/>")
        #expect(failure(noBook.build())?.detail == "The ZIP archive is damaged: xl/workbook.xml is missing")

        var plainZip = ZipBuilder()
        plainZip.add("notes.txt", "hello")
        #expect(failure(plainZip.build())?.detail == "The file is a ZIP archive, not an Excel workbook")

        #expect(failure(Data("id,name\n1,a\n".utf8))?.detail == "The file is not a ZIP archive")

        var badXML = Self.book()
        badXML.sheet("<row r=\"1\"><c r=\"A1\"><v>1</c></row>")
        #expect(failure(badXML.build())?.detail?.hasPrefix("xl/worksheets/sheet1.xml is not valid XML (line ") == true)

        var cut = Self.book()
        cut.add("xl/worksheets/sheet1.xml", Self.sheetXML(String(repeating: "<row/>", count: 2000)), cut: 30)
        #expect(failure(cut.build())?.detail == "The ZIP archive is damaged: xl/worksheets/sheet1.xml is cut short")

        var noPart = Self.book()
        noPart.add("xl/styles.xml", "<styleSheet xmlns=\"\(Self.main)\"/>")
        #expect(failure(noPart.build())?.detail == "The ZIP archive is damaged: xl/worksheets/sheet1.xml is missing")

        var outside = Self.book()
        outside.sheet("<row r=\"1\"><c r=\"XFE1\"><v>1</v></c></row>")
        #expect(failure(outside.build())?.detail == "xl/worksheets/sheet1.xml has a cell outside the sheet: XFE1")

        var chartsOnly = Self.book(sheets: [SheetSpec("Chart", kind: "chartsheet")])
        chartsOnly.add("xl/chartsheets/sheet1.xml", "<chartsheet xmlns=\"\(Self.main)\"/>")
        #expect(failure(chartsOnly.build())?.detail == "The workbook has no visible worksheets")
    }

    @Test("Past the unpacked size or the number of cells the workbook is too large")
    func limits() throws {
        var book = Self.book()
        let rows = (1...300).map {
            "<row r=\"\($0)\"><c r=\"A\($0)\"><v>\($0)</v></c><c r=\"B\($0)\"><v>1</v></c></row>"
        }
        book.sheet(rows.joined())
        let data = book.build()
        #expect(try Workbook(data: data).worksheets[0].rowCount == 300)

        let unpacked = failure(data, limits: Workbook.Limits(unpackedBytes: 4096, cells: 1000))
        #expect(unpacked == .tooLarge(reason: "It unpacks to more than 0 MB"))
        #expect(unpacked?.sentence(name: "big.xlsx") == "big.xlsx is too large to show")
        let cells = failure(data, limits: Workbook.Limits(unpackedBytes: 1 << 20, cells: 500))
        #expect(cells == .tooLarge(reason: "The sheets have more than 500 cells"))

        var wide = Self.book()
        wide.sheet("<row r=\"1\"><c r=\"A1\"><v>1</v></c></row><row r=\"40\"><c r=\"Z40\"><v>1</v></c></row>")
        let area = failure(wide.build(), limits: Workbook.Limits(unpackedBytes: 1 << 20, cells: 1000))
        #expect(area == .tooLarge(reason: "“Sheet1” has more than 1,000 cells"))
    }

    @Test("A sheet of 200,000 rows reads")
    func largeSheet() throws {
        var book = Self.book()
        var rows = ""
        rows.reserveCapacity(200_000 * 120)
        for row in 1...200_000 {
            rows +=
                "<row r=\"\(row)\"><c r=\"A\(row)\"><v>\(row)</v></c><c r=\"B\(row)\" t=\"inlineStr\"><is><t>event \(row)</t>"
            rows += "</is></c><c r=\"C\(row)\" s=\"1\"><v>46037.5</v></c><c r=\"D\(row)\" t=\"b\"><v>1</v></c></row>"
        }
        book.add(
            "xl/styles.xml",
            "<styleSheet xmlns=\"\(Self.main)\"><cellXfs><xf numFmtId=\"0\"/><xf numFmtId=\"22\"/></cellXfs></styleSheet>"
        )
        book.sheet(rows)
        let sheet = try Workbook(data: book.build()).worksheets[0]
        #expect(sheet.rowCount == 200_000)
        #expect(sheet.row(199_999).map(\.text) == ["200000", "event 200000", "2026-01-15 12:00", "TRUE"])
    }
}

// MARK: - Building packages

extension WorkbookTests {
    static let main = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
    static let relationshipsNamespace = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"

    struct SheetSpec {
        var name: String
        var state: String?
        var kind: String

        init(_ name: String, state: String? = nil, kind: String = "worksheet") {
            self.name = name
            self.state = state
            self.kind = kind
        }
    }

    /// A relationship: its id, the last part of its type, and its target.
    struct Target {
        var id: String
        var type: String
        var target: String

        init(_ id: String, _ type: String, _ target: String) {
            self.id = id
            self.type = type
            self.target = target
        }
    }

    /// A package with a workbook and its relationships; each sheet is `xl/<kind>s/sheet<n>.xml`.
    static func book(
        sheets: [SheetSpec] = [SheetSpec("Sheet1")],
        activeTab: Int = 0,
        descriptor: Bool = false
    ) -> ZipBuilder {
        var builder = ZipBuilder()
        builder.add("[Content_Types].xml", "<Types/>", descriptor: descriptor)
        builder.add(
            "_rels/.rels",
            relationships([Target("rId1", "officeDocument", "xl/workbook.xml")]),
            descriptor: descriptor
        )
        let entries = sheets.enumerated().map { index, sheet in
            let state = sheet.state.map { " state=\"\($0)\"" } ?? ""
            return "<sheet name=\"\(sheet.name)\" sheetId=\"\(index + 1)\"\(state) r:id=\"rId\(index + 1)\"/>"
        }
        builder.add(
            "xl/workbook.xml",
            """
            <workbook xmlns="\(main)" xmlns:r="\(relationshipsNamespace)"><bookViews>\
            <workbookView activeTab="\(activeTab)"/></bookViews><sheets>\(entries.joined())</sheets></workbook>
            """,
            descriptor: descriptor
        )
        var targets = sheets.enumerated().map { index, sheet in
            Target("rId\(index + 1)", sheet.kind, "\(sheet.kind)s/sheet\(index + 1).xml")
        }
        targets.append(Target("rIdS", "styles", "styles.xml"))
        targets.append(Target("rIdT", "sharedStrings", "sharedStrings.xml"))
        builder.add("xl/_rels/workbook.xml.rels", relationships(targets), descriptor: descriptor)
        return builder
    }

    static func relationships(_ targets: [Target]) -> String {
        let items = targets.map {
            "<Relationship Id=\"\($0.id)\" Type=\"\(relationshipsNamespace)/\($0.type)\" Target=\"\($0.target)\"/>"
        }
        return "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">"
            + items.joined() + "</Relationships>"
    }

    static func sheetXML(_ rows: String, after: String = "") -> String {
        "<worksheet xmlns=\"\(main)\"><sheetData>\(rows)</sheetData>\(after)</worksheet>"
    }

    /// A compound file with one directory sector: the root and the named streams.
    static func compoundFile(streams: [String]) -> Data {
        var header = Data(CompoundFile.signature)
        header.append(Data(count: 16))
        header.append(le: UInt16(0x3E))
        header.append(le: UInt16(3))
        header.append(le: UInt16(0xFFFE))
        header.append(le: UInt16(9))
        header.append(le: UInt16(6))
        header.append(Data(count: 10))
        header.append(le: UInt32(1))
        header.append(le: UInt32(1))
        header.append(le: UInt32(0))
        header.append(le: UInt32(4096))
        header.append(le: UInt32(0xFFFF_FFFE))
        header.append(le: UInt32(0))
        header.append(le: UInt32(0xFFFF_FFFE))
        header.append(le: UInt32(0))
        header.append(le: UInt32(0))
        for _ in 1..<109 { header.append(le: UInt32(0xFFFF_FFFF)) }
        var fat = Data()
        fat.append(le: UInt32(0xFFFF_FFFD))
        fat.append(le: UInt32(0xFFFF_FFFE))
        for _ in 2..<128 { fat.append(le: UInt32(0xFFFF_FFFF)) }
        var directory = Data()
        for (index, name) in (["Root Entry"] + streams).enumerated() {
            var entry = Data()
            for unit in name.utf16 { entry.append(le: unit) }
            entry.append(Data(count: 64 - entry.count))
            entry.append(le: UInt16((name.utf16.count + 1) * 2))
            entry.append(index == 0 ? 5 : 2)
            entry.append(Data(count: 128 - entry.count))
            directory.append(entry)
        }
        directory.append(Data(count: 512 - directory.count))
        return header + fat + directory
    }
}

extension ZipBuilder {
    /// Adds the first sheet's part.
    mutating func sheet(_ rows: String, after: String = "") {
        add("xl/worksheets/sheet1.xml", WorkbookTests.sheetXML(rows, after: after))
    }
}
