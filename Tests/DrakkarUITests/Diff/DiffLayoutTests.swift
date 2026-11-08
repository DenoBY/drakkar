import DrakkarModel
import DrakkarUI
import Foundation
import Testing

private func line(_ number: Int, kind: DiffLine.Kind = .context, change: DiffChange? = nil) -> DiffRow {
    .line(
        DiffRowLine(
            kind: kind,
            text: "line \(number)",
            oldNumber: kind == .added ? nil : number,
            newNumber: kind == .removed ? nil : number,
            changedRanges: [],
            change: change
        )
    )
}

private let rows: [DiffRow] = [
    .fold(DiffFold(gap: 0, hiddenCount: 10, canExpand: true)),
    .hunkHeader("@@ -11,3 +11,3 @@"),
    line(11),
    line(12, kind: .added, change: .added),
    line(13),
]

@Test("Rows stack from the top padding with fold, header and line heights")
func rowTops() {
    let layout = DiffLayout(rows: rows, rowHeight: 22, foldHeight: 24, topPadding: 8, bottomPadding: 8)
    #expect((0..<5).map(layout.top(of:)) == [8, 32, 54, 76, 98])
    #expect(layout.totalHeight == 128)
}

@Test("Without top padding the first row starts at the top; the bottom padding stays below the last")
func noTopPadding() {
    let layout = DiffLayout(rows: rows, rowHeight: 22, foldHeight: 24, topPadding: 0, bottomPadding: 8)
    #expect(layout.top(of: 0) == 0)
    #expect(layout.row(at: 0) == 0)
    #expect(layout.totalHeight == 120)
}

@Test("An accessory adds its height below its line")
func accessoryHeight() {
    let layout = DiffLayout(rows: rows, rowHeight: 22, foldHeight: 24, topPadding: 8, bottomPadding: 8) { id in
        id == .new(12) ? 40 : 0
    }
    #expect(layout.height(of: 3) == 62)
    #expect(layout.top(of: 4) == 138)
}

@Test("Hit testing finds the row under a point and nothing in the padding")
func rowAtPoint() {
    let layout = DiffLayout(rows: rows, rowHeight: 22, foldHeight: 24, topPadding: 8, bottomPadding: 8)
    #expect(layout.row(at: 4) == nil)
    #expect(layout.row(at: 8) == 0)
    #expect(layout.row(at: 31.9) == 0)
    #expect(layout.row(at: 32) == 1)
    #expect(layout.row(at: 119.9) == 4)
    #expect(layout.row(at: 120) == nil)
}

@Test("A visible band covers the rows it touches, partly shown ones included")
func rowsInBand() {
    let layout = DiffLayout(rows: rows, rowHeight: 22, foldHeight: 24, topPadding: 8, bottomPadding: 8)
    #expect(layout.rows(from: 0, to: 1000) == 0..<5)
    #expect(layout.rows(from: 40, to: 60) == 1..<3)
    #expect(layout.rows(from: 54, to: 76) == 2..<3)
    #expect(layout.rows(from: 500, to: 600).isEmpty)
}

@Test("Change spans merge neighbouring rows of the same change")
func changeSpans() {
    let marked: [DiffRow] = [
        line(1, kind: .removed, change: .modified),
        line(1, kind: .added, change: .modified),
        line(2),
        line(3, kind: .added, change: .added),
    ]
    let layout = DiffLayout(rows: marked, rowHeight: 22, foldHeight: 24, topPadding: 0, bottomPadding: 0)
    let spans = DiffChangeSpan.spans(rows: marked, layout: layout)
    #expect(
        spans == [
            DiffChangeSpan(change: .modified, top: 0, bottom: 44),
            DiffChangeSpan(change: .added, top: 66, bottom: 88),
        ]
    )
}

@Test("The change map sits beside short files and scales long ones down")
func changeMapScale() {
    let span = DiffChangeSpan(change: .added, top: 100, bottom: 101)
    #expect(span.mapRect(documentHeight: 300, mapHeight: 600, minimumHeight: 2) == 100...102)
    #expect(span.mapRect(documentHeight: 1000, mapHeight: 500, minimumHeight: 2) == 50...52)
}

@Test("Number columns are sized to the digits of the largest number, two at least")
func digitSizedColumns() {
    let metrics = DiffMetrics()
    let w = metrics.advance
    let pad = metrics.numberPadding
    let small = DiffColumns(metrics: metrics, mode: .changes, maxNumber: 9)
    #expect(small.oldNumberRight == 16 + (2 * w).rounded(.up))
    let diff = DiffColumns(metrics: metrics, mode: .changes, maxNumber: 120)
    let width = (3 * w).rounded(.up)
    #expect(diff.oldNumberRight == 16 + width)
    #expect(diff.newNumberRight == 16 + 2 * width + pad)
    #expect(diff.signX == diff.newNumberRight + pad)
    #expect(diff.codeX == diff.signX + metrics.signColumn)
    let wide = DiffColumns(metrics: metrics, mode: .changes, maxNumber: 1_000_000)
    #expect(wide.codeX > diff.codeX)
}

@Test("An added file has no old number column, a deleted file no new one")
func addedAndDeletedColumns() {
    let metrics = DiffMetrics()
    let both = DiffColumns(metrics: metrics, mode: .changes, maxNumber: 19)
    let added = DiffColumns(metrics: metrics, mode: .changes, maxNumber: 19, hasOldNumbers: false)
    #expect(added.oldNumberRight == nil)
    #expect(added.newNumberRight == both.oldNumberRight)
    #expect(added.codeX < both.codeX)
    let deleted = DiffColumns(metrics: metrics, mode: .changes, maxNumber: 19, hasNewNumbers: false)
    #expect(deleted.oldNumberRight == both.oldNumberRight)
    #expect(deleted.codeX == added.codeX)
}

@Test("Final has one number column sized to the digits")
func finalColumns() {
    let metrics = DiffMetrics()
    let final = DiffColumns(metrics: metrics, mode: .final, maxNumber: 120)
    #expect(final.oldNumberRight == nil)
    #expect(final.newNumberRight == 16 + (3 * metrics.advance).rounded(.up))
}

@Test("One number column for the Commit dialog")
func newOnlyColumns() {
    let columns = DiffColumns(metrics: DiffMetrics(numberColumns: .newOnly), mode: .changes, maxNumber: 9)
    #expect(columns.oldNumberRight == nil)
    #expect(columns.newNumberRight == 16 + (2 * DiffMetrics().advance).rounded(.up))
}

@Test("A tab takes the line on to the next multiple of four columns, a wide character two")
func tabColumns() {
    #expect(DiffColumns.columns(of: "") == 0)
    #expect(DiffColumns.columns(of: "\tx") == 5)
    #expect(DiffColumns.columns(of: "ab\tc") == 5)
    #expect(DiffColumns.columns(of: "abcd\t") == 8)
    #expect(DiffColumns.columns(of: "a界b") == 4)
    #expect(DiffColumns.columns(of: "界\tx") == 5)
}

@Test("The document is as wide as the view until its longest line is cut off")
func documentWidth() {
    let metrics = DiffMetrics()
    let columns = DiffColumns(metrics: metrics, mode: .changes, maxNumber: 120)
    let fitting = Int(((800 - columns.codeX) / metrics.advance).rounded(.down))
    #expect(columns.documentWidth(longestLine: 0, metrics: metrics, visibleWidth: 800) == 800)
    #expect(columns.documentWidth(longestLine: fitting, metrics: metrics, visibleWidth: 800) == 800)
    let cut = columns.documentWidth(longestLine: fitting + 1, metrics: metrics, visibleWidth: 800)
    #expect(cut == columns.codeX + CGFloat(fitting + 1) * metrics.advance + metrics.trailingPadding)
    #expect(cut > 800)
}

@Test("The shared change map scale: short not stretched, long scaled, minimum height, clamped at the bottom")
func changeMapScaleShared() {
    func range(_ top: CGFloat, _ bottom: CGFloat, doc: CGFloat, map: CGFloat, min: CGFloat = 2) -> ClosedRange<CGFloat>
    {
        ChangeMapScale.range(top: top, bottom: bottom, documentHeight: doc, mapHeight: map, minimumHeight: min)
    }
    #expect(range(100, 120, doc: 300, map: 600) == 100...120)
    #expect(range(400, 800, doc: 1000, map: 500) == 200...400)
    #expect(range(100, 100, doc: 300, map: 600, min: 4) == 100...104)
    #expect(range(599, 600, doc: 600, map: 600, min: 4) == 596...600)
    #expect(ChangeMapScale.documentY(forMapY: 50, documentHeight: 1000, mapHeight: 500) == 100)
    #expect(ChangeMapScale.documentY(forMapY: 50, documentHeight: 300, mapHeight: 600) == 50)
}
