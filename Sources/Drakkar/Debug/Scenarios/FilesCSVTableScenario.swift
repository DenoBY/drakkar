#if DEBUG
import AppKit
import DrakkarCore
import DrakkarState
import DrakkarUI
import Foundation

/// A CSV file shown as a table: it opens in Preview with its size, delimiter and CSV in the status bar; a header
/// click sorts up, down and back; ⌘F filters the rows and counts them in the bar; a cell and a row's number copy;
/// another delimiter reads the text again and Detect again goes back; in Split the table follows typing in the
/// code; a malformed file warns and its warning puts the caret on each bad row; an empty file has nothing to
/// preview; a TSV reads by tabs; 200,000 rows open and scroll.
enum FilesCSVTableScenario {
    static let orders = "orders.csv"
    static let broken = "broken.csv"
    static let empty = "empty.csv"
    static let stock = "stock.tsv"
    static let big = "big.csv"
    static let bigRows = 200_000

    static let ordersText =
        [
            "id,customer,country,amount,status,created_at",
            "1001,Acme Corp,US,149.90,paid,2026-10-01 09:12",
            "1002,\"Smith, Jones & Co\",UK,2400.00,paid,2026-10-01 11:40",
            "1003,Northwind Traders International Holdings GmbH,DE,89.50,refunded,2026-10-02 08:05",
            "1004,Globex,FR,310.00,pending,2026-10-02 14:22",
            "1005,Initech,US,1200.00,paid,2026-10-03 10:00",
            "1006,Umbrella Health,NL,57.25,failed,2026-10-03 16:48",
            "1007,Stark Industries,US,9800.00,paid,2026-10-04 09:30",
            "1008,Wayne Enterprises,US,450.00,paid,2026-10-04 12:15",
            "1009,Hooli,DE,75.00,pending,2026-10-05 07:55",
            "1010,\"Vandelay Industries, Import/Export\",US,1340.60,paid,2026-10-05 13:02",
            "1011,Soylent,PL,22.90,refunded,2026-10-06 18:20",
            "1012,Cyberdyne Systems,DE,6100.00,paid,2026-10-07 09:41",
            "1013,Tyrell Corporation,FR,830.10,failed,2026-10-07 15:33",
            "1014,Massive Dynamic,UK,129.00,paid,2026-10-08 10:10",
            "1015,Oscorp,US,17.50,pending,2026-10-08 11:59",
            "1016,Duff Beer,DE,640.00,paid,2026-10-09 08:44",
            "1017,Monsters Inc,US,95.00,paid,2026-10-09 17:05",
            "1018,Gringotts,UK,15000.00,paid,2026-10-10 09:00",
            "1019,Planet Express,US,212.40,refunded,2026-10-10 14:37",
            "1020,Dunder Mifflin Paper Company Scranton Branch,US,38.75,paid,2026-10-11 10:21",
            "1021,Bluth Company,US,5.00,failed,2026-10-11 19:48",
            "1022,Aperture Science,DE,2750.00,paid,2026-10-12 08:13",
            "1023,Black Mesa,US,410.00,pending,2026-10-12 12:50",
            "1024,Krusty Krab,NL,12.30,paid,2026-10-13 09:27",
            "1025,Los Pollos Hermanos,US,73.80,paid,2026-10-13 15:16",
            "1026,Prestige Worldwide,UK,990.00,refunded,2026-10-14 11:08",
            "1027,Weyland-Yutani,FR,4300.00,paid,2026-10-14 16:39",
            "1028,Pied Piper,US,260.00,paid,2026-10-15 10:02",
            "1029,Nakatomi Trading,DE,1875.25,pending,2026-10-15 13:45",
            "1030,Wonka Industries,PL,64.00,paid,2026-10-16 09:18",
        ].joined(separator: "\n") + "\n"

    /// Rows 8, 15 and 23 lost their last fields.
    static let brokenText = ordersText.split(separator: "\n", omittingEmptySubsequences: false).enumerated()
        .map { index, line in
            switch index {
            case 8: "1008,Wayne Enterprises,US,450.00"
            case 15: "1015,Oscorp,US"
            case 23: "1023,Black Mesa,US,410.00,pending"
            default: String(line)
            }
        }
        .joined(separator: "\n")

    static let stockText = "sku\tqty\nA-1\t5\n"

    static let scenario = Scenario(
        block: .files,
        covers: ScenarioPaths(
            "Sources/DrakkarCore/Files/CSVDelimiter.swift",
            "Sources/DrakkarCore/Files/CSVScanner.swift",
            "Sources/DrakkarCore/Files/CSVTable.swift",
            "Sources/DrakkarCore/Files/CSVTable+Order.swift",
            "Sources/DrakkarState/Files/FilesStore+Table.swift",
            "Sources/DrakkarUI/Files/CSVTableView.swift",
            "Sources/DrakkarUI/Files/CSVGrid.swift",
            "Sources/DrakkarUI/Files/CSVRulers.swift",
            "Sources/DrakkarUI/Files/CSVLayout.swift",
            "Sources/DrakkarUI/Files/EditorPane+Table.swift",
            "Sources/DrakkarUI/Files/EditorPane+Markdown.swift",
            "Sources/DrakkarUI/Files/EditorPane.swift",
            "Sources/DrakkarUI/Files/MarkdownModeSwitch.swift",
            "Sources/DrakkarUI/Files/FilesStatusBar.swift",
            "Sources/DrakkarUI/Files/FilesStatusFit.swift",
            "Sources/DrakkarUI/Files/FilesWorkArea.swift",
            "Sources/DrakkarUI/Components/CopyNotice.swift",
            "Sources/DrakkarUI/Components/PopupMenu.swift",
            "Sources/DrakkarUI/Components/MenuItem.swift",
            "Sources/DrakkarUI/Components/MenuOutline.swift",
            "Sources/DrakkarUI/Components/MenuParts.swift",
            "Sources/DrakkarUI/Components/MenuRowView.swift",
            "Sources/DrakkarUI/Components/MenuSearchRow.swift",
        ),
        summary:
            "CSV as a table: Preview with its size in the bar, sort by the header, ⌘F filter with its count, copy a "
            + "cell and a row, another delimiter and Detect again, Split follows typing, malformed rows, empty, TSV, 200k rows"
    ) { s in
        let repo = try await s.prepare("Make shop with \(orders), \(broken), \(empty), \(stock) and \(big)") {
            let repo = try await s.disk.makeGitRepository("shop")
            let bigText =
                "id,name,amount\n"
                + (0..<bigRows).map { "\(100_001 + $0),Name \($0 % 97),\($0 % 977).50" }
                .joined(separator: "\n") + "\n"
            try await s.disk.commit(
                "Add the tables",
                writing: [orders: ordersText, broken: brokenText, empty: "", stock: stockText, big: bigText],
                in: repo
            )
            return repo
        }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)
        let mode = try s.ui.files(of: project)
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("dev.drakkar.scenarios.csv"))

        try await s.step("Press ⇧⌘E (Files)") {
            try s.user.press("e", [.command, .shift], in: window)
        } expect: {
            _ = try s.ui.treeRow(orders, in: window)
        }

        try await open(orders, in: window, s: s) {
            let active = try s.found(mode.active, "a file open")
            try ScenarioCheckFailure.requireEqual(mode.markdownMode(of: active), .preview, "the CSV's mode")
            let table = try requireTable(in: window, s: s)
            try ScenarioCheckFailure.requireEqual(table.shownRows.count, 30, "rows shown")
            try requireStatus(
                has: ["30 rows × 6 cols", "Comma", "CSV"],
                hasNot: ["Ln ", "Plain text"],
                in: window,
                s: s
            )
            try s.check(table.hasKeyboardForScenario, "the keyboard in the table", got: s.ui.focus(in: window))
            table.pasteboard = pasteboard
        }
        await s.shot("table", of: window)

        try await sort(in: window, s: s)
        try await filter(in: window, s: s)
        try await copy(in: window, pasteboard: pasteboard, s: s)
        try await delimiter(in: window, mode: mode, s: s)
        try await split(in: window, mode: mode, s: s)
        try await malformed(in: window, mode: mode, s: s)

        try await open(empty, in: window, s: s) {
            _ = try s.ui.label("Nothing to preview", in: window)
            try requireStatus(has: ["0 rows", "CSV"], hasNot: [], in: window, s: s)
        }

        try await open(stock, in: window, s: s) {
            let table = try requireTable(in: window, s: s)
            try ScenarioCheckFailure.requireEqual(table.shownTable?.delimiter, .tab, "the TSV's delimiter")
            try requireStatus(has: ["1 row × 2 cols", "Tab", "TSV"], hasNot: [], in: window, s: s)
        }

        try await large(in: window, s: s)
    }

    // MARK: - Steps

    /// The header of `amount`: up, down, back to the file's order; numbers as numbers.
    private static func sort(in window: NSWindow, s: ScenarioContext) async throws {
        let amount = 3
        for (direction, first) in [(CSVSort.Direction.ascending, 20), (.descending, 17)] {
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
                try ScenarioCheckFailure.requireEqual(table.shownRows.first, first, "the first row")
            }
        }
        await s.shot("sorted", of: window)
        try await s.step("Click the amount header again (file order)") {
            let table = try requireTable(in: window, s: s)
            try s.user.click(at: try s.found(table.headerPoint(ofColumn: amount), "the amount header"), in: window)
        } expect: {
            let table = try requireTable(in: window, s: s)
            try s.check(table.shownSort == nil, "no sort", got: "\(String(describing: table.shownSort))")
            try ScenarioCheckFailure.requireEqual(table.shownRows, Array(0..<30), "the file's order")
        }
    }

    /// ⌘F, `de` with its count, a text no row holds, ×.
    private static func filter(in window: NSWindow, s: ScenarioContext) async throws {
        let rows = ordersText.split(separator: "\n").dropFirst()
        let holding = rows.filter { $0.lowercased().contains("de") }.count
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
        try await s.step("Type de") {
            s.user.type("de", in: window)
        } expect: {
            try requireStatus(has: ["\(holding) of 30 rows × 6 cols"], hasNot: [], in: window, s: s)
            try ScenarioCheckFailure.requireEqual(try requireTable(in: window, s: s).shownRows.count, holding, "rows")
        }
        await s.shot("filter", of: window)
        try await s.step("Type q, which no row holds") {
            s.user.type("q", in: window)
        } expect: {
            _ = try s.ui.label("No matching rows", in: window)
            try requireStatus(has: ["0 of 30 rows × 6 cols"], hasNot: [], in: window, s: s)
        }
        try await s.step("Click × (Clear the filter)") {
            let clear = s.ui.views(in: window).first { $0.accessibilityLabel() == "Clear the filter" }
            try s.user.press(try s.found(clear, "the filter's ×"))
        } expect: {
            try requireStatus(has: ["30 rows × 6 cols"], hasNot: [], in: window, s: s)
            try s.check(s.ui.labels("No matching rows", in: window).isEmpty, "the rows back", got: "none")
        }
    }

    /// A cell, then a row by its number, each copied with ⌘C; ↓ moves the row.
    private static func copy(in window: NSWindow, pasteboard: NSPasteboard, s: ScenarioContext) async throws {
        try await s.step("Click the customer of row 2") {
            let table = try requireTable(in: window, s: s)
            try s.user.click(at: try s.found(table.cellPoint(position: 1, column: 1), "the cell"), in: window)
        } expect: {
            let table = try requireTable(in: window, s: s)
            try s.check(
                table.selectedCell?.row == 1 && table.selectedCell?.column == 1,
                "row 2's customer selected",
                got: "\(String(describing: table.selectedCell))"
            )
        }
        try await s.step("Press ⌘C") {
            try s.user.press("c", .command, in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(pasteboard.string(forType: .string), "Smith, Jones & Co", "copied")
            _ = try s.notice("Copied the cell", in: window)
        }
        try await s.step("Click the number of row 2") {
            let table = try requireTable(in: window, s: s)
            try s.user.click(at: try s.found(table.numberPoint(position: 1), "the number"), in: window)
        } expect: {
            let table = try requireTable(in: window, s: s)
            try s.check(
                table.selectedCell?.row == 1 && table.selectedCell?.column == nil,
                "row 2 selected",
                got: "\(String(describing: table.selectedCell))"
            )
        }
        try await s.step("Press ⌘C") {
            try s.user.press("c", .command, in: window)
        } expect: {
            let line = "1002,\"Smith, Jones & Co\",UK,2400.00,paid,2026-10-01 11:40"
            try ScenarioCheckFailure.requireEqual(pasteboard.string(forType: .string), line, "copied")
            _ = try s.notice("Copied row 2", in: window)
        }
        await s.shot("row-copied", of: window)
        try await s.step("Press ↓") {
            s.user.pressInFocus(String(Arrow.down), [], in: window)
        } expect: {
            let table = try requireTable(in: window, s: s)
            try ScenarioCheckFailure.requireEqual(table.selectedCell?.row, 2, "the selected row")
        }
    }

    /// Semicolon from the delimiter's menu reads every line as one field; Detect again finds the comma.
    private static func delimiter(in window: NSWindow, mode: FilesStore, s: ScenarioContext) async throws {
        try await s.step("Click Comma in the status bar") {
            try s.user.press(try statusItem("Comma", in: window, s: s))
        } expect: {
            _ = try s.ui.menuItem("Semicolon", in: window)
        }
        await s.shot("delimiter-menu", of: window)
        try await s.step("Click Semicolon") {
            try s.user.press(try s.ui.menuItem("Semicolon", in: window))
        } expect: {
            let active = try s.found(mode.active, "a file open")
            try ScenarioCheckFailure.requireEqual(mode.tableDelimiter(of: active), .semicolon, "the delimiter picked")
            try requireStatus(has: ["30 rows × 1 col", "Semicolon"], hasNot: [], in: window, s: s)
        }
        try await s.step("Click Semicolon in the status bar") {
            try s.user.press(try statusItem("Semicolon", in: window, s: s))
        } expect: {
            _ = try s.ui.menuItem("Detect again", in: window)
        }
        try await s.step("Click Detect again") {
            try s.user.press(try s.ui.menuItem("Detect again", in: window))
        } expect: {
            let active = try s.found(mode.active, "a file open")
            try s.check(mode.tableDelimiter(of: active) == nil, "the delimiter found again", got: "picked")
            try requireStatus(has: ["30 rows × 6 cols", "Comma"], hasNot: [], in: window, s: s)
        }
    }

    /// ⌥⌘P twice to Split: both sides, the caret beside the size; typing renames the first column.
    private static func split(in window: NSWindow, mode: FilesStore, s: ScenarioContext) async throws {
        for next in [MarkdownViewMode.editor, .split] {
            try await s.step("Press ⌥⌘P for \(next)") {
                try s.user.press("p", [.command, .option], in: window)
            } expect: {
                let active = try s.found(mode.active, "a file open")
                try ScenarioCheckFailure.requireEqual(mode.markdownMode(of: active), next, "the CSV's mode")
                let shown = s.ui.views(in: window).contains { $0 is CSVTableView }
                try s.check(shown == (next == .split), "the table shown: \(next == .split)", got: "\(shown)")
            }
        }
        try await s.step("Look at Split") {
        } expect: {
            let editor = try s.ui.editorText(in: window)
            try s.check(window.firstResponder === editor, "the code focused", got: s.ui.focus(in: window))
            try requireStatus(has: ["30 rows × 6 cols", "Ln 1, Col 1", "Comma"], hasNot: [], in: window, s: s)
        }
        try await s.step("Type x at the start of the code") {
            s.user.type("x", in: window)
        } expect: {
            let table = try requireTable(in: window, s: s)
            try ScenarioCheckFailure.requireEqual(table.shownTable?.header.first, "xid", "the first column's name")
        }
        await s.shot("split", of: window)
        try await s.step("Press Delete") {
            s.user.type("\u{7f}", in: window)
        } expect: {
            let table = try requireTable(in: window, s: s)
            try ScenarioCheckFailure.requireEqual(table.shownTable?.header.first, "id", "the first column's name")
        }
    }

    /// The warning of a malformed file: from Preview to Editor at row 8's line, then in Split at row 15's.
    private static func malformed(in window: NSWindow, mode: FilesStore, s: ScenarioContext) async throws {
        try await open(broken, in: window, s: s) {
            let table = try requireTable(in: window, s: s)
            try ScenarioCheckFailure.requireEqual(table.shownTable?.malformedRows, [7, 14, 22], "malformed rows")
            try requireStatus(has: ["3 rows malformed", "30 rows × 6 cols"], hasNot: [], in: window, s: s)
        }
        await s.shot("malformed", of: window)
        try await s.step("Click 3 rows malformed") {
            try s.user.press(try statusItem("3 rows malformed", in: window, s: s))
        } expect: {
            let active = try s.found(mode.active, "a file open")
            try ScenarioCheckFailure.requireEqual(mode.markdownMode(of: active), .editor, "the mode")
            let editor = try s.ui.editorText(in: window)
            try s.check(window.firstResponder === editor, "the code focused", got: s.ui.focus(in: window))
            try ScenarioCheckFailure.requireEqual(active.caret.line + 1, 9, "the caret's line")
        }
        try await s.step("Press ⌥⌘P for Split") {
            try s.user.press("p", [.command, .option], in: window)
        } expect: {
            _ = try requireTable(in: window, s: s)
            _ = try statusItem("3 rows malformed", in: window, s: s)
        }
        try await s.step("Click 3 rows malformed in Split") {
            try s.user.press(try statusItem("3 rows malformed", in: window, s: s))
        } expect: {
            let active = try s.found(mode.active, "a file open")
            try ScenarioCheckFailure.requireEqual(mode.markdownMode(of: active), .split, "the mode")
            try ScenarioCheckFailure.requireEqual(active.caret.line + 1, 16, "the caret's line")
        }
    }

    /// 200,000 rows: the size in the bar, and the wheel moves them.
    private static func large(in window: NSWindow, s: ScenarioContext) async throws {
        let size = "200,000 rows × 3 cols"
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
            try requireStatus(has: [size], hasNot: [], in: window, s: s)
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

    /// The table on screen.
    private static func requireTable(in window: NSWindow, s: ScenarioContext) throws(ScenarioCheckFailure)
        -> CSVTableView
    {
        try s.found(s.ui.views(in: window).compactMap { $0 as? CSVTableView }.first, "the table")
    }

    /// Fails unless the status bar shows every text of `has` and none starting with one of `hasNot`.
    private static func requireStatus(
        has: [String],
        hasNot: [String],
        in window: NSWindow,
        s: ScenarioContext
    ) throws(ScenarioCheckFailure) {
        let texts = FilesImageViewerScenario.statusTexts(in: window, s: s)
        for text in has {
            try s.check(texts.contains(text), "“\(text)” in the status bar", got: texts.joined(separator: " | "))
        }
        for text in hasNot {
            try s.check(
                !texts.contains { $0.hasPrefix(text) },
                "no “\(text)” in the status bar",
                got: texts.joined(separator: " | ")
            )
        }
    }

    /// The item of the status bar that says `text` and acts on a click.
    private static func statusItem(_ text: String, in window: NSWindow, s: ScenarioContext) throws(ScenarioCheckFailure)
        -> NSView
    {
        let items = s.ui.views(in: window).compactMap { $0 as? FilesStatusBar }.flatMap(UIProbe.subtree)
            .filter { $0.accessibilityRole() == .button && $0.accessibilityLabel() == text && UIProbe.isOnScreen($0) }
        return try s.found(items.first, "“\(text)” in the status bar")
    }
}

extension CSVTableView {
    /// True while the keyboard is in the rows.
    fileprivate var hasKeyboardForScenario: Bool {
        window?.firstResponder === keyView
    }
}
#endif
