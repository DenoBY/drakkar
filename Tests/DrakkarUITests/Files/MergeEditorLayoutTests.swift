import AppKit
import Testing

@testable import DrakkarState
@testable import DrakkarUI

@MainActor
@Suite("Merge editor: each column's rows, the axis and the gutters")
struct MergeEditorLayoutTests {
    private typealias Dims = MergeEditorMetrics
    private typealias Column = MergeEditorLayout.Column

    private static let base = (0..<20).map { "line \($0)" }

    /// The base with `lines` put in before line `at`.
    private static func base(inserting lines: [String], at index: Int) -> [String] {
        var result = base
        result.insert(contentsOf: lines, at: index)
        return result
    }

    /// The base with line `at` changed to `line`.
    private static func base(changing index: Int, to line: String) -> [String] {
        var result = base
        result[index] = line
        return result
    }

    private func lineCount(of column: Column, in model: MergeEditorModel) -> Int {
        switch column {
        case .left: model.left.count
        case .result: model.result.count
        case .right: model.right.count
        }
    }

    /// Tops of `count` lines one under another from the top padding.
    private func inARow(_ count: Int) -> [CGFloat?] {
        (0..<count).map { Dims.bodyPadding + CGFloat($0) * Dims.row }
    }

    /// Top of the first of `lines` and bottom of the last, one under another from the top padding.
    private func rows(_ lines: Range<Int>) -> Range<CGFloat> {
        (Dims.bodyPadding + CGFloat(lines.lowerBound) * Dims.row)..<(Dims.bodyPadding + CGFloat(lines.upperBound)
            * Dims.row)
    }

    private func width(_ span: Range<CGFloat>?) -> CGFloat? {
        span.map { $0.upperBound - $0.lowerBound }
    }

    @Test("Each column's lines run one under another, without rows for what the other columns hold")
    func linesInARow() {
        var model = MergeEditorModel(
            base: Self.base,
            left: Self.base(inserting: ["a", "b", "c"], at: 1),
            right: Self.base(changing: 5, to: "five")
        )
        model.isCollapsed = false
        let layout = MergeEditorLayout(model)
        for column in Column.allCases {
            let count = lineCount(of: column, in: model)
            #expect(layout.column(column).tops == inARow(count))
            #expect(layout.column(column).height == Dims.bodyPadding * 2 + CGFloat(count) * Dims.row)
        }
        // The axis lines the columns up: as tall as the left column, which runs longest.
        #expect(layout.height == layout.column(.left).height)
        #expect(layout.span(ofChange: 1, in: .left) == rows(8..<9))
        #expect(layout.span(ofChange: 1, in: .right) == rows(5..<6))
    }

    @Test("A change with no line in a column is a point there, on the border of the rows around it")
    func emptyIsPoint() {
        var model = MergeEditorModel(base: Self.base, left: Self.base(inserting: ["isBusy"], at: 3), right: Self.base)
        model.isCollapsed = false
        let layout = MergeEditorLayout(model)
        let top = Dims.bodyPadding + 3 * Dims.row
        #expect(layout.span(ofChange: 0, in: .left) == top..<(top + Dims.row))
        #expect(layout.span(ofChange: 0, in: .result) == top..<top)
        #expect(layout.span(ofChange: 0, in: .right) == top..<top)
        #expect(layout.column(.result).top(of: 3) == top)
        // On the axis the change takes a row all the same.
        #expect(layout.bands.first { $0.kind == .change(0) }?.height == Dims.row)
    }

    @Test("Each column folds its own unchanged lines, its strip as far down as its own rows above it")
    func strips() throws {
        let model = MergeEditorModel(
            base: Self.base,
            left: Self.base(inserting: ["a", "b", "c"], at: 1),
            right: Self.base(changing: 19, to: "last")
        )
        let layout = MergeEditorLayout(model)
        let result = try #require(layout.column(.result).strips.first)
        let left = try #require(layout.column(.left).strips.first)
        let right = try #require(layout.column(.right).strips.first)
        // Line 0 and the four lines kept under the insertion come first.
        #expect(result.top == Dims.bodyPadding + 5 * Dims.row)
        #expect(right.top == result.top)
        #expect(left.top == result.top + 3 * Dims.row)
        #expect(left.lines == 8..<18 && result.lines == 5..<15 && right.lines == 5..<15)
        // The result's text keeps room only for its own strip.
        let placement = layout.resultPlacement()
        #expect(placement.firstTop == Dims.bodyPadding)
        #expect(placement.spaceAfter == [4: Dims.foldStrip])
        #expect(placement.hidden == IndexSet(5..<15))
    }

    @Test("A run of unchanged lines the result grew by hand runs longer there; the axis takes the longer one")
    func handEditedRun() {
        var model = MergeEditorModel(base: Self.base, left: Self.base, right: Self.base(changing: 10, to: "ten"))
        model.isCollapsed = false
        model.editResult(lines: 3..<3, with: ["x", "y"])
        let layout = MergeEditorLayout(model)
        #expect(layout.column(.result).tops == inARow(22))
        #expect(layout.column(.left).tops == inARow(20))
        #expect(layout.bands.first?.height == 12 * Dims.row)
        #expect(layout.span(ofChange: 0, in: .result)?.lowerBound == Dims.bodyPadding + 12 * Dims.row)
        #expect(layout.span(ofChange: 0, in: .left)?.lowerBound == Dims.bodyPadding + 10 * Dims.row)
        #expect(layout.resultPlacement().spaceAfter.isEmpty)
    }

    @Test("The gutters are 168 and 106 wide, their parts in place; the code columns share the rest")
    func gutters() {
        let columns = MergeEditorColumns(width: 1400, maxNumber: 9_999)
        let left = columns.gutter(.left)
        let right = columns.gutter(.right)
        let l = left.span.lowerBound
        #expect(width(left.span) == 168)
        #expect(left.buttons == (l + 4)..<(l + 44))
        #expect(left.numbers == (l + 44)..<(l + 78))
        #expect(left.bend == (l + 78)..<(l + 122))
        #expect(left.resultNumbers == (l + 122)..<(l + 156))
        #expect(left.markers == (l + 156)..<(l + 168))
        // The marker strip ends at the gutter's 1-point edge.
        #expect(left.markerStrip == (l + 158)..<(l + 167))
        #expect(left.sideRows == l..<(l + 78))
        #expect(left.resultRows == (l + 122)..<(l + 168))
        let r = right.span.lowerBound
        #expect(width(right.span) == 106)
        #expect(right.resultFill == r..<(r + 6))
        #expect(right.bend == (r + 6)..<(r + 28))
        #expect(right.numbers == (r + 28)..<(r + 62))
        #expect(right.buttons == (r + 62)..<(r + 102))
        #expect(right.resultRows == r..<(r + 6))
        #expect(right.sideRows == (r + 28)..<(r + 106))
        #expect(right.markerStrip == nil)
        #expect(columns.codeX(.left) == 0)
        #expect(l == columns.codeWidth(.left))
        #expect(columns.codeX(.result) == left.span.upperBound)
        #expect(r == columns.codeX(.result) + columns.codeWidth(.result))
        #expect(columns.codeX(.right) == right.span.upperBound)
        #expect(columns.codeX(.right) + columns.codeWidth(.right) == 1400)
        #expect(columns.numbers(of: .left) == left.numbers)
        #expect(columns.numbers(of: .result) == left.resultNumbers)
        #expect(columns.numbers(of: .right) == right.numbers)
    }

    @Test("Numbers of five digits widen their columns and each gutter by as much; the bends keep their widths")
    func wideNumbers() {
        let narrow = MergeEditorColumns(width: 1400, maxNumber: 9_999)
        let wide = MergeEditorColumns(width: 1400, maxNumber: 10_000)
        let growth = wide.numberWidth - narrow.numberWidth
        #expect(narrow.numberWidth == Dims.numberSlot)
        #expect(growth > 0)
        let number = ("10000" as NSString).size(withAttributes: [.font: MergeEditorFonts.number]).width
        #expect(wide.numberWidth >= number)
        #expect(width(wide.gutter(.left).span) == 168 + growth * 2)
        #expect(width(wide.gutter(.right).span) == 106 + growth)
        #expect(width(wide.gutter(.left).bend) == Dims.leftBend)
        #expect(width(wide.gutter(.right).bend) == Dims.rightBend)
        for side in [MergeEditorModel.Side.left, .right] {
            #expect(width(wide.gutter(side).buttons) == Dims.gutterButtons)
            #expect(width(wide.gutter(side).numbers) == wide.numberWidth)
        }
        #expect(width(wide.gutter(.left).resultNumbers) == wide.numberWidth)
        #expect(wide.codeWidth(.result) < narrow.codeWidth(.result))
    }
}
