#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarServices
import DrakkarState
import DrakkarUI
import Foundation

/// An Excel workbook shown as a table: it opens on the sheet saved active, with its visible sheets on the strip under
/// the table and the hidden one left out; each sheet keeps its own filter; ⌘F filters the rows and counts them in the
/// bar; a `#,##0` column sorts by its numbers; a row copies as its cells joined by tabs; an empty sheet says so and
/// keeps the strip; a broken file says why; a sheet of 200,000 rows opens and scrolls.
enum FilesSpreadsheetScenario {
    static let sales = "sales.xlsx"
    static let broken = "broken.xlsx"
    static let big = "big.xlsx"
    static let bigRows = 200_000
    /// Not a ZIP archive, and over a kilobyte, so the bar says kB.
    static let brokenBytes = Data(String(repeating: "not a workbook ", count: 80).utf8)

    /// The sheets of `sales.xlsx` in the workbook's order; `Secret` is hidden and `Notes` has no cells.
    static let sheets = ["Orders", "Secret", "Regions", "Notes"]
    /// The sheets on the strip.
    static let visibleSheets = ["Orders", "Regions", "Notes"]
    /// The sheet saved active, `Regions`, by its index among all the sheets.
    static let activeTab = 2

    /// An order: its row of the Orders sheet, the day ordered aside.
    struct Order {
        var id: Int
        var customer: String
        var country: String
        /// Shown as `#,##0`.
        var amount: Int

        init(_ id: Int, _ customer: String, _ country: String, _ amount: Int) {
            self.id = id
            self.customer = customer
            self.country = country
            self.amount = amount
        }
    }

    /// Orders: id, customer, country, amount in `#,##0`, the day ordered.
    static let orders: [Order] = [
        Order(1001, "Acme Corp", "US", 149),
        Order(1002, "Smith & Jones", "UK", 2400),
        Order(1003, "Northwind", "DE", 89),
        Order(1004, "Globex", "FR", 310),
        Order(1005, "Initech", "US", 1200),
        Order(1006, "Umbrella", "NL", 57),
        Order(1007, "Stark Industries", "US", 9800),
        Order(1008, "Wayne Enterprises", "US", 450),
        Order(1009, "Hooli", "DE", 75),
        Order(1010, "Gringotts", "UK", 15000),
    ]
    static let ordersHeader = ["id", "customer", "country", "amount", "ordered"]
    /// The serial number of 2026-10-01, the day of the first order; each next order is a day later.
    static let firstDay = 46296
    static let regions: [(name: String, orders: Int)] = [("Americas", 4), ("Europe", 4), ("Britain", 2)]

    /// The texts of an order's cells as the table shows them.
    static func shownCells(of index: Int) -> [String] {
        let order = orders[index]
        let day = index + 1 < 10 ? "0\(index + 1)" : "\(index + 1)"
        let amount = order.amount.formatted(.number.locale(Locale(identifier: "en_US")))
        return ["\(order.id)", order.customer, order.country, amount, "2026-10-\(day)"]
    }

    static let scenario = Scenario(
        block: .files,
        covers: ScenarioPaths(
            "Sources/DrakkarCore/Files/ZipArchive.swift",
            "Sources/DrakkarCore/Files/Workbook.swift",
            "Sources/DrakkarCore/Files/WorkbookParts.swift",
            "Sources/DrakkarCore/Files/Worksheet.swift",
            "Sources/DrakkarCore/Files/WorksheetReader.swift",
            "Sources/DrakkarCore/Files/CellFormat.swift",
            "Sources/DrakkarCore/Files/ExcelDate.swift",
            "Sources/DrakkarCore/Files/CSVTable.swift",
            "Sources/DrakkarCore/Files/CSVTable+Order.swift",
            "Sources/DrakkarCore/Files/ViewerKind.swift",
            "Sources/DrakkarState/Files/FilesStore+Viewers.swift",
            "Sources/DrakkarState/Files/EditorDocument.swift",
            "Sources/DrakkarUI/Files/SpreadsheetViewer.swift",
            "Sources/DrakkarUI/Files/SheetStrip.swift",
            "Sources/DrakkarUI/Files/ViewerWords.swift",
            "Sources/DrakkarUI/Files/CSVTableView.swift",
            "Sources/DrakkarUI/Files/CSVGrid.swift",
            "Sources/DrakkarUI/Files/CSVRulers.swift",
            "Sources/DrakkarUI/Files/FilesStatusBar.swift",
            "Sources/DrakkarUI/Files/FilesStatusFit.swift",
            "Sources/DrakkarUI/Files/FilesWorkArea.swift",
        ),
        summary:
            "Excel as a table: the saved sheet first, a strip of visible sheets, a filter per sheet, ⌘F, a #,##0 "
            + "column sorted by number, a row copied by tabs, an empty sheet, a broken file, 200k rows"
    ) { s in
        var sizes: [String: Int] = [:]
        let repo = try await s.prepare("Make shop with \(sales), \(broken) and \(big)") {
            let repo = try await s.disk.makeGitRepository("shop")
            let folder = s.root.url.appending(path: "xlsx", directoryHint: .isDirectory)
            try await pack(salesParts(), as: repo.appending(path: sales), in: folder.appending(path: "sales"))
            try await pack(bigParts(), as: repo.appending(path: big), in: folder.appending(path: "big"))
            try brokenBytes.write(to: repo.appending(path: broken))
            for name in [sales, broken, big] {
                let size = try FileManager.default.attributesOfItem(atPath: repo.appending(path: name).path)[.size]
                sizes[name] = (size as? NSNumber)?.intValue
            }
            try await s.disk.commit("Add the workbooks", writing: [:], in: repo)
            return repo
        }
        let window = try await s.openProject(repo)
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("dev.drakkar.scenarios.xlsx"))
        let bytes = { (name: String) in UnreadableText.size(sizes[name] ?? 0) }

        try await s.step("Press ⇧⌘E (Files)") {
            try s.user.press("e", [.command, .shift], in: window)
        } expect: {
            _ = try s.ui.treeRow(sales, in: window)
        }

        try await open(sales, in: window, s: s) {
            try requireSheets(selected: "Regions", in: window, s: s)
            let table = try requireTable(in: window, s: s)
            try ScenarioCheckFailure.requireEqual(table.shownRows.count, regions.count, "rows shown")
            try FilesImageViewerScenario.requireStatus("3 rows × 2 cols · XLSX · \(bytes(sales))", in: window, s: s)
            let modes = s.ui.views(in: window).filter {
                $0.accessibilityRole() == .radioButton
                    && ["Editor", "Split", "Preview"].contains($0.accessibilityLabel())
            }
            try s.check(modes.isEmpty, "no Editor | Split | Preview", got: "\(modes.count) segments")
            try s.check(table.hasKeyboardForSheet, "the keyboard in the rows", got: s.ui.focus(in: window))
        }

        try await pickSheet("Orders", in: window, s: s) {
            let table = try requireTable(in: window, s: s)
            try ScenarioCheckFailure.requireEqual(table.shownRows.count, orders.count, "rows shown")
            try ScenarioCheckFailure.requireEqual(table.shownTable?.header, ordersHeader, "the header, row 1")
            try FilesImageViewerScenario.requireStatus("10 rows × 5 cols · XLSX · \(bytes(sales))", in: window, s: s)
            table.pasteboard = pasteboard
        }
        await s.shot("spreadsheet", of: window)

        try await filter(in: window, size: bytes(sales), s: s)
        try await sort(in: window, s: s)
        try await copy(in: window, pasteboard: pasteboard, s: s)

        try await pickSheet("Notes", in: window, s: s) {
            _ = try s.ui.label("Empty sheet", in: window)
            _ = try s.ui.label("“Notes” has no cells.", in: window)
            let table = try requireTable(in: window, s: s)
            try s.check(!UIProbe.isOnScreen(table.filterField), "the filter hidden", got: "shown")
            try FilesImageViewerScenario.requireStatus("0 rows · XLSX · \(bytes(sales))", in: window, s: s)
        }
        await s.shot("empty-sheet", of: window)

        let problem = brokenProblem()
        try await open(broken, in: window, s: s) {
            _ = try s.ui.label(problem.sentence(name: broken), in: window)
            _ = try s.ui.label(try s.found(problem.detail, "the reason"), in: window)
            try s.check(sheetStrip(in: window, s: s) == nil, "no strip of sheets", got: "one shown")
            try FilesImageViewerScenario.requireStatus("XLSX · \(bytes(broken))", in: window, s: s)
        }
        await s.shot("broken", of: window)

        try await large(in: window, size: bytes(big), s: s)
    }

    // MARK: - Steps

    /// ⌘F with `us` in Orders, a filter of its own that Regions does not take, then ×.
    private static func filter(in window: NSWindow, size: String, s: ScenarioContext) async throws {
        let holding = orders.indices.filter { shownCells(of: $0).joined(separator: "\t").lowercased().contains("us") }
        let filtered = "\(holding.count) of 10 rows × 5 cols · XLSX · \(size)"
        try await s.step("Press ⌘F") {
            try s.user.press("f", .command, in: window)
        } expect: {
            let table = try requireTable(in: window, s: s)
            let editor = table.filterField.currentEditor()
            try s.check(
                editor != nil && window.firstResponder === editor,
                "the filter focused",
                got: s.ui.focus(in: window)
            )
            try s.check(s.ui.views(in: window).first { $0 is FindBar } == nil, "no find bar", got: "one shown")
        }
        try await s.step("Type us") {
            s.user.type("us", in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(try requireTable(in: window, s: s).shownRows, holding, "rows")
            try FilesImageViewerScenario.requireStatus(filtered, in: window, s: s)
        }
        await s.shot("filter", of: window)
        try await pickSheet("Regions", in: window, s: s) {
            let table = try requireTable(in: window, s: s)
            try ScenarioCheckFailure.requireEqual(table.filterField.stringValue, "", "Regions' filter")
            try ScenarioCheckFailure.requireEqual(table.shownRows.count, regions.count, "rows shown")
            try FilesImageViewerScenario.requireStatus("3 rows × 2 cols · XLSX · \(size)", in: window, s: s)
        }
        try await pickSheet("Orders", in: window, s: s) {
            let table = try requireTable(in: window, s: s)
            try ScenarioCheckFailure.requireEqual(table.filterField.stringValue, "us", "Orders' filter")
            try ScenarioCheckFailure.requireEqual(table.shownRows, holding, "rows")
            try FilesImageViewerScenario.requireStatus(filtered, in: window, s: s)
        }
        try await s.step("Click × (Clear the filter)") {
            let clear = s.ui.views(in: window).first { $0.accessibilityLabel() == "Clear the filter" }
            try s.user.press(try s.found(clear, "the filter's ×"))
        } expect: {
            try ScenarioCheckFailure.requireEqual(try requireTable(in: window, s: s).shownRows.count, 10, "rows")
            try FilesImageViewerScenario.requireStatus("10 rows × 5 cols · XLSX · \(size)", in: window, s: s)
        }
    }

    /// The header of `amount`, shown as `#,##0`: up and down by the numbers, not by the text, where `1,200` would
    /// come before `149`.
    private static func sort(in window: NSWindow, s: ScenarioContext) async throws {
        let amount = 3
        let ascending = orders.indices.sorted { orders[$0].amount < orders[$1].amount }
        let directions = [
            (CSVSort.Direction.ascending, ascending),
            (.descending, Array(ascending.reversed())),
        ]
        for (direction, order) in directions {
            try await s.step("Click the amount header (\(direction))") {
                let table = try requireTable(in: window, s: s)
                try s.user.click(at: try s.found(table.headerPoint(ofColumn: amount), "the amount header"), in: window)
            } expect: {
                let table = try requireTable(in: window, s: s)
                try ScenarioCheckFailure.requireEqual(
                    table.shownSort,
                    CSVSort(column: amount, direction: direction),
                    "the sort"
                )
                try ScenarioCheckFailure.requireEqual(table.shownRows, order, "the rows by amount")
                try ScenarioCheckFailure.requireEqual(
                    table.shownTable?.numericColumns[amount],
                    true,
                    "amount a numeric column"
                )
            }
        }
        await s.shot("sorted", of: window)
    }

    /// The top row of the sort, Gringotts, by its number: row 11 in Excel, copied as its cells joined by tabs.
    private static func copy(in window: NSWindow, pasteboard: NSPasteboard, s: ScenarioContext) async throws {
        let top = orders.indices.max { orders[$0].amount < orders[$1].amount } ?? 0
        try await s.step("Click the number of the top row") {
            let table = try requireTable(in: window, s: s)
            try s.user.click(at: try s.found(table.numberPoint(position: 0), "the number"), in: window)
        } expect: {
            let table = try requireTable(in: window, s: s)
            try s.check(
                table.selectedCell?.row == top && table.selectedCell?.column == nil,
                "row \(top + 2) selected",
                got: "\(String(describing: table.selectedCell))"
            )
        }
        try await s.step("Press ⌘C") {
            try s.user.press("c", .command, in: window)
        } expect: {
            let line = shownCells(of: top).joined(separator: "\t")
            try ScenarioCheckFailure.requireEqual(pasteboard.string(forType: .string), line, "copied")
            _ = try s.notice("Copied row \(top + 2)", in: window)
        }
        await s.shot("row-copied", of: window)
    }

    /// 200,000 rows under the header: the size in the bar, and the wheel moves them.
    private static func large(in window: NSWindow, size: String, s: ScenarioContext) async throws {
        try await s.step("Click \(big) in the tree") {
            try s.user.press(try s.ui.treeRow(big, in: window))
        } expect: {
            _ = try s.ui.treeRow(big, in: window)
        }
        try await s.step("Press Return to go into \(big)", within: .seconds(60)) {
            s.user.type("\n", in: window)
        } expect: {
            let table = try requireTable(in: window, s: s)
            try ScenarioCheckFailure.requireEqual(table.shownRows.count, bigRows, "rows shown")
            try FilesImageViewerScenario.requireStatus("200,000 rows × 3 cols · XLSX · \(size)", in: window, s: s)
        }
        var before: CGFloat = 0
        try await s.step("Scroll the rows with the wheel") {
            let table = try requireTable(in: window, s: s)
            before = table.scrolledTo
            let point = try s.found(table.cellPoint(position: 2, column: 1), "a cell")
            try s.user.scroll(at: point, by: NSSize(width: 0, height: 2000), in: window)
        } expect: {
            let table = try requireTable(in: window, s: s)
            try s.check(table.scrolledTo > before, "the rows scrolled", got: "\(table.scrolledTo)")
        }
        await s.shot("large", of: window)
    }

    // MARK: - Probes

    /// Clicks the row of the file at `path` in the tree and presses Return, as the keyboard goes into the tab.
    private static func open(
        _ path: String,
        in window: NSWindow,
        s: ScenarioContext,
        expect: () async throws -> Void
    ) async throws {
        try await s.step("Click \(path) in the tree") {
            try s.user.press(try s.ui.treeRow(path, in: window))
        } expect: {
            _ = try s.ui.treeRow(path, in: window)
        }
        try await s.step("Press Return to go into \(path)", { s.user.type("\n", in: window) }, expect: expect)
    }

    /// Clicks the tab of the sheet `name` on the strip, then checks it is lit and `expect`.
    private static func pickSheet(
        _ name: String,
        in window: NSWindow,
        s: ScenarioContext,
        expect: @escaping () async throws -> Void
    ) async throws {
        try await s.step("Click the sheet \(name)") {
            try s.user.press(try sheetTab(name, in: window, s: s))
        } expect: {
            try requireSheets(selected: name, in: window, s: s)
            try await expect()
        }
    }

    /// The strip of sheets on screen; `nil` when none is.
    private static func sheetStrip(in window: NSWindow, s: ScenarioContext) -> NSView? {
        s.ui.views(in: window).first { $0.accessibilityRole() == .tabGroup && $0.accessibilityLabel() == "Sheets" }
    }

    /// The tabs of the strip, left to right.
    private static func sheetTabs(in window: NSWindow, s: ScenarioContext) throws(ScenarioCheckFailure) -> [NSView] {
        let strip = try s.found(sheetStrip(in: window, s: s), "the strip of sheets")
        return UIProbe.subtree(strip).filter { $0.accessibilityRole() == .radioButton }
            .sorted { $0.convert($0.bounds, to: nil).minX < $1.convert($1.bounds, to: nil).minX }
    }

    private static func sheetTab(_ name: String, in window: NSWindow, s: ScenarioContext) throws(ScenarioCheckFailure)
        -> NSView
    {
        try s.found(try sheetTabs(in: window, s: s).first { $0.accessibilityLabel() == name }, "the tab of \(name)")
    }

    /// Fails unless the strip shows the visible sheets, the hidden one left out, and lights only `selected`.
    private static func requireSheets(
        selected: String,
        in window: NSWindow,
        s: ScenarioContext
    ) throws(ScenarioCheckFailure) {
        let tabs = try sheetTabs(in: window, s: s)
        try ScenarioCheckFailure.requireEqual(tabs.compactMap { $0.accessibilityLabel() }, visibleSheets, "the sheets")
        let lit = tabs.filter { $0.accessibilityValue() as? Bool == true }.compactMap { $0.accessibilityLabel() }
        try ScenarioCheckFailure.requireEqual(lit, [selected], "the sheet lit")
    }

    /// The table on screen: the one of the sheet in front.
    private static func requireTable(in window: NSWindow, s: ScenarioContext) throws(ScenarioCheckFailure)
        -> CSVTableView
    {
        let tables = s.ui.views(in: window).compactMap { $0 as? CSVTableView }
        try s.check(tables.count <= 1, "one table on screen", got: "\(tables.count)")
        return try s.found(tables.first, "the table")
    }

    /// Why `broken.xlsx` does not read, as the reader says it.
    private static func brokenProblem() -> WorkbookError {
        do {
            _ = try Workbook(data: brokenBytes)
            return .unreadable("read as a workbook")
        } catch {
            return error
        }
    }

    // MARK: - Workbooks

    private static let main = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
    private static let relationships = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"

    /// The parts of `sales.xlsx` by their paths in the package.
    private static func salesParts() -> [String: Data] {
        var orderRows = [row(1, ordersHeader.map(text))]
        for (index, order) in orders.enumerated() {
            orderRows.append(
                row(
                    index + 2,
                    [
                        number("\(order.id)"), text(order.customer), text(order.country),
                        number("\(order.amount)", style: 1), number("\(firstDay + index)", style: 2),
                    ]
                )
            )
        }
        let regionRows =
            [row(1, [text("region"), text("orders")])]
            + regions.enumerated().map { index, region in
                row(index + 2, [text(region.name), number("\(region.orders)")])
            }
        let names = sheets.enumerated().map { index, name in
            let state = name == "Secret" ? " state=\"hidden\"" : ""
            return "<sheet name=\"\(name)\" sheetId=\"\(index + 1)\"\(state) r:id=\"rId\(index + 1)\"/>"
        }
        let workbook = """
            <workbook xmlns="\(main)" xmlns:r="\(relationships)"><bookViews>\
            <workbookView activeTab="\(activeTab)"/></bookViews><sheets>\(names.joined())</sheets></workbook>
            """
        // Styles: 0 General, 1 #,##0 (built in 3), 2 a date (built in 14).
        let styles = """
            <styleSheet xmlns="\(main)"><cellXfs count="3"><xf numFmtId="0"/><xf numFmtId="3"/><xf numFmtId="14"/>\
            </cellXfs></styleSheet>
            """
        let sheetParts = [
            orderRows.joined(),
            row(1, [text("password")]) + row(2, [text("hunter2")]),
            regionRows.joined(),
            "",
        ]
        var parts = packageParts(workbook: workbook, sheets: sheets.count, styles: styles)
        for (index, rows) in sheetParts.enumerated() {
            parts["xl/worksheets/sheet\(index + 1).xml"] = Data(sheet(rows).utf8)
        }
        return parts
    }

    /// The parts of `big.xlsx`: a header and 200,000 rows of an id, an event and an amount.
    private static func bigParts() -> [String: Data] {
        var rows = Data()
        rows.reserveCapacity(bigRows * 130)
        rows.append(contentsOf: row(1, [text("id"), text("event"), text("amount")]).utf8)
        for index in 0..<bigRows {
            let number = index + 2
            rows.append(
                contentsOf:
                    "<row r=\"\(number)\"><c r=\"A\(number)\"><v>\(100_001 + index)</v></c><c r=\"B\(number)\" t=\"inlineStr\"><is><t>event \(index % 97)</t></is></c><c r=\"C\(number)\"><v>\(index % 977).5</v></c></row>"
                    .utf8
            )
        }
        let workbook = """
            <workbook xmlns="\(main)" xmlns:r="\(relationships)"><sheets>\
            <sheet name="events" sheetId="1" r:id="rId1"/></sheets></workbook>
            """
        var parts = packageParts(workbook: workbook, sheets: 1, styles: nil)
        var part = Data("<worksheet xmlns=\"\(main)\"><sheetData>".utf8)
        part.append(rows)
        part.append(contentsOf: "</sheetData></worksheet>".utf8)
        parts["xl/worksheets/sheet1.xml"] = part
        return parts
    }

    /// The parts every workbook here has: the content types, the package's and the workbook's relationships.
    private static func packageParts(workbook: String, sheets: Int, styles: String?) -> [String: Data] {
        var targets = (1...sheets).map {
            Relationship(id: "rId\($0)", type: "worksheet", target: "worksheets/sheet\($0).xml")
        }
        if styles != nil { targets.append(Relationship(id: "rIdS", type: "styles", target: "styles.xml")) }
        var parts: [String: Data] = [
            "[Content_Types].xml": Data(
                "<Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\"/>".utf8
            ),
            "_rels/.rels": Data(
                relationshipsXML([Relationship(id: "rId1", type: "officeDocument", target: "xl/workbook.xml")]).utf8
            ),
            "xl/workbook.xml": Data(workbook.utf8),
            "xl/_rels/workbook.xml.rels": Data(relationshipsXML(targets).utf8),
        ]
        if let styles { parts["xl/styles.xml"] = Data(styles.utf8) }
        return parts
    }

    /// A relationship of a package: its id, the last part of its type, and the part it points to.
    private struct Relationship {
        var id: String
        var type: String
        var target: String
    }

    private static func relationshipsXML(_ targets: [Relationship]) -> String {
        let items = targets.map {
            "<Relationship Id=\"\($0.id)\" Type=\"\(relationships)/\($0.type)\" Target=\"\($0.target)\"/>"
        }
        return "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">"
            + items.joined() + "</Relationships>"
    }

    private static func sheet(_ rows: String) -> String {
        "<worksheet xmlns=\"\(main)\"><sheetData>\(rows)</sheetData></worksheet>"
    }

    /// A row of cells, each given as its XML without its reference.
    private static func row(_ number: Int, _ cells: [String]) -> String {
        let columns = Array("ABCDEFGHIJ")
        let shown = cells.enumerated().map { column, cell in
            cell.replacingOccurrences(of: "<c ", with: "<c r=\"\(columns[column])\(number)\" ")
        }
        return "<row r=\"\(number)\">\(shown.joined())</row>"
    }

    private static func text(_ value: String) -> String {
        let escaped = value.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
        return "<c t=\"inlineStr\"><is><t>\(escaped)</t></is></c>"
    }

    private static func number(_ value: String, style: Int = 0) -> String {
        "<c s=\"\(style)\"><v>\(value)</v></c>"
    }

    /// Writes `parts` into `folder` and packs them with `zip` into `file`, deflated, as Excel packs a workbook.
    private static func pack(_ parts: [String: Data], as file: URL, in folder: URL) async throws {
        for (path, data) in parts {
            let url = folder.appending(path: path)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try data.write(to: url)
        }
        let result = try await SystemProcessRunner().run(
            ProcessRequest(
                executable: "/usr/bin/zip",
                arguments: ["-q", "-X", "-r", file.path(percentEncoded: false), "."],
                currentDirectory: folder,
                timeout: .seconds(60)
            )
        )
        guard result.succeeded else {
            throw ScenarioCheckFailure(expected: "zip packed \(file.lastPathComponent)", actual: result.stderrText)
        }
    }
}

extension CSVTableView {
    /// True while the keyboard is in the rows.
    fileprivate var hasKeyboardForSheet: Bool {
        window?.firstResponder === keyView
    }
}
#endif
