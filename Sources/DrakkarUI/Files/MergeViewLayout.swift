import AppKit
import DrakkarCore
import DrakkarState

/// Sizes of Files' comparison of your buffer with the agent's version; the rows, numbers, buttons and the anchor
/// are the Merge… editor's (``MergeEditorMetrics``).
enum CompareMetrics {
    /// A side's ✓ in the gutter: a slot 22 wide, 4 off the gutter's outer edge.
    static let buttonSlot: CGFloat = 22
    /// Where a ribbon bends between your rows and the agent's: 44 wide.
    static let bend: CGFloat = 44
    /// The code 10 past its column's left edge.
    static let codePadding: CGFloat = 10
}

/// Where the rows of Files' comparison go, two ways.
///
/// Each column lays out its own lines one under another, with no empty rows for what the other column holds
/// (``ColumnLayout``). The axis the rows scroll along lines the two columns up in bands: a run of lines the same in
/// both, or a difference as tall as its longer side, at least one row; the canvas is as tall as the axis.
struct CompareLayout: AlignedRows {
    /// The columns: your buffer at the left, the agent's version at the right; a side chosen is its column.
    typealias Column = ThreeWayMerge.Side

    /// Both columns, left to right.
    static let columns: [Column] = [.mine, .theirs]

    /// Lines of each column, zero-based.
    struct Lines: Equatable {
        var mine: Range<Int>
        var theirs: Range<Int>

        func of(_ column: Column) -> Range<Int> {
            column == .mine ? mine : theirs
        }
    }

    /// A run of the axis: lines the same in both columns, or one difference.
    struct Band: Equatable, AxisBand {
        /// The index of the difference the band shows; `nil` for lines the same in both.
        var difference: Int?
        var top: CGFloat
        var height: CGFloat
        var lines: Lines
    }

    private(set) var bands: [Band] = []
    private(set) var height: CGFloat = 0
    /// The band of each difference, by the difference's index.
    private(set) var differenceBands: [Int] = []
    private var mine: ColumnLayout
    private var theirs: ColumnLayout

    init(_ merge: ThreeWayMerge) {
        typealias Dims = MergeEditorMetrics
        var counts = (mine: 0, theirs: 0)
        for segment in merge.segments {
            switch segment {
            case .same(let lines):
                counts.mine += lines.count
                counts.theirs += lines.count
            case .difference(let difference):
                counts.mine += difference.mine.count
                counts.theirs += difference.theirs.count
            }
        }
        mine = ColumnLayout(lineCount: counts.mine)
        theirs = ColumnLayout(lineCount: counts.theirs)
        var y = Dims.bodyPadding
        var next = (mine: 0, theirs: 0)
        for segment in merge.segments {
            let sizes: (mine: Int, theirs: Int)
            var difference: Int?
            switch segment {
            case .same(let lines):
                sizes = (lines.count, lines.count)
            case .difference(let shown):
                sizes = (shown.mine.count, shown.theirs.count)
                difference = differenceBands.count
                differenceBands.append(bands.count)
            }
            let lines = Lines(
                mine: next.mine..<(next.mine + sizes.mine),
                theirs: next.theirs..<(next.theirs + sizes.theirs)
            )
            let rows = max(sizes.mine, sizes.theirs, difference == nil ? 0 : 1)
            guard rows > 0 else { continue }
            mine.lay(lines.mine)
            theirs.lay(lines.theirs)
            let height = CGFloat(rows) * Dims.row
            bands.append(Band(difference: difference, top: y, height: height, lines: lines))
            y += height
            next = (lines.mine.upperBound, lines.theirs.upperBound)
        }
        height = y + Dims.bodyPadding
    }

    func column(_ column: Column) -> ColumnLayout {
        column == .mine ? mine : theirs
    }

    /// The band of a difference.
    func band(ofDifference index: Int) -> Band? {
        differenceBands.indices.contains(index) ? bands[differenceBands[index]] : nil
    }

    /// Top and bottom of a difference's rows in a column; a point where the column has no line of it.
    func span(ofDifference index: Int, in column: Column) -> Range<CGFloat>? {
        guard differenceBands.indices.contains(index) else { return nil }
        return self.column(column).segments[differenceBands[index]]
    }

    /// The axis offset that brings a difference's first rows in both columns to the anchor: the start of its band.
    func offset(revealing difference: Int, viewport: CGFloat) -> CGFloat? {
        band(ofDifference: difference).map { offset(revealing: $0, viewport: viewport) }
    }

    /// The index of the band whose rows of a column hold `y` of them; `nil` above, under or between the rows, and
    /// in a band where the column has none.
    func band(at y: CGFloat, in column: Column) -> Int? {
        let segments = self.column(column).segments
        // The last segment starting at or above `y`.
        var low = 0
        var high = segments.count
        while low < high {
            let middle = (low + high) / 2
            if segments[middle].lowerBound <= y { low = middle + 1 } else { high = middle }
        }
        guard low > 0, segments[low - 1].contains(y) else { return nil }
        return low - 1
    }
}

/// Where the parts of Files' comparison lie across a width: your column's code, the gutter, the agent's column's
/// code.
///
/// The gutter holds, left to right: your side's ✓ 4 off its edge, your line numbers, the ribbons' bend, the agent's
/// numbers, its ✓ 4 off the other edge. A column of numbers is as wide as the longest number, at least
/// ``MergeEditorMetrics/numberSlot``; a wider one widens the gutter, the bend keeps its width.
struct CompareColumns: Equatable {
    typealias Column = CompareLayout.Column

    /// The parts of the gutter, as spans of the canvas's x.
    struct Gutter: Equatable {
        var span: Range<CGFloat>
        var mineButton: Range<CGFloat>
        var mineNumbers: Range<CGFloat>
        var bend: Range<CGFloat>
        var theirsNumbers: Range<CGFloat>
        var theirsButton: Range<CGFloat>

        /// Where a column's ✓ goes.
        func button(of column: Column) -> Range<CGFloat> {
            column == .mine ? mineButton : theirsButton
        }

        /// Where a column's line numbers go, centred.
        func numbers(of column: Column) -> Range<CGFloat> {
            column == .mine ? mineNumbers : theirsNumbers
        }

        /// Where the fill of a column's rows runs on into the gutter: from the gutter's edge at the column to the
        /// bend.
        func rows(of column: Column) -> Range<CGFloat> {
            column == .mine ? span.lowerBound..<bend.lowerBound : bend.upperBound..<span.upperBound
        }
    }

    var width: CGFloat
    /// Width of a column of line numbers.
    var numberWidth: CGFloat

    /// Lays the parts out across `width` for line numbers up to `maxNumber`.
    init(width: CGFloat, maxNumber: Int) {
        self.width = width
        numberWidth = MergeEditorColumns.numberWidth(maxNumber: maxNumber)
    }

    var gutterWidth: CGFloat {
        (MergeEditorMetrics.gutterInset + CompareMetrics.buttonSlot + numberWidth) * 2 + CompareMetrics.bend
    }

    /// Width of your column's code; the agent's takes what rounding leaves.
    private var code: CGFloat {
        max(0, ((width - gutterWidth) / 2).rounded(.down))
    }

    /// Left edge of a column's code.
    func codeX(_ column: Column) -> CGFloat {
        column == .mine ? 0 : code + gutterWidth
    }

    func codeWidth(_ column: Column) -> CGFloat {
        column == .mine ? code : max(0, width - codeX(.theirs))
    }

    var gutter: Gutter {
        typealias Dims = MergeEditorMetrics
        var x = code
        func next(_ width: CGFloat) -> Range<CGFloat> {
            defer { x += width }
            return x..<(x + width)
        }
        x += Dims.gutterInset
        let mineButton = next(CompareMetrics.buttonSlot)
        let mineNumbers = next(numberWidth)
        let bend = next(CompareMetrics.bend)
        let theirsNumbers = next(numberWidth)
        return Gutter(
            span: code..<(code + gutterWidth),
            mineButton: mineButton,
            mineNumbers: mineNumbers,
            bend: bend,
            theirsNumbers: theirsNumbers,
            theirsButton: next(CompareMetrics.buttonSlot)
        )
    }
}
