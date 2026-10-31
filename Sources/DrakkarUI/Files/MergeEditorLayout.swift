import AppKit
import DrakkarCore
import DrakkarState

/// Sizes of the Merge… editor: the toolbar and column titles follow Interface font size, the columns keep
/// the code's size.
enum MergeEditorMetrics {
    /// The card: as wide as the default window less the dialog margins, 800 high; both shrink with the window.
    static let width: CGFloat = 1376
    static let height: CGFloat = 800
    /// The toolbar over the columns: 40 high, `padding: 0 12px; gap: 8px`.
    static let toolbarHeight = Scale.length(40)
    static let toolbarPadding = Scale.length(12)
    static let toolbarGap = Scale.length(8)
    /// ↑ ↓ and the fold button: 24-point squares; the arrows 14, the fold icon 16.
    static let iconButton: CGFloat = 24
    static let arrowIcon: CGFloat = 14
    static let foldIcon: CGFloat = 16
    /// The toolbar's buttons of non-conflicting changes: 26 high, `padding: 0 8px; gap: 6px`.
    static let toolButtonHeight = Scale.length(26)
    static let toolButtonPadding = Scale.length(8)
    static let toolButtonGap = Scale.length(6)
    /// The icon of Resolve simple: 15 points.
    static let toolIcon: CGFloat = 15
    /// The toolbar's separators: 1 × 18.
    static let separatorHeight = Scale.length(18)
    /// The counter at the right: a 7-point dot 6 before the words.
    static let summaryGap = Scale.length(6)
    /// Column titles: 32 high, `padding: 0 12px 0 10px; gap: 8px`.
    static let headerHeight = Scale.length(32)
    static let headerLeft = Scale.length(10)
    static let headerRight = Scale.length(12)
    static let headerGap = Scale.length(8)
    /// The code 8 past its column's left edge.
    static let codePadding: CGFloat = 8
    /// The gutters between the columns: 168 and 106 wide while the numbers fit 34.
    ///
    /// The left one: a side's buttons in 40 from 4 off its outer edge, the side's line numbers, the ribbons' 44
    /// bend, the result's numbers, the result's change markers in the last 12. The right one: the result's fill
    /// 6 into it, a 22 bend, the side's numbers close to the result, its buttons, 4 to the edge.
    static let gutterInset: CGFloat = 4
    static let gutterButtons: CGFloat = 40
    static let leftBend: CGFloat = 44
    static let rightBend: CGFloat = 22
    static let markerColumn: CGFloat = 12
    static let resultFillInset: CGFloat = 6
    /// The result's change marker: a strip 9 wide in its column, against the gutter's edge.
    static let marker: CGFloat = 9
    /// A column of line numbers: as wide as the longest number, at least 34.
    static let numberSlot: CGFloat = 34
    /// Rows: the editor's 22-point lines, 4 above the first and under the last.
    static let row: CGFloat = FilesMetrics.codeLineHeight
    static let bodyPadding: CGFloat = 4
    /// The rows' buttons, take and ignore in the gutters and `×` of a joined conflict: 18-point squares 2 apart,
    /// radius 4, an icon on 14 stroked 1.2.
    static let rowButton: CGFloat = 18
    static let rowButtonGap: CGFloat = 2
    static let rowIcon: CGFloat = 14
    static let rowIconStroke: CGFloat = 1.2
    /// The ribbons and the dotted outline of a resolved change: a ribbon narrows to a strip 2 high where a column has
    /// no line of the change; the outline's dots are 1-point squares on every third point of the canvas's x.
    static let ribbonStrip: CGFloat = 2
    static let dot: CGFloat = 1
    static let dotStep: CGFloat = 3
    /// `×` of a joined conflict: 6 from the right edge of the result's column.
    static let undoInset: CGFloat = 6
    /// A strip of folded unchanged lines: 24 high, the dashes 10 from the words.
    static let foldStrip: CGFloat = 24
    static let foldGap: CGFloat = 10
    /// Characters of room left beside the caret that the code scrolls to.
    static let revealColumns: CGFloat = 4
    /// Where the columns' rows line up while they scroll, and where a conflict brought into sight stands: a quarter
    /// down the rows on screen.
    static let anchor: CGFloat = 0.25
    /// The scrollers of the code's sideways offset: how long they stay after the code stops, and their fade.
    static let scrollerFadeDelay = Duration.milliseconds(900)
    static let scrollerFade: TimeInterval = 0.4
    /// The `synced file` tag after the folder: 18 high, `padding: 0 6px`, 10 after the title.
    static let tagHeight = Scale.length(18)
    static let tagPadding = Scale.length(6)
    static let accessoryGap = Scale.length(10)
}

/// Fonts of the Merge… editor between the token sizes.
enum MergeEditorFonts {
    /// Line numbers: mono 11.5.
    static var number: NSFont { DesignTokens.Text.code.resized(to: 11.5) }
    /// `»`, `»«` and `«` of the toolbar's buttons: the code font.
    static var glyph: NSFont { FilesFonts.code }
    /// The dashes of a fold strip: mono 12.
    static var smallGlyph: NSFont { FilesFonts.codeCaption }
}

/// One column's rows: its lines one under another from the top, a strip where its unchanged lines fold.
struct ColumnLayout: Equatable {
    /// A strip of the column's folded lines.
    struct Strip: Equatable {
        var gap: Int
        var top: CGFloat
        /// The lines it hides.
        var lines: Range<Int>
    }

    /// Top and bottom of the column's rows in each band of the axis, by the band's index; a band with no line
    /// in the column is a point there, its top and bottom the same.
    private(set) var segments: [Range<CGFloat>] = []
    private(set) var strips: [Strip] = []
    /// Top of each line; `nil` while it is folded.
    private(set) var tops: [CGFloat?]
    /// Bottom of the rows laid out so far.
    private var bottom = MergeEditorMetrics.bodyPadding

    /// Height of the column's rows with the padding above and below.
    var height: CGFloat { bottom + MergeEditorMetrics.bodyPadding }

    init(lineCount: Int) {
        tops = Array(repeating: nil, count: lineCount)
    }

    /// Top of a line, `nil` while it is folded or past the end.
    func top(of line: Int) -> CGFloat? {
        tops.indices.contains(line) ? tops[line] : nil
    }

    /// Which of `count` rows one under another from `top` cross `rect`, by their offset from the first.
    static func rows(_ count: Int, from top: CGFloat, crossing rect: NSRect) -> Range<Int> {
        let row = MergeEditorMetrics.row
        let first = max(0, Int(((rect.minY - top) / row).rounded(.down)))
        let last = min(count, Int(((rect.maxY - top) / row).rounded(.up)))
        return first..<max(first, last)
    }

    /// Puts `lines` one under another under the rows so far, as the column's part of a band.
    mutating func lay(_ lines: Range<Int>) {
        let top = bottom
        for (offset, line) in lines.enumerated() where tops.indices.contains(line) {
            tops[line] = top + CGFloat(offset) * MergeEditorMetrics.row
        }
        bottom += CGFloat(lines.count) * MergeEditorMetrics.row
        segments.append(top..<bottom)
    }

    /// Puts a strip hiding `lines` under the rows so far.
    mutating func fold(_ lines: Range<Int>, gap: Int) {
        let top = bottom
        strips.append(Strip(gap: gap, top: top, lines: lines))
        bottom += MergeEditorMetrics.foldStrip
        segments.append(top..<bottom)
    }
}

/// Where the rows of the Merge… editor go, two ways.
///
/// Each column lays out its own lines one under another, a strip where a run of its unchanged lines is folded
/// (``ColumnLayout``). The axis the rows scroll along lines the three columns up in bands: a run of unchanged
/// lines, a change as tall as its longest column (at least one row), a strip of folded lines; the canvas is as
/// tall as the axis.
struct MergeEditorLayout {
    /// The three columns, left to right.
    enum Column: CaseIterable {
        case left
        case result
        case right
    }

    /// Lines of each column.
    struct Lines: Equatable {
        var left: Range<Int>
        var result: Range<Int>
        var right: Range<Int>

        func of(_ column: Column) -> Range<Int> {
            switch column {
            case .left: left
            case .result: result
            case .right: right
            }
        }
    }

    /// A run of the axis: unchanged lines, one change, or a strip of folded lines.
    struct Band: Equatable, AxisBand {
        enum Kind: Equatable {
            case unchanged
            case change(Int)
            case fold(gap: Int)

            /// The index of the change a change band shows.
            var change: Int? {
                if case .change(let index) = self { index } else { nil }
            }
        }

        var kind: Kind
        var top: CGFloat
        var height: CGFloat
        /// The lines each column shows in the band; for a strip, the lines it hides.
        var lines: Lines
    }

    typealias ColumnLayout = DrakkarUI.ColumnLayout

    private(set) var bands: [Band] = []
    /// Height of the axis: all the bands with the padding above and below.
    private(set) var height: CGFloat = 0
    private var left: ColumnLayout
    private var result: ColumnLayout
    private var right: ColumnLayout

    init(_ model: MergeEditorModel) {
        typealias Dims = MergeEditorMetrics
        left = ColumnLayout(lineCount: model.left.count)
        result = ColumnLayout(lineCount: model.result.count)
        right = ColumnLayout(lineCount: model.right.count)
        var y = Dims.bodyPadding
        let folds = Dictionary(model.folds.map { ($0.gap, $0) }) { first, _ in first }
        for gap in 0...model.changes.count {
            let run = Self.gap(gap, in: model)
            if let fold = folds[gap] {
                let hidden = Lines(left: fold.left, result: fold.result, right: fold.right)
                add(.unchanged, Self.lines(run, upTo: hidden), y: &y)
                bands.append(Band(kind: .fold(gap: gap), top: y, height: Dims.foldStrip, lines: hidden))
                for column in Column.allCases {
                    update(column) { $0.fold(hidden.of(column), gap: gap) }
                }
                y += Dims.foldStrip
                add(.unchanged, Self.lines(run, after: hidden), y: &y)
            } else {
                add(.unchanged, run, y: &y)
            }
            guard gap < model.changes.count else { continue }
            let change = model.changes[gap]
            add(
                .change(gap),
                Lines(left: change.leftRange, result: change.resultRange, right: change.rightRange),
                y: &y
            )
        }
        height = y + Dims.bodyPadding
    }

    /// The rows of one column.
    func column(_ column: Column) -> ColumnLayout {
        switch column {
        case .left: left
        case .result: result
        case .right: right
        }
    }

    /// Top and bottom of a change's rows in a column; a point where the column has no line of it.
    func span(ofChange index: Int, in column: Column) -> Range<CGFloat>? {
        guard let band = bands.firstIndex(where: { $0.kind == .change(index) }) else { return nil }
        return self.column(column).segments[band]
    }

    /// How the result's lines sit in a text that lays them out one under another: how far down the first one
    /// shown starts, the space under a line where a strip of the result's folded lines follows, and the lines
    /// folded away.
    func resultPlacement() -> ResultPlacement {
        var placement = ResultPlacement(firstTop: MergeEditorMetrics.bodyPadding)
        var previous: (line: Int, top: CGFloat)?
        for (line, top) in result.tops.enumerated() {
            guard let top else {
                placement.hidden.insert(line)
                continue
            }
            if let previous {
                let space = top - previous.top - MergeEditorMetrics.row
                if space > 0.5 { placement.spaceAfter[previous.line] = space }
            } else {
                placement.firstTop = top
            }
            previous = (line, top)
        }
        return placement
    }

    /// See ``resultPlacement()``.
    struct ResultPlacement: Equatable {
        var firstTop: CGFloat
        var spaceAfter: [Int: CGFloat] = [:]
        var hidden: IndexSet = []
    }

    private mutating func add(_ kind: Band.Kind, _ lines: Lines, y: inout CGFloat) {
        let isChange = kind != .unchanged
        let rows = max(lines.left.count, lines.result.count, lines.right.count, isChange ? 1 : 0)
        guard rows > 0 else { return }
        for column in Column.allCases {
            update(column) { $0.lay(lines.of(column)) }
        }
        let height = CGFloat(rows) * MergeEditorMetrics.row
        bands.append(Band(kind: kind, top: y, height: height, lines: lines))
        y += height
    }

    private mutating func update(_ column: Column, _ change: (inout ColumnLayout) -> Void) {
        switch column {
        case .left: change(&left)
        case .result: change(&result)
        case .right: change(&right)
        }
    }

    /// The lines of an unchanged run in each column: from the end of the change before to the start of the next.
    private static func gap(_ gap: Int, in model: MergeEditorModel) -> Lines {
        let before = gap > 0 ? model.changes[gap - 1] : nil
        let after = gap < model.changes.count ? model.changes[gap] : nil
        func run(_ end: (MergeEditorModel.Change) -> Range<Int>, _ count: Int) -> Range<Int> {
            let lower = min(before.map { end($0).upperBound } ?? 0, count)
            return lower..<max(lower, min(after.map { end($0).lowerBound } ?? count, count))
        }
        return Lines(
            left: run(\.leftRange, model.left.count),
            result: run(\.resultRange, model.result.count),
            right: run(\.rightRange, model.right.count)
        )
    }

    /// The part of `run` above `fold`.
    private static func lines(_ run: Lines, upTo fold: Lines) -> Lines {
        func part(_ whole: Range<Int>, _ hidden: Range<Int>) -> Range<Int> {
            whole.lowerBound..<max(whole.lowerBound, min(hidden.lowerBound, whole.upperBound))
        }
        return Lines(
            left: part(run.left, fold.left),
            result: part(run.result, fold.result),
            right: part(run.right, fold.right)
        )
    }

    /// The part of `run` under `fold`.
    private static func lines(_ run: Lines, after fold: Lines) -> Lines {
        func part(_ whole: Range<Int>, _ hidden: Range<Int>) -> Range<Int> {
            let lower = min(max(hidden.upperBound, whole.lowerBound), whole.upperBound)
            return lower..<whole.upperBound
        }
        return Lines(
            left: part(run.left, fold.left),
            result: part(run.result, fold.result),
            right: part(run.right, fold.right)
        )
    }
}

// MARK: - Scrolling together

/// A run of an axis that lines columns up: where it runs along the axis.
protocol AxisBand {
    var top: CGFloat { get }
    var height: CGFloat { get }
}

extension AxisBand {
    var bottom: CGFloat { top + height }
}

/// Columns whose rows line up along one axis they scroll along together: the axis runs in bands, and each column
/// lays out its part of every band, a point where it has no line there.
protocol AlignedRows {
    associatedtype Column
    associatedtype Band: AxisBand
    /// The axis's bands, top to bottom.
    var bands: [Band] { get }
    /// Height of the axis: all the bands with the padding above and below.
    var height: CGFloat { get }
    /// The rows of one column, a segment for each band.
    func column(_ column: Column) -> ColumnLayout
}

/// How the columns scroll along the axis: the rows a band of the axis holds at the anchor, a quarter down the rows
/// on screen, are the column's rows of that band, as far into them as the anchor is into the band. Unchanged lines
/// stay side by side; while a band runs taller than a column's part of it, the column waits.
extension AlignedRows {
    /// Where `y` of the axis falls in a column's rows: as far into the column's part of its band as `y` is into the
    /// band, scaled to the part's height; above and under the bands, as far from their ends.
    func columnY(_ y: CGFloat, in column: Column) -> CGFloat {
        let segments = self.column(column).segments
        guard let first = bands.first, let last = segments.last, let lastBand = bands.last else { return y }
        if y < first.top { return segments[0].lowerBound - (first.top - y) }
        if y >= lastBand.bottom { return last.upperBound + (y - lastBand.bottom) }
        // The last band starting at or above `y`.
        var low = 0
        var high = bands.count
        while high - low > 1 {
            let middle = (low + high) / 2
            if bands[middle].top <= y { low = middle } else { high = middle }
        }
        let band = bands[low]
        let segment = segments[low]
        return segment.lowerBound + (y - band.top) * (segment.upperBound - segment.lowerBound) / band.height
    }

    /// The span of the axis whose points fall on `y` of a column's rows: one point, or a whole band where the
    /// column has no rows there.
    func axisSpan(of y: CGFloat, in column: Column) -> ClosedRange<CGFloat> {
        let segments = self.column(column).segments
        guard let firstSegment = segments.first, let lastSegment = segments.last, let first = bands.first,
            let last = bands.last
        else { return y...y }
        func point(_ index: Int) -> CGFloat {
            let segment = segments[index]
            let band = bands[index]
            return band.top + (y - segment.lowerBound) * band.height / (segment.upperBound - segment.lowerBound)
        }
        let lower: CGFloat
        if y < firstSegment.lowerBound {
            lower = first.top - (firstSegment.lowerBound - y)
        } else if let index = segments.firstIndex(where: { $0.upperBound >= y }) {
            lower = segments[index].isEmpty ? bands[index].top : point(index)
        } else {
            lower = last.bottom + (y - lastSegment.upperBound)
        }
        let upper: CGFloat
        if y > lastSegment.upperBound {
            upper = last.bottom + (y - lastSegment.upperBound)
        } else if let index = segments.lastIndex(where: { $0.lowerBound <= y }) {
            upper = segments[index].isEmpty ? bands[index].bottom : point(index)
        } else {
            upper = first.top - (firstSegment.lowerBound - y)
        }
        return lower...max(lower, upper)
    }

    /// How far a column's rows are scrolled while the axis is scrolled to `offset`, `viewport` of it on screen: the
    /// column's rows of the axis's anchor stay at the anchor, within the column's own rows.
    func columnOffset(_ column: Column, at offset: CGFloat, viewport: CGFloat) -> CGFloat {
        let anchor = viewport * MergeEditorMetrics.anchor
        let limit = max(0, self.column(column).height - viewport)
        return min(max(0, columnY(offset + anchor, in: column) - anchor), limit)
    }

    /// The axis offset nearest to `offset` that scrolls a column's rows the least to bring `rows` of them into
    /// sight, their top when they are taller than the viewport; `offset` while they are in sight.
    ///
    /// - Parameters:
    ///   - rows: Top and bottom in the column's rows.
    ///   - column: The column.
    ///   - offset: The axis's offset now.
    ///   - viewport: Height of the rows on screen.
    /// - Returns: The axis's offset, between 0 and the axis's height less the viewport.
    func offset(showing rows: Range<CGFloat>, in column: Column, from offset: CGFloat, viewport: CGFloat) -> CGFloat {
        let current = columnOffset(column, at: offset, viewport: viewport)
        let target: CGFloat
        if rows.lowerBound < current {
            target = rows.lowerBound
        } else if rows.upperBound > current + viewport {
            target = min(rows.lowerBound, rows.upperBound - viewport)
        } else {
            return offset
        }
        let wanted = min(max(0, target), max(0, self.column(column).height - viewport))
        guard wanted != current else { return offset }
        let anchor = viewport * MergeEditorMetrics.anchor
        let span = axisSpan(of: wanted + anchor, in: column)
        // Down, the first point that gets there; up, the last: either way the least the axis moves.
        let axis = (wanted > current ? span.lowerBound : span.upperBound) - anchor
        return min(max(0, axis), max(0, height - viewport))
    }

    /// The axis offset that brings a band's first rows in every column to the anchor: the band's top, where each
    /// column's part of it starts.
    func offset(revealing band: Band, viewport: CGFloat) -> CGFloat {
        min(max(0, band.top - viewport * MergeEditorMetrics.anchor), max(0, height - viewport))
    }
}

extension MergeEditorLayout: AlignedRows {
    /// The axis offset that brings a change's first rows in every column to the anchor: the start of its band.
    func offset(revealing change: Int, viewport: CGFloat) -> CGFloat? {
        guard let band = bands.first(where: { $0.kind == .change(change) }) else { return nil }
        return offset(revealing: band, viewport: viewport)
    }
}

// MARK: - Columns

/// Where the parts of the Merge… editor lie across a width: the left column's code, the left gutter, the
/// result's code, the right gutter and the right column's code.
///
/// The line numbers live in the gutters: the left one holds the left side's buttons and numbers, the ribbons'
/// bend, the result's numbers and its change markers; the right one the result's fill running in, the bend, the
/// right side's numbers and buttons. A column of numbers is as wide as the longest number, at least
/// ``MergeEditorMetrics/numberSlot``; a wider one widens its gutter, the bends keep their widths.
struct MergeEditorColumns: Equatable {
    /// The parts of one gutter, as spans of the canvas's x.
    struct Gutter: Equatable {
        var span: Range<CGFloat>
        /// The side's buttons, at the gutter's outer edge.
        var buttons: Range<CGFloat>
        /// The side's line numbers.
        var numbers: Range<CGFloat>
        /// Where a ribbon bends between the side's rows and the result's.
        var bend: Range<CGFloat>
        /// The result's line numbers; in the left gutter only.
        var resultNumbers: Range<CGFloat>?
        /// The result's change markers, at its edge; in the left gutter only.
        var markers: Range<CGFloat>?
        /// The result's fill running in before the bend; in the right gutter only.
        var resultFill: Range<CGFloat>?
        /// Where the fill of the side's rows runs: from the gutter's edge at the side to the bend.
        var sideRows: Range<CGFloat>
        /// Where the fill of the result's rows runs: from the bend to the gutter's edge at the result.
        var resultRows: Range<CGFloat>
        /// The result's change markers: a strip in their column, against the gutter's edge; in the left gutter
        /// only.
        var markerStrip: Range<CGFloat>? {
            markers.map { ($0.upperBound - 1 - MergeEditorMetrics.marker)..<($0.upperBound - 1) }
        }
    }

    var width: CGFloat
    /// Width of a column of line numbers.
    var numberWidth: CGFloat

    /// Lays the parts out across `width` for line numbers up to `maxNumber`.
    init(width: CGFloat, maxNumber: Int) {
        self.width = width
        numberWidth = Self.numberWidth(maxNumber: maxNumber)
    }

    /// Width of a column of line numbers up to `maxNumber`: as wide as its digits, at least
    /// ``MergeEditorMetrics/numberSlot``.
    static func numberWidth(maxNumber: Int) -> CGFloat {
        let digits = CGFloat(String(max(maxNumber, 1)).count)
        let advance = ("0" as NSString).size(withAttributes: [.font: MergeEditorFonts.number]).width
        return max(MergeEditorMetrics.numberSlot, (digits * advance).rounded(.up))
    }

    private var leftGutterWidth: CGFloat {
        typealias Dims = MergeEditorMetrics
        return Dims.gutterInset + Dims.gutterButtons + numberWidth * 2 + Dims.leftBend + Dims.markerColumn
    }

    private var rightGutterWidth: CGFloat {
        typealias Dims = MergeEditorMetrics
        return Dims.resultFillInset + Dims.rightBend + numberWidth + Dims.gutterButtons + Dims.gutterInset
    }

    /// Width of the left and middle columns' code; the right one takes what rounding leaves.
    private var code: CGFloat {
        max(0, ((width - leftGutterWidth - rightGutterWidth) / 3).rounded(.down))
    }

    /// Left edge of a column's code.
    func codeX(_ column: MergeEditorLayout.Column) -> CGFloat {
        switch column {
        case .left: 0
        case .result: code + leftGutterWidth
        case .right: code * 2 + leftGutterWidth + rightGutterWidth
        }
    }

    func codeWidth(_ column: MergeEditorLayout.Column) -> CGFloat {
        column == .right ? max(0, width - codeX(.right)) : code
    }

    /// The gutter right of the left column (`.left`) or left of the right one (`.right`).
    func gutter(_ side: MergeEditorModel.Side) -> Gutter {
        typealias Dims = MergeEditorMetrics
        let start = side == .left ? code : codeX(.result) + code
        var x = start
        func next(_ width: CGFloat) -> Range<CGFloat> {
            defer { x += width }
            return x..<(x + width)
        }
        switch side {
        case .left:
            x += Dims.gutterInset
            let buttons = next(Dims.gutterButtons)
            let numbers = next(numberWidth)
            let bend = next(Dims.leftBend)
            let resultNumbers = next(numberWidth)
            let end = start + leftGutterWidth
            return Gutter(
                span: start..<end,
                buttons: buttons,
                numbers: numbers,
                bend: bend,
                resultNumbers: resultNumbers,
                markers: next(Dims.markerColumn),
                sideRows: start..<bend.lowerBound,
                resultRows: bend.upperBound..<end
            )
        case .right:
            let resultFill = next(Dims.resultFillInset)
            let bend = next(Dims.rightBend)
            let numbers = next(numberWidth)
            let end = start + rightGutterWidth
            return Gutter(
                span: start..<end,
                buttons: next(Dims.gutterButtons),
                numbers: numbers,
                bend: bend,
                resultFill: resultFill,
                sideRows: bend.upperBound..<end,
                resultRows: start..<bend.lowerBound
            )
        }
    }

    /// Where a column's line numbers go, centred: the left side's and the result's in the left gutter, the right
    /// side's in the right one.
    func numbers(of column: MergeEditorLayout.Column) -> Range<CGFloat> {
        switch column {
        case .left: gutter(.left).numbers
        case .result: gutter(.left).resultNumbers ?? 0..<0
        case .right: gutter(.right).numbers
        }
    }
}
