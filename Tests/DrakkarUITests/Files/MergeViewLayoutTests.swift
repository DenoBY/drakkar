import AppKit
import Testing

@testable import DrakkarState
@testable import DrakkarUI

@MainActor
@Suite("Compare with disk: each column's rows, the axis and the gutter")
struct MergeViewLayoutTests {
    private typealias Dims = MergeEditorMetrics

    private static let base = (0..<20).map { "line \($0)" }

    /// The base with `lines` put in before line `index`.
    private static func base(inserting lines: [String], at index: Int) -> [String] {
        var result = base
        result.insert(contentsOf: lines, at: index)
        return result
    }

    /// Tops of `count` lines one under another from the top padding.
    private func inARow(_ count: Int) -> [CGFloat?] {
        (0..<count).map { Dims.bodyPadding + CGFloat($0) * Dims.row }
    }

    @Test("Each column's lines run one under another, without empty rows for what the other column holds")
    func linesInARow() {
        let inserted = (0..<3).map { "new \($0)" }
        let merge = ThreeWayMerge(base: Self.base, mine: Self.base, theirs: Self.base(inserting: inserted, at: 5))
        let layout = CompareLayout(merge)
        #expect(layout.column(.mine).tops == inARow(20))
        #expect(layout.column(.theirs).tops == inARow(23))
        #expect(layout.column(.mine).height == Dims.bodyPadding * 2 + 20 * Dims.row)
        #expect(layout.column(.theirs).height == Dims.bodyPadding * 2 + 23 * Dims.row)
        // The axis: the lines before, the insertion as tall as the agent's three lines, the lines after.
        #expect(layout.bands.map(\.difference) == [nil, 0, nil])
        #expect(layout.bands.map(\.height) == [5 * Dims.row, 3 * Dims.row, 15 * Dims.row])
        #expect(layout.height == Dims.bodyPadding * 2 + 23 * Dims.row)
        let top = Dims.bodyPadding + 5 * Dims.row
        #expect(layout.span(ofDifference: 0, in: .mine) == top..<top)
        #expect(layout.span(ofDifference: 0, in: .theirs) == top..<(top + 3 * Dims.row))
    }

    @Test("A difference is as tall as its longer side; a side with no line still gets a row of the axis")
    func differenceHeights() {
        // You deleted line 4 and changed line 12; the agent changed line 12 to two lines.
        var mine = Self.base
        mine.remove(at: 4)
        mine[11] = "mine 12"
        var theirs = Self.base
        theirs[12] = "theirs 12"
        theirs.insert("theirs 12b", at: 13)
        let layout = CompareLayout(ThreeWayMerge(base: Self.base, mine: mine, theirs: theirs))
        let differences = layout.differenceBands.map { layout.bands[$0] }
        #expect(differences.map(\.height) == [Dims.row, 2 * Dims.row])
        #expect(
            differences.map(\.lines) == [
                CompareLayout.Lines(mine: 4..<4, theirs: 4..<5),
                CompareLayout.Lines(mine: 11..<12, theirs: 12..<14),
            ]
        )
        #expect(layout.column(.mine).tops == inARow(19))
        #expect(layout.column(.theirs).tops == inARow(21))
    }

    @Test("While the axis passes an insertion on one side, the other column waits at the anchor, then both go on")
    func columnWaits() throws {
        let base = (0..<100).map { "line \($0)" }
        var theirs = base
        theirs.insert(contentsOf: (0..<40).map { "new \($0)" }, at: 50)
        let layout = CompareLayout(ThreeWayMerge(base: base, mine: base, theirs: theirs))
        let band = try #require(layout.band(ofDifference: 0))
        let viewport: CGFloat = 300
        let anchor = viewport * Dims.anchor
        // The band at the anchor: one row in, then twenty rows in.
        let start = band.top - anchor + Dims.row
        let later = start + 19 * Dims.row
        #expect(layout.columnOffset(.mine, at: start, viewport: viewport) == band.top - anchor)
        #expect(layout.columnOffset(.mine, at: later, viewport: viewport) == band.top - anchor)
        #expect(layout.columnOffset(.theirs, at: start, viewport: viewport) == start)
        #expect(layout.columnOffset(.theirs, at: later, viewport: viewport) == later)
        // Past the band, your rows go on where they waited.
        let after = band.bottom - anchor + Dims.row
        #expect(layout.columnOffset(.mine, at: after, viewport: viewport) == band.top - anchor + Dims.row)
        #expect(layout.columnOffset(.theirs, at: after, viewport: viewport) == after)
    }

    @Test("Bringing a difference into sight puts its first rows in both columns at the anchor")
    func revealing() throws {
        let base = (0..<200).map { "line \($0)" }
        var mine = base
        var theirs = base
        theirs.insert(contentsOf: (0..<30).map { "new \($0)" }, at: 40)
        mine[150] = "mine 150"
        theirs[180] = "theirs 150"
        let layout = CompareLayout(ThreeWayMerge(base: base, mine: mine, theirs: theirs))
        let viewport: CGFloat = 400
        let anchor = viewport * Dims.anchor
        #expect(layout.differenceBands.count == 2)
        let band = try #require(layout.band(ofDifference: 1))
        let offset = try #require(layout.offset(revealing: 1, viewport: viewport))
        #expect(offset == band.top - anchor)
        for column in CompareLayout.columns {
            let span = try #require(layout.span(ofDifference: 1, in: column))
            #expect(layout.columnOffset(column, at: offset, viewport: viewport) + anchor == span.lowerBound)
        }
        #expect(layout.offset(revealing: 2, viewport: viewport) == nil)
    }

    @Test("Bringing a difference near either end into sight scrolls the axis no further than its ends")
    func revealingAtEnds() {
        let base = (0..<200).map { "line \($0)" }
        var mine = base
        mine[2] = "mine 2"
        mine[198] = "mine 198"
        let layout = CompareLayout(ThreeWayMerge(base: base, mine: mine, theirs: base))
        let viewport: CGFloat = 400
        #expect(layout.offset(revealing: 0, viewport: viewport) == 0)
        #expect(layout.offset(revealing: 1, viewport: viewport) == layout.height - viewport)
    }

    @Test("A row of a column finds its band; between the rows, or where the column has none, there is none")
    func bandAtRow() {
        let inserted = (0..<3).map { "new \($0)" }
        let layout = CompareLayout(
            ThreeWayMerge(base: Self.base, mine: Self.base, theirs: Self.base(inserting: inserted, at: 5))
        )
        let row = { (line: Int) in Dims.bodyPadding + CGFloat(line) * Dims.row + Dims.row / 2 }
        #expect(layout.band(at: row(5), in: .theirs) == 1)
        #expect(layout.band(at: row(4), in: .theirs) == 0)
        #expect(layout.band(at: row(8), in: .theirs) == 2)
        #expect(layout.band(at: row(5), in: .mine) == 2)
        #expect(layout.band(at: Dims.bodyPadding + 5 * Dims.row, in: .mine) == 2)
        #expect(layout.band(at: 1, in: .mine) == nil)
        #expect(layout.band(at: row(30), in: .mine) == nil)
    }

    @Test("The gutter: a ✓ 4 from each edge, both columns' numbers and the bend between; 164 wide while numbers fit")
    func gutterSlots() {
        let columns = CompareColumns(width: 1000, maxNumber: 999)
        #expect(columns.numberWidth == Dims.numberSlot)
        #expect(columns.gutterWidth == 164)
        let gutter = columns.gutter
        let start = gutter.span.lowerBound
        func relative(_ span: Range<CGFloat>) -> Range<CGFloat> {
            (span.lowerBound - start)..<(span.upperBound - start)
        }
        #expect(start == 418)
        #expect(relative(gutter.span) == 0..<164)
        #expect(relative(gutter.mineButton) == 4..<26)
        #expect(relative(gutter.mineNumbers) == 26..<60)
        #expect(relative(gutter.bend) == 60..<104)
        #expect(relative(gutter.theirsNumbers) == 104..<138)
        #expect(relative(gutter.theirsButton) == 138..<160)
        #expect(relative(gutter.rows(of: .mine)) == 0..<60)
        #expect(relative(gutter.rows(of: .theirs)) == 104..<164)
        #expect(columns.codeX(.mine) == 0)
        #expect(columns.codeWidth(.mine) == 418)
        #expect(columns.codeX(.theirs) == 582)
        #expect(columns.codeWidth(.theirs) == 418)
    }

    @Test("Numbers past 9999 widen their columns and the gutter; they stay clear of the ✓ and the bend")
    func longNumbers() {
        let font = MergeEditorFonts.number
        for number in [10_000, 123_456] {
            let columns = CompareColumns(width: 1200, maxNumber: number)
            let gutter = columns.gutter
            let widest = ("\(number)" as NSString).size(withAttributes: [.font: font]).width
            let slot = gutter.mineNumbers
            #expect(columns.numberWidth > Dims.numberSlot)
            #expect(slot.upperBound - slot.lowerBound >= widest)
            #expect(gutter.theirsNumbers.upperBound - gutter.theirsNumbers.lowerBound >= widest)
            #expect(columns.gutterWidth == 164 + 2 * (columns.numberWidth - Dims.numberSlot))
            #expect(gutter.mineButton.upperBound == slot.lowerBound)
            #expect(gutter.bend.lowerBound == slot.upperBound)
            #expect(gutter.bend.upperBound - gutter.bend.lowerBound == CompareMetrics.bend)
            #expect(gutter.theirsNumbers.upperBound == gutter.theirsButton.lowerBound)
            #expect(gutter.theirsButton.upperBound + Dims.gutterInset == gutter.span.upperBound)
            #expect(columns.codeX(.theirs) == gutter.span.upperBound)
        }
    }
}
