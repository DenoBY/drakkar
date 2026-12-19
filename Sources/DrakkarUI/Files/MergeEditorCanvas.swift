import AppKit
import DrakkarCore
import DrakkarState

/// The rows: the read-only columns drawn, the result a code view between them, each column's rows one under
/// another; the line numbers in the gutters, the gutters' buttons and each column's fold strips on top.
final class MergeEditorCanvas: FlippedView {
    var onTake: ((MergeEditorModel.Side, Int) -> Void)?
    var onIgnore: ((MergeEditorModel.Side, Int) -> Void)?
    /// `×` on a conflict Resolve simple joined.
    var onUndoMerge: ((Int) -> Void)?
    /// Runs on a click on a strip: its run and what the click opens.
    var onExpand: ((Int, DiffFoldOpening) -> Void)?
    /// Runs when the code moves sideways.
    var onOffset: (() -> Void)?
    /// Runs when the wheel moves the code sideways, not when it moves by itself to follow the caret.
    var onWheelOffset: (() -> Void)?
    let textView = CodeTextView.make()
    /// How far the code of the three columns is scrolled sideways, one offset for all three.
    ///
    /// From 0 up to ``maxOffset``; line numbers, gutters, fold strips and the changes' fills and outlines stay.
    private(set) var offset: CGFloat = 0
    private(set) var rows: MergeEditorLayout
    var model: MergeEditorModel
    let colors: (left: [[SyntaxToken]], right: [[SyntaxToken]])
    let renderer: DiffLineRenderer
    var prepared: [PreparedKey: DiffLineRenderer.Line] = [:]
    /// Changed words of the base lines the result holds in waiting changes, by line, the sides still waiting and
    /// whether a side is taken.
    var baseWords: [BaseWordsKey: [Range<Int>]] = [:]
    /// How each change paints, by its index.
    var looks: [Look] = []
    /// The result's lines that differ from the base.
    var markers: [Marker] = []
    let folded = FoldedParagraphs()
    private var gutterRows: [GutterRow] = []
    /// `×` at the right of the result's column on the first row of each conflict Resolve simple joined, its top
    /// in the result's rows.
    private var undoButtons: [(button: PathButton, top: CGFloat)] = []
    private var strips: [PlacedStrip] = []
    /// How far down the canvas each column's rows are drawn from where its own layout puts them: the axis's offset
    /// less the column's own; 0 for every column while nothing is scrolled.
    private var shifts: [MergeEditorLayout.Column: CGFloat] = [:]
    /// The controls on each column's rows, moved down with them: the left gutter's buttons and the left column's fold
    /// strips, the result's `×` and strips, the right gutter's buttons and the right column's strips.
    private let controls = Dictionary(
        uniqueKeysWithValues: MergeEditorLayout.Column.allCases.map { ($0, RowControls()) }
    )
    private var spacingStyles: [CGFloat: NSParagraphStyle] = [:]
    /// The result's column: the code view inside, wider than it and moved left by the offset; the column's bounds
    /// start the result's shift above its top, which brings the code view down to its rows.
    private let resultClip = FlippedView()
    /// Over the result's code padding while the code is scrolled sideways: text moved past the column's left
    /// edge is cut there, as in the other columns.
    private var resultPadding: DrawingView?
    /// Width of the longest line of the left and right columns.
    private let widestSide: CGFloat
    /// Columns of the result's longest line.
    private var widestResultColumns = 0

    struct PreparedKey: Hashable {
        var side: MergeEditorModel.Side
        var line: Int
        /// How the line's changed words are marked; `nil` when they are not.
        var word: LineHighlight.Style?
    }

    struct BaseWordsKey: Hashable {
        var line: Int
        var left: Bool
        var right: Bool
        var taken: Bool
    }

    /// The buttons of one change in the gutters, on the first row of each side, the tops in the side's rows.
    private struct GutterRow {
        var leftTop: CGFloat
        var rightTop: CGFloat
        var left: [PathButton]
        var right: [PathButton]

        func buttons(_ side: MergeEditorModel.Side) -> [PathButton] {
            side == .left ? left : right
        }

        func top(_ side: MergeEditorModel.Side) -> CGFloat {
            side == .left ? leftTop : rightTop
        }
    }

    /// A fold strip of a column, its top in the column's rows.
    private struct PlacedStrip {
        var strip: FoldStrip
        var column: MergeEditorLayout.Column
        var top: CGFloat
    }

    init(_ model: MergeEditorModel, language: SyntaxLanguage?) {
        self.model = model
        rows = MergeEditorLayout(model)
        let advance = ("0" as NSString).size(withAttributes: [.font: FilesFonts.code]).width
        let renderer = DiffLineRenderer(font: FilesFonts.code, advance: advance)
        self.renderer = renderer
        colors = (Self.colors(model.left, language: language), Self.colors(model.right, language: language))
        let color = Theme.Color.textTerminal.nsColor
        widestSide = (model.left + model.right).reduce(0) { widest, line in
            max(widest, renderer.line(line, color: color, tokens: [], highlights: []).width)
        }
        super.init(frame: .zero)
        restyle()
        textView.isHorizontallyResizable = false
        textView.isVerticallyResizable = false
        textView.autoresizingMask = []
        textView.clipsToBounds = true
        textView.textContainerInset = NSSize(width: MergeEditorMetrics.codePadding, height: 0)
        textView.textContentStorage?.delegate = folded
        // The result's rows under its text, in the code view's coordinates, on the part of the view the column shows.
        textView.underlay = { [weak self] rect in
            guard let self else { return }
            drawResultBands(in: rect, left: shift, width: resultClip.bounds.width, words: true)
        }
        resultClip.autoresizingMask = []
        resultClip.clipsToBounds = true
        resultClip.addSubview(textView)
        let padding = DrawingView { [weak self] rect in self?.drawResultPadding(in: rect) }
        padding.isHidden = true
        // AppKit hands it a dirty rect past its bounds, over the text.
        padding.clipsToBounds = true
        resultClip.addSubview(padding)
        resultPadding = padding
        addSubview(resultClip)
        for column in MergeEditorLayout.Column.allCases {
            controls[column].map(addSubview)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    var columns: MergeEditorColumns {
        MergeEditorColumns(width: bounds.width, maxNumber: max(model.left.count, model.result.count, model.right.count))
    }

    /// How far down the canvas a column's rows are drawn from where its own layout puts them.
    func rowShift(_ column: MergeEditorLayout.Column) -> CGFloat {
        shifts[column] ?? 0
    }

    /// Where on the canvas the result's rows of a change start.
    func resultTop(ofChange index: Int) -> CGFloat? {
        rows.span(ofChange: index, in: .result).map { $0.lowerBound + rowShift(.result) }
    }

    /// Top and bottom of the result's lines that `range` of its text runs over, in the result's rows; `nil` when
    /// one of them is folded.
    func resultRows(of range: NSRange) -> Range<CGFloat>? {
        let layout = rows.column(.result)
        guard let top = layout.top(of: resultLine(at: range.location)),
            let bottom = layout.top(of: resultLine(at: NSMaxRange(range)))
        else { return nil }
        return top..<(bottom + MergeEditorMetrics.row)
    }

    /// The result's line holding a text offset.
    private func resultLine(at offset: Int) -> Int {
        let starts = folded.starts
        var low = 0
        var high = starts.count
        while high - low > 1 {
            let middle = (low + high) / 2
            if starts[middle] <= offset { low = middle } else { high = middle }
        }
        return low
    }

    /// Moves each column's rows to where the axis on screen puts them; when one moves, redraws the rows on screen
    /// and brings the result's code view and the controls along.
    func follow() {
        guard updateShifts() else { return }
        placeRows()
    }

    /// Works out each column's shift for the rows on screen and redraws them when one changed; false when none did.
    private func updateShifts() -> Bool {
        guard let clip = superview as? NSClipView else { return false }
        let visible = clip.bounds
        let scale = window?.backingScaleFactor ?? 2
        var wanted: [MergeEditorLayout.Column: CGFloat] = [:]
        for column in MergeEditorLayout.Column.allCases {
            let shift = visible.minY - rows.columnOffset(column, at: visible.minY, viewport: visible.height)
            // On whole pixels, so the code stays sharp.
            wanted[column] = (shift * scale).rounded() / scale
        }
        guard wanted != shifts else { return false }
        shifts = wanted
        // The rows drawn ahead of the scroll moved too.
        setNeedsDisplay(visibleRect.union(preparedContentRect))
        return true
    }

    /// Puts the result's code view and each column's controls on the column's rows.
    private func placeRows() {
        // The result's column moves what it shows, not the code view: TextKit 2 lays its viewport out anew, several
        // times slower, when the view itself moves.
        resultClip.setBoundsOrigin(NSPoint(x: 0, y: -rowShift(.result)))
        for (column, layer) in controls {
            layer.frame = NSRect(x: 0, y: rowShift(column), width: bounds.width, height: bounds.height)
        }
    }

    /// The furthest the code scrolls sideways: the longest line of the three columns, with the code's padding on
    /// both sides, past the narrowest column; 0 when every line fits.
    var maxOffset: CGFloat {
        let columns = columns
        let shown = min(columns.codeWidth(.left), columns.codeWidth(.result), columns.codeWidth(.right))
        // The bands run under the vertical scroller to the edge; the end of a line scrolls clear of it.
        let padding = MergeEditorMetrics.codePadding * 2 + ScrollerMetrics.strip
        return max(0, ceil(max(widestSide, widestResult)) + padding - shown)
    }

    /// Width of the result's longest line.
    ///
    /// TextKit 2 lays out only the lines near the visible ones, so the longest line is counted in columns; a
    /// laid-out line wider than its columns, such as one with CJK or emoji, widens it.
    private var widestResult: CGFloat {
        let counted = CGFloat(widestResultColumns) * CodeTextView.columnWidth
        return max(counted, textView.textLayoutManager?.usageBoundsForTextContainer.maxX ?? 0)
    }

    /// The offset as drawn: on whole pixels, so the code stays sharp.
    var shift: CGFloat {
        let scale = window?.backingScaleFactor ?? 2
        return (offset * scale).rounded() / scale
    }

    /// Scrolls the code of the three columns sideways to `x`, kept between 0 and ``maxOffset``.
    func scroll(toOffset x: CGFloat) {
        guard setOffset(x) else { return }
        needsLayout = true
    }

    /// Scrolls the code sideways the least that shows `span` with a few characters' room, when it is past an edge.
    ///
    /// - Parameter span: Points from the left edge of a column's code at no offset; the result's code view
    ///   counts the same way. Its start wins when it is wider than the column.
    func reveal(_ span: Range<CGFloat>) {
        typealias Dims = MergeEditorMetrics
        let room = CodeTextView.columnWidth * Dims.revealColumns
        let shown = columns.codeWidth(.result)
        if span.lowerBound < offset + Dims.codePadding {
            scroll(toOffset: span.lowerBound - Dims.codePadding - room)
        } else if span.upperBound > offset + shown - Dims.codePadding {
            let end = span.upperBound + Dims.codePadding + room - shown
            scroll(toOffset: min(end, span.lowerBound - Dims.codePadding - room))
        }
    }

    /// Sets the offset, kept between 0 and ``maxOffset``, and redraws the code; false when it stays.
    @discardableResult
    private func setOffset(_ x: CGFloat) -> Bool {
        let clamped = min(max(0, x), maxOffset)
        guard clamped != offset else { return false }
        offset = clamped
        needsDisplay = true
        textView.needsDisplay = true
        resultPadding?.needsDisplay = true
        onOffset?()
        return true
    }

    func show(_ model: MergeEditorModel) {
        self.model = model
        rows = MergeEditorLayout(model)
        restyle()
        place(rows.resultPlacement())
        makeControls()
        needsLayout = true
        needsDisplay = true
        textView.needsDisplay = true
        resultPadding?.needsDisplay = true
    }

    /// Works out how each change paints and which of the result's lines carry a marker.
    private func restyle() {
        looks = model.changes.indices.map { Look(model.changes[$0], isCurrent: $0 == model.currentConflict) }
        let starts = Set(model.changes.compactMap { $0.resultRange.isEmpty ? nil : $0.resultRange.lowerBound })
        let lines = model.resultMarkers
        markers = lines.indices.compactMap { line in
            lines[line].map { marker in
                Marker(
                    line: line,
                    color: Self.color(of: marker),
                    rises: starts.contains(line) && (line == 0 || lines[line - 1] == nil)
                )
            }
        }
    }

    private static func color(of marker: MergeEditorModel.ResultMarker) -> RGBA {
        switch marker {
        case .merged: Theme.Color.mergeMarkerMerged
        case .changed: Theme.Color.mergeMarkerChange
        case .added: Theme.Color.mergeMarkerAdd
        }
    }

    /// Redraws what follows the caret beside the result's text: the caret line's band under the padding.
    func caretMoved() {
        resultPadding?.needsDisplay = true
    }

    private static func colors(_ lines: [String], language: SyntaxLanguage?) -> [[SyntaxToken]] {
        language.map { DiffSyntaxColors.highlight(lines, language: $0) } ?? []
    }

    // MARK: The result's lines

    /// Puts the result's lines on their rows: the first one down to its row, space under a line where the other
    /// columns run longer or a strip sits, folded lines out of the layout.
    private func place(_ placement: MergeEditorLayout.ResultPlacement) {
        if textView.textContainerInset.height != placement.firstTop {
            textView.textContainerInset = NSSize(width: MergeEditorMetrics.codePadding, height: placement.firstTop)
        }
        guard let storage = textView.textStorage else { return }
        let lines = LineIndex(storage.string)
        widestResultColumns = lines.widestColumns
        space(placement.spaceAfter, in: storage, lines: lines)
        folded.starts = lines.starts
        guard folded.hidden != placement.hidden else { return }
        folded.hidden = placement.hidden
        if let layoutManager = textView.textLayoutManager {
            layoutManager.invalidateLayout(for: layoutManager.documentRange)
            layoutManager.textViewportLayoutController.layoutViewport()
        }
    }

    /// Sets the paragraph spacing of the lines whose space under them changed.
    private func space(_ wanted: [Int: CGFloat], in storage: NSTextStorage, lines: LineIndex) {
        let length = storage.length
        var current: [Int: CGFloat] = [:]
        storage.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: length)) { value, range, _ in
            guard let style = value as? NSParagraphStyle, style.paragraphSpacing > 0, range.length > 0 else { return }
            for line in lines.line(of: range.location)...lines.line(of: NSMaxRange(range) - 1) {
                current[line] = style.paragraphSpacing
            }
        }
        let changed = Set(current.keys).union(wanted.keys).filter { current[$0] != wanted[$0] }
        guard !changed.isEmpty else { return }
        storage.beginEditing()
        for line in changed where line < lines.lineCount {
            let start = lines.starts[line]
            let end = line + 1 < lines.lineCount ? lines.starts[line + 1] : length
            guard end > start else { continue }
            storage.addAttribute(
                .paragraphStyle,
                value: spacingStyle(wanted[line] ?? 0),
                range: NSRange(location: start, length: end - start)
            )
        }
        storage.endEditing()
    }

    private func spacingStyle(_ spacing: CGFloat) -> NSParagraphStyle {
        if let style = spacingStyles[spacing] { return style }
        let base = CodeTextView.baseAttributes[.paragraphStyle] as? NSParagraphStyle ?? .default
        let style = (base.mutableCopy() as? NSMutableParagraphStyle) ?? NSMutableParagraphStyle()
        style.paragraphSpacing = spacing
        spacingStyles[spacing] = style
        return style
    }

    // MARK: Controls

    private func makeControls() {
        gutterRows.forEach { ($0.left + $0.right).forEach { $0.removeFromSuperview() } }
        strips.forEach { $0.strip.removeFromSuperview() }
        undoButtons.forEach { $0.button.removeFromSuperview() }
        gutterRows = []
        strips = []
        undoButtons = []
        let left = rows.column(.left).segments
        let result = rows.column(.result).segments
        let right = rows.column(.right).segments
        for (place, band) in rows.bands.enumerated() {
            guard let index = band.kind.change else { continue }
            gutterRows.append(gutterRow(for: index, leftTop: left[place].lowerBound, rightTop: right[place].lowerBound))
            guard model.changes[index].isMerged else { continue }
            let undo = PathButton.mergeRow(MergeIcon.ignore, color: Theme.Color.textMuted, fillsOnHover: false)
            undo.toolTip = "Undo Resolve simple"
            undo.onPress = { [weak self] in self?.onUndoMerge?(index) }
            controls[.result]?.addSubview(undo)
            undoButtons.append((undo, result[place].lowerBound))
        }
        let sides = Dictionary(model.folds.map { ($0.gap, $0.sides) }) { first, _ in first }
        for column in MergeEditorLayout.Column.allCases {
            for fold in rows.column(column).strips {
                let strip = FoldStrip(
                    fold: DiffFold(
                        gap: fold.gap,
                        hiddenCount: fold.lines.count,
                        canExpand: true,
                        sides: (sides[fold.gap] ?? [.above, .below]).map { $0 == .above ? .above : .below },
                        opensWithReturn: false
                    ),
                    // The three strips of a run open the same lines: VoiceOver gets one.
                    isAccessible: column == .result
                )
                strip.onOpen = { [weak self] opening in self?.onExpand?(fold.gap, opening) }
                controls[column]?.addSubview(strip)
                strips.append(PlacedStrip(strip: strip, column: column, top: fold.top))
            }
        }
    }

    /// `× »` in the left gutter and `« ×` in the right one, for what each side can still do; the side a half-taken
    /// conflict waits on appends instead of `»` or `«`.
    private func gutterRow(for index: Int, leftTop: CGFloat, rightTop: CGFloat) -> GutterRow {
        let change = model.changes[index]
        func buttons(_ side: MergeEditorModel.Side) -> [PathButton] {
            change.gutterActions(of: side).map { action in
                let button: PathButton
                switch action {
                case .take, .append:
                    let appends = action == .append
                    let icon =
                        switch side {
                        case .left: appends ? MergeIcon.appendLeft : MergeIcon.takeLeft
                        case .right: appends ? MergeIcon.appendRight : MergeIcon.takeRight
                        }
                    button = PathButton.mergeRow(icon)
                    button.toolTip = appends ? "Append to Result" : "Accept into Result"
                    button.onPress = { [weak self] in self?.onTake?(side, index) }
                case .ignore:
                    button = PathButton.mergeRow(MergeIcon.ignore)
                    button.toolTip = "Ignore"
                    button.onPress = { [weak self] in self?.onIgnore?(side, index) }
                }
                return button
            }
        }
        let row = GutterRow(leftTop: leftTop, rightTop: rightTop, left: buttons(.left), right: buttons(.right))
        row.left.forEach { controls[.left]?.addSubview($0) }
        row.right.forEach { controls[.right]?.addSubview($0) }
        return row
    }

    override func layout() {
        super.layout()
        typealias Dims = MergeEditorMetrics
        let columns = columns
        // A new width or text may leave less room to scroll.
        setOffset(offset)
        // New rows or a new height on screen may move the columns.
        let moved = updateShifts()
        resultClip.frame = NSRect(
            x: columns.codeX(.result),
            y: 0,
            width: columns.codeWidth(.result),
            height: bounds.height
        )
        textView.frame = NSRect(x: -shift, y: 0, width: columns.codeWidth(.result) + maxOffset, height: bounds.height)
        // In the code view's rows, so the caret line's band and the changes' fills and outlines under it line up.
        resultPadding?.frame = NSRect(x: 0, y: 0, width: Dims.codePadding, height: bounds.height)
        resultPadding?.isHidden = shift == 0
        placeRows()
        if moved { textView.textLayoutManager?.textViewportLayoutController.layoutViewport() }
        // The controls ride on their column's rows: placed where the column's own layout puts the rows.
        let buttonTop = (Dims.row - Dims.rowButton) / 2
        for row in gutterRows {
            // Pressed against the side's numbers: the left buttons end where the slot ends, the right start there.
            for side in [MergeEditorModel.Side.left, .right] {
                let slot = columns.gutter(side).buttons
                let count = CGFloat(row.buttons(side).count)
                let total = count * Dims.rowButton + max(0, count - 1) * Dims.rowButtonGap
                var x = side == .left ? slot.upperBound - total : slot.lowerBound
                let y = row.top(side) + buttonTop
                for button in row.buttons(side) {
                    button.frame = NSRect(x: x, y: y, width: Dims.rowButton, height: Dims.rowButton)
                    x += Dims.rowButton + Dims.rowButtonGap
                }
            }
        }
        for placed in strips {
            placed.strip.frame = NSRect(
                x: columns.codeX(placed.column),
                y: placed.top,
                width: columns.codeWidth(placed.column),
                height: Dims.foldStrip
            )
        }
        // Over the result's column, not its code view: the code scrolls sideways under it.
        for (button, top) in undoButtons {
            button.frame = NSRect(
                x: columns.codeX(.result) + columns.codeWidth(.result) - Dims.undoInset - Dims.rowButton,
                y: top + buttonTop,
                width: Dims.rowButton,
                height: Dims.rowButton
            )
        }
    }

    // MARK: Scrolling

    /// Where a gesture goes: the code sideways or the rows up and down.
    private enum WheelTarget {
        case code
        case rows
    }

    private var wheelTarget: WheelTarget?

    // A gesture that starts mostly sideways moves the code while there is room to, any other one the rows; it
    // keeps the direction it started with, momentum included.
    override func scrollWheel(with event: NSEvent) {
        if event.phase.contains(.began) || event.phase.contains(.mayBegin)
            || (event.phase.isEmpty && event.momentumPhase.isEmpty)
        {
            wheelTarget = nil
        }
        let deltaX = event.scrollingDeltaX
        let deltaY = event.scrollingDeltaY
        if wheelTarget == nil, deltaX != 0 || deltaY != 0 {
            wheelTarget = abs(deltaX) > abs(deltaY) && maxOffset > 0 ? .code : .rows
        }
        guard wheelTarget == .code else { return super.scrollWheel(with: event) }
        let step = event.hasPreciseScrollingDeltas ? deltaX : deltaX * MergeEditorMetrics.row
        scroll(toOffset: offset - step)
        onWheelOffset?()
    }

}

/// Keeps the result's folded lines out of the code view's layout: TextKit 2 skips a paragraph its content
/// manager's delegate declines.
nonisolated final class FoldedParagraphs: NSObject, NSTextContentStorageDelegate {
    /// The folded lines, zero-based.
    var hidden = IndexSet()
    /// UTF-16 offset where each line of the text starts.
    var starts: [Int] = [0]

    func textContentManager(
        _ textContentManager: NSTextContentManager,
        shouldEnumerate textElement: NSTextElement,
        options: NSTextContentManager.EnumerationOptions
    ) -> Bool {
        guard !hidden.isEmpty, let range = textElement.elementRange else { return true }
        let offset = textContentManager.offset(from: textContentManager.documentRange.location, to: range.location)
        var low = 0
        var high = starts.count
        while low < high {
            let middle = (low + high) / 2
            if starts[middle] <= offset { low = middle + 1 } else { high = middle }
        }
        return !hidden.contains(max(0, low - 1))
    }
}
