import AppKit
import DrakkarCore
import DrakkarState
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarUI

@MainActor
@Suite("The viewer of an Excel workbook", .hangGuard)
struct SpreadsheetViewerTests {
    private static let fixtures = URL(filePath: #filePath).deletingLastPathComponent()
        .appending(path: "../../DrakkarCoreTests/Files/Fixtures")

    /// A viewer with the fixture `name` read, and what it reported for the status bar.
    private func viewer(_ name: String = "openpyxl.xlsx") async throws -> (SpreadsheetViewer, Reports) {
        let viewer = SpreadsheetViewer(frame: NSRect(x: 0, y: 0, width: 900, height: 600))
        let reports = Reports()
        viewer.onFacts = { reports.facts.append($0) }
        let data = try Data(contentsOf: Self.fixtures.appending(path: name))
        viewer.show(PictureBytes(data: data, version: 1), name: name)
        try #require(await eventually { viewer.shownSheets != nil })
        return (viewer, reports)
    }

    private final class Reports {
        var facts: [SpreadsheetFacts?] = []
    }

    private func filter(_ table: CSVTableView, _ text: String) {
        table.filterField.stringValue = text
        table.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
    }

    @Test("It opens on the sheet active when saved, the visible sheets on the strip, and reports its size")
    func opens() async throws {
        let (viewer, reports) = try await viewer()
        let sheets = try #require(viewer.shownSheets)
        #expect(sheets.names == ["Summary", "Data", "Notes"])
        #expect(sheets.selected == 1)
        #expect(!viewer.sheetStrip.isHidden)
        #expect(viewer.sheetStrip.selectedIndex == 1)
        let data = try #require(viewer.shownTable?.shownTable)
        #expect(reports.facts.last == SpreadsheetFacts(rows: data.rowCount, columns: data.columnCount))
    }

    @Test("Each sheet keeps its own filter and sort; the facts follow the sheet in front")
    func sheetsKeepTheirState() async throws {
        let (viewer, reports) = try await viewer()
        viewer.sheetStrip.onPick?(0)
        let summary = try #require(viewer.shownTable)
        filter(summary, "engin")
        summary.sort(by: 1)
        #expect(summary.shownRows.count == 1)
        #expect(reports.facts.last == SpreadsheetFacts(rows: 5, columns: 5, shownRows: 1))

        viewer.sheetStrip.onPick?(1)
        let data = try #require(viewer.shownTable)
        #expect(data !== summary)
        #expect(data.filterField.stringValue.isEmpty)
        #expect(data.shownSort == nil)
        #expect(reports.facts.last??.shownRows == nil)

        viewer.sheetStrip.onPick?(0)
        #expect(viewer.shownTable === summary)
        #expect(summary.filterField.stringValue == "engin")
        #expect(summary.shownSort == CSVSort(column: 1, direction: .ascending))
        #expect(reports.facts.last == SpreadsheetFacts(rows: 5, columns: 5, shownRows: 1))
    }

    @Test("A new read keeps the sheet in front by its name, with its filter and sort; one without it opens as saved")
    func readAgain() async throws {
        let (viewer, _) = try await viewer()
        viewer.sheetStrip.onPick?(0)
        let summary = try #require(viewer.shownTable)
        summary.sort(by: 1)
        filter(summary, "e")
        summary.select(CSVSelection(row: 0, column: 0))
        let data = try Data(contentsOf: Self.fixtures.appending(path: "openpyxl.xlsx"))
        viewer.show(PictureBytes(data: data, version: 2), name: "openpyxl.xlsx")
        // A new table drops the selection.
        #expect(await eventually { summary.selectedCell == nil })
        #expect(viewer.shownTable === summary)
        #expect(viewer.shownSheets?.selected == 0)
        #expect(summary.shownSort == CSVSort(column: 1, direction: .ascending))
        #expect(summary.filterField.stringValue == "e")

        let other = try Data(contentsOf: Self.fixtures.appending(path: "xlsxwriter.xlsx"))
        viewer.show(PictureBytes(data: other, version: 3), name: "openpyxl.xlsx")
        #expect(await eventually { viewer.shownSheets?.names == ["Q1", "Q2"] })
        #expect(viewer.shownSheets?.selected == 1)
        #expect(summary.superview == nil)
    }

    @Test("A row copies as its cells joined by tabs; ⌘F has no filter on an empty sheet")
    func copyAndEmpty() async throws {
        let (viewer, reports) = try await viewer()
        viewer.sheetStrip.onPick?(0)
        let summary = try #require(viewer.shownTable)
        summary.pasteboard = NSPasteboard.withUniqueName()
        defer { summary.pasteboard.releaseGlobally() }
        summary.select(CSVSelection(row: 0, column: nil))
        summary.copySelection()
        #expect(summary.pasteboard.string(forType: .string) == "Engineering\t420,000\t$312,450.50\t\t2026-01-15")
        #expect(viewer.canFilter)

        viewer.sheetStrip.onPick?(2)
        #expect(viewer.shownTable?.shownTable?.isEmpty == true)
        #expect(!viewer.canFilter)
        #expect(reports.facts.last == SpreadsheetFacts(rows: 0, columns: 0))
    }

    @Test("A file that is no workbook shows why, without sheets or facts")
    func broken() async throws {
        let viewer = SpreadsheetViewer(frame: NSRect(x: 0, y: 0, width: 900, height: 600))
        let reports = Reports()
        viewer.onFacts = { reports.facts.append($0) }
        viewer.show(PictureBytes(data: Data("not a zip".utf8), version: 1), name: "broken.xlsx")
        #expect(await eventually { reports.facts.count == 1 })
        #expect(reports.facts == [nil])
        #expect(viewer.shownSheets == nil)
        #expect(viewer.shownTable == nil)
        #expect(viewer.sheetStrip.isHidden)
        #expect(!viewer.canFilter)
    }
}
