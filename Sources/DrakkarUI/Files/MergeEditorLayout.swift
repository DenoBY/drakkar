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
    /// Columns: line numbers in 30 (6 of it padding), the code 8 past them, a 44 gutter between columns.
    static let numberColumn: CGFloat = 30
    static let numberPadding: CGFloat = 6
    static let codePadding: CGFloat = 8
    static let gutter: CGFloat = 44
    /// Rows: the editor's 22-point lines, 4 above the first and under the last.
    static let row: CGFloat = FilesMetrics.codeLineHeight
    static let bodyPadding: CGFloat = 4
    /// The bar at the left of a change's code.
    static let bar: CGFloat = 2
    /// The gutters' take and ignore buttons: 18-point squares 2 apart, radius 4.
    static let glyphButton: CGFloat = 18
    static let glyphGap: CGFloat = 2
    /// `×` of a joined conflict: 6 from the right edge of the result's column.
    static let undoInset: CGFloat = 6
    /// A strip of folded unchanged lines: 24 high, the dashes 10 from the words.
    static let foldStrip: CGFloat = 24
    static let foldGap: CGFloat = 10
    /// Characters of room left beside the caret that the code scrolls to.
    static let revealColumns: CGFloat = 4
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
    /// The take buttons and the glyphs of the toolbar buttons: the code font.
    static var glyph: NSFont { FilesFonts.code }
    /// × and the dashes of a fold strip: mono 12.
    static var smallGlyph: NSFont { FilesFonts.codeCaption }
}

/// Where the rows of the Merge… editor go: the lines of the three columns side by side, each change as tall
/// as its longest column (at least one row), and a folded run of unchanged lines as one strip across.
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

    /// A run of rows: unchanged lines, one change, or a strip of folded lines.
    struct Band: Equatable {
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

        var bottom: CGFloat { top + height }
    }

    private(set) var bands: [Band] = []
    /// Height of all the rows with the padding above and below.
    private(set) var height: CGFloat = 0
    /// Top of each line of each column; `nil` while it is folded.
    private var tops: [Column: [CGFloat?]] = [:]

    init(_ model: MergeEditorModel) {
        typealias Dims = MergeEditorMetrics
        tops[.left] = Array(repeating: nil, count: model.left.count)
        tops[.result] = Array(repeating: nil, count: model.result.count)
        tops[.right] = Array(repeating: nil, count: model.right.count)
        var y = Dims.bodyPadding
        let folds = Dictionary(model.folds.map { ($0.gap, $0) }) { first, _ in first }
        for gap in 0...model.changes.count {
            let run = Self.gap(gap, in: model)
            if let fold = folds[gap] {
                let hidden = Lines(left: fold.left, result: fold.result, right: fold.right)
                add(.unchanged, Self.lines(run, upTo: hidden), y: &y)
                bands.append(Band(kind: .fold(gap: gap), top: y, height: Dims.foldStrip, lines: hidden))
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

    /// Top of a line of a column, `nil` while it is folded or past the end.
    func top(of line: Int, in column: Column) -> CGFloat? {
        guard let columnTops = tops[column], columnTops.indices.contains(line) else { return nil }
        return columnTops[line]
    }

    /// The band of a change.
    func band(ofChange index: Int) -> Band? {
        bands.first { $0.kind == .change(index) }
    }

    /// How the result's lines sit in a text that lays them out one under another: how far down the first
    /// one shown starts, the space under each line before the next one shown, and the lines folded away.
    func resultPlacement() -> ResultPlacement {
        var placement = ResultPlacement(firstTop: MergeEditorMetrics.bodyPadding)
        var previous: (line: Int, top: CGFloat)?
        for (line, top) in (tops[.result] ?? []).enumerated() {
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
            for (offset, line) in lines.of(column).enumerated() where tops[column]?.indices.contains(line) == true {
                tops[column]?[line] = y + CGFloat(offset) * MergeEditorMetrics.row
            }
        }
        let height = CGFloat(rows) * MergeEditorMetrics.row
        bands.append(Band(kind: kind, top: y, height: height, lines: lines))
        y += height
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
