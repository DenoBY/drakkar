import AppKit
import DrakkarCore
import DrakkarState

extension MergeEditorCanvas {
    /// How a side of a change runs through its gutter.
    enum Ribbon {
        /// The side waits: its rows, the result's and the bend between them filled.
        case open
        /// The side of a conflict still waiting after the other was taken: a faint fill, no strip where a column
        /// has no line.
        case pending
        /// Resolved: a dotted outline.
        case outline
    }

    /// How a change paints its rows: each side's ribbon, the fill of waiting rows by the change's type, the
    /// outline's colour and how its changed words are marked.
    struct Look {
        /// The ribbon of each side; `nil` where the side kept the base, or was taken while the other waits.
        var left: Ribbon?
        var right: Ribbon?
        /// The fill of waiting rows: green added, blue modified, grey deleted, red a conflict, stronger the current.
        var fill: RGBA
        /// The fill of the result's rows; `nil` once the change is resolved.
        var resultFill: RGBA?
        /// Whether one side of a conflict is taken while the other waits.
        var isHalf: Bool
        /// The outline's colour over the code's background: the marker's tone, purple for a join.
        var outline: RGBA
        var word: LineHighlight.Style

        init(_ change: MergeEditorModel.Change, isCurrent: Bool) {
            func ribbon(_ side: MergeEditorModel.Side) -> Ribbon? {
                guard change.kind.changes(side) else { return nil }
                if let waiting = change.waitingSide { return waiting == side ? .pending : nil }
                return !change.isResolved && change.state(of: side) == .open ? .open : .outline
            }
            left = ribbon(.left)
            right = ribbon(.right)
            isHalf = change.waitingSide != nil
            let palette = MergePalette(change.type, isCurrent: isCurrent)
            fill = palette.fill
            resultFill = isHalf ? Theme.Color.mergeConflictPendingFill : change.isResolved ? nil : fill
            outline = (change.isMerged ? Theme.Color.mergeMarkerMerged : palette.tone).over(Theme.Color.surfaceTerminal)
            word = change.kind.isConflict ? .conflictWord : .changeWord
        }

        func ribbon(_ side: MergeEditorModel.Side) -> Ribbon? {
            side == .left ? left : right
        }

        /// The fill of a side's rows: by type while the side waits, faint while it waits on the taken one.
        func fill(of side: MergeEditorModel.Side) -> RGBA? {
            switch ribbon(side) {
            case .open: fill
            case .pending: Theme.Color.mergeConflictPendingFill
            case .outline, nil: nil
            }
        }

        /// Whether the result's rows are filled in the gutter of `side`: its ribbon waits; in the left gutter, where
        /// the result's numbers are, also while a half-taken conflict waits on either side.
        func fillsResult(in side: MergeEditorModel.Side) -> Bool {
            switch ribbon(side) {
            case .open, .pending: true
            case .outline, nil: side == .left && isHalf
            }
        }

        /// What a side's rows get in its column.
        func paint(of side: MergeEditorModel.Side) -> RowPaint {
            RowPaint(
                fill: fill(of: side),
                strip: ribbon(side) == .open,
                outline: ribbon(side) == .outline ? outline : nil
            )
        }

        /// What the result's rows get in its column: the strip while a side waits by its type, the outline once a
        /// side is settled.
        var resultPaint: RowPaint {
            RowPaint(
                fill: resultFill,
                strip: left == .open || right == .open,
                outline: left == .outline || right == .outline ? outline : nil
            )
        }

        /// Whether the result's changed words are marked: the change waits and no side is taken.
        var marksResultWords: Bool { resultFill != nil && !isHalf }
    }

    /// What a change's rows get in one column.
    struct RowPaint {
        /// The rows' fill; `nil` for none.
        var fill: RGBA?
        /// Whether a column with no line of the change gets a strip of the fill where its lines would go.
        var strip: Bool
        /// The dotted outline's colour; `nil` for none.
        var outline: RGBA?
    }

    /// A result line that differs from the base.
    struct Marker {
        var line: Int
        var color: RGBA
        /// Whether the marker reaches a point above the line, over the outline of the change it starts.
        var rises: Bool
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        Theme.Color.surfaceTerminal.nsColor.setFill()
        dirtyRect.fill()
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let columns = columns
        let changes = changeRows(crossing: dirtyRect)
        drawGutters(changes, columns: columns, in: dirtyRect, context: context)
        drawMarkers(columns: columns, in: dirtyRect, context: context)
        drawRibbons(changes, columns: columns, context: context)
        drawSide(.left, columns: columns, in: dirtyRect, context: context)
        drawSide(.right, columns: columns, in: dirtyRect, context: context)
        for column in MergeEditorLayout.Column.allCases {
            drawNumbers(of: column, columns: columns, in: dirtyRect)
        }
    }

    /// A change's rows in each column, where the canvas draws them.
    private struct ChangeRows {
        var index: Int
        var left: Range<CGFloat>
        var result: Range<CGFloat>
        var right: Range<CGFloat>

        func of(_ side: MergeEditorModel.Side) -> Range<CGFloat> {
            side == .left ? left : right
        }
    }

    /// The changes with rows in some column near `rect`: a strip on a border just past it counts.
    private func changeRows(crossing rect: NSRect) -> [ChangeRows] {
        let segments = MergeEditorLayout.Column.allCases.map { column in
            (rows.column(column).segments, rowShift(column))
        }
        var changes: [ChangeRows] = []
        for (place, band) in rows.bands.enumerated() {
            guard let index = band.kind.change, looks.indices.contains(index) else { continue }
            let spans = segments.map { segments, shift in
                (segments[place].lowerBound + shift)..<(segments[place].upperBound + shift)
            }
            let top = spans.map(\.lowerBound).min() ?? 0
            let bottom = spans.map(\.upperBound).max() ?? 0
            let reach = MergeEditorMetrics.ribbonStrip
            guard bottom + reach >= rect.minY, top - reach <= rect.maxY else { continue }
            changes.append(ChangeRows(index: index, left: spans[0], result: spans[1], right: spans[2]))
        }
        return changes
    }

    /// The bands of the axis whose rows of `column` cross `rect`, each with the top and bottom of those rows
    /// `shift` down from the column's own layout; strips of folded lines left out.
    ///
    /// A strip or a dotted line on a border just past `rect` counts.
    private func bands(
        of column: MergeEditorLayout.Column,
        crossing rect: NSRect,
        shift: CGFloat
    ) -> [(band: MergeEditorLayout.Band, span: Range<CGFloat>)] {
        zip(rows.bands, rows.column(column).segments).compactMap { band, segment in
            if case .fold = band.kind { return nil }
            let span = (segment.lowerBound + shift)..<(segment.upperBound + shift)
            let reach = MergeEditorMetrics.ribbonStrip
            return span.upperBound + reach >= rect.minY && span.lowerBound - reach <= rect.maxY ? (band, span) : nil
        }
    }

    /// The gutters between the columns: a chrome band, the fills of waiting rows running through it, its edges
    /// wherever no fill reaches them.
    private func drawGutters(
        _ changes: [ChangeRows],
        columns: MergeEditorColumns,
        in rect: NSRect,
        context: CGContext
    ) {
        for side in [MergeEditorModel.Side.left, .right] {
            let gutter = columns.gutter(side)
            Theme.Color.surfaceChrome.nsColor.setFill()
            NSRect(
                x: gutter.span.lowerBound,
                y: rect.minY,
                width: gutter.span.upperBound - gutter.span.lowerBound,
                height: rect.height
            )
            .fill()
            let fills = changes.flatMap { gutterFills(of: $0, in: gutter, on: side) }
            for fill in fills {
                fill.color.nsColor.setFill()
                fill.rect.fill()
            }
            var edges: [CGRect] = []
            for x in [gutter.span.lowerBound, gutter.span.upperBound - 1] {
                let covered = fills.filter { $0.rect.minX <= x && $0.rect.maxX >= x + 1 }.map {
                    $0.rect.minY..<$0.rect.maxY
                }
                for part in MergeRibbon.uncovered(rect.minY..<rect.maxY, by: covered) {
                    edges.append(CGRect(x: x, y: part.lowerBound, width: 1, height: part.upperBound - part.lowerBound))
                }
            }
            context.setFillColor(Theme.Color.borderDivider.nsColor.cgColor)
            context.fill(edges)
        }
    }

    /// The fills of a change's rows in the gutter of `side`: the side's rows from its edge to the bend, the result's
    /// from the bend to its edge; where a waiting ribbon's column has no line, a strip on the border.
    private func gutterFills(
        of change: ChangeRows,
        in gutter: MergeEditorColumns.Gutter,
        on side: MergeEditorModel.Side
    ) -> [(rect: NSRect, color: RGBA)] {
        let look = looks[change.index]
        let opens = look.ribbon(side) == .open
        var fills: [(rect: NSRect, color: RGBA)] = []
        func add(_ rows: Range<CGFloat>, across x: Range<CGFloat>, _ color: RGBA) {
            if !rows.isEmpty {
                let width = x.upperBound - x.lowerBound
                fills.append((NSRect(x: x.lowerBound, y: rows.lowerBound, width: width, height: rows.length), color))
            } else if opens {
                fills.append((MergeRibbon.insertion(at: rows.lowerBound, across: x), color))
            }
        }
        if let fill = look.fill(of: side) { add(change.of(side), across: gutter.sideRows, fill) }
        if look.fillsResult(in: side), let fill = look.resultFill {
            add(change.result, across: gutter.resultRows, fill)
        }
        return fills
    }

    /// The bends of the gutters: a waiting ribbon filled between the side's rows and the result's, a resolved
    /// change's dotted edges.
    private func drawRibbons(_ changes: [ChangeRows], columns: MergeEditorColumns, context: CGContext) {
        for change in changes {
            let look = looks[change.index]
            for side in [MergeEditorModel.Side.left, .right] {
                guard let ribbon = look.ribbon(side) else { continue }
                let gutter = columns.gutter(side)
                // A ribbon runs left to right: from the side's rows to the result's in the left gutter, back in the
                // right one.
                let (start, end) = side == .left ? (change.left, change.result) : (change.result, change.right)
                switch ribbon {
                case .open, .pending:
                    guard let fill = look.fill(of: side) else { continue }
                    context.addPath(MergeRibbon.band(across: gutter.bend, from: start, to: end))
                    context.setFillColor(fill.nsColor.cgColor)
                    context.fillPath()
                case .outline:
                    var borders = [(start.lowerBound, end.lowerBound)]
                    if !start.isEmpty || !end.isEmpty { borders.append((start.upperBound, end.upperBound)) }
                    for (from, to) in borders {
                        let edge = MergeRibbon.edge(through: gutter.span, bend: gutter.bend, from: from, to: to)
                        MergeRibbon.draw(edge, color: look.outline, in: context)
                    }
                }
            }
        }
    }

    /// A change's rows across a column: their fill, a strip where the column has no line of a waiting change, the
    /// dotted outline on their borders.
    ///
    /// - Parameters:
    ///   - rows: Top and bottom of the change's rows, a point where the column has none.
    ///   - x: Where the column runs, in the view drawn in.
    ///   - canvasX: Where `x` starts on the canvas, which sets the grid of dots.
    ///   - paint: What the rows get.
    ///   - context: The context drawn in.
    private func drawRows(
        _ rows: Range<CGFloat>,
        across x: Range<CGFloat>,
        canvasX: CGFloat,
        paint: RowPaint,
        context: CGContext
    ) {
        if let fill = paint.fill {
            context.setFillColor(fill.nsColor.cgColor)
            if !rows.isEmpty {
                context.fill(CGRect(x: x.lowerBound, y: rows.lowerBound, width: x.length, height: rows.length))
            } else if paint.strip {
                context.fill(MergeRibbon.insertion(at: rows.lowerBound, across: x))
            }
        }
        guard let outline = paint.outline else { return }
        let borders = rows.isEmpty ? [rows.lowerBound] : [rows.lowerBound, rows.upperBound]
        MergeRibbon.drawDots(on: borders, across: x, canvasX: canvasX, color: outline, in: context)
    }

    private func drawSide(
        _ side: MergeEditorModel.Side,
        columns: MergeEditorColumns,
        in rect: NSRect,
        context: CGContext
    ) {
        typealias Dims = MergeEditorMetrics
        let column: MergeEditorLayout.Column = side == .left ? .left : .right
        let codeX = columns.codeX(column)
        let codeWidth = columns.codeWidth(column)
        let textX = codeX + Dims.codePadding
        for (band, span) in bands(of: column, crossing: rect, shift: rowShift(column)) {
            let index = band.kind.change.flatMap { looks.indices.contains($0) ? $0 : nil }
            let look = index.map { looks[$0] }
            let fill = look?.fill(of: side)
            if let look {
                let across = codeX..<(codeX + codeWidth)
                drawRows(span, across: across, canvasX: codeX, paint: look.paint(of: side), context: context)
            }
            let lines = band.lines.of(column)
            for offset in ColumnLayout.rows(lines.count, from: span.lowerBound, crossing: rect) {
                let line = lines.lowerBound + offset
                let top = span.lowerBound + CGFloat(offset) * Dims.row
                let key = PreparedKey(side: side, line: line, word: fill == nil ? nil : look?.word)
                // The words only for a line not drawn before: rows redraw on every step while the columns part.
                let prepared =
                    self.prepared[key]
                    ?? prepare(key, words: index.map { model.changes[$0].changedWords(of: side, line: offset) } ?? [])
                context.saveGState()
                context.clip(to: CGRect(x: textX, y: top, width: max(0, codeX + codeWidth - textX), height: Dims.row))
                renderer.draw(
                    prepared,
                    x: textX - shift,
                    row: top..<(top + Dims.row),
                    baseline: CodeTextView.centredBaseline,
                    in: context
                )
                context.restoreGState()
            }
        }
    }

    private func prepare(_ key: PreparedKey, words: [Range<Int>]) -> DiffLineRenderer.Line {
        let lines = key.side == .left ? model.left : model.right
        let tokens = key.side == .left ? colors.left : colors.right
        let line = renderer.line(
            lines.indices.contains(key.line) ? lines[key.line] : "",
            color: Theme.Color.textTerminal.nsColor,
            tokens: tokens.indices.contains(key.line) ? tokens[key.line] : [],
            highlights: key.word.map { style in words.map { LineHighlight(range: $0, style: style) } } ?? []
        )
        prepared[key] = line
        return line
    }

    /// The result's change markers in the left gutter, against its edge: one strip down lines in a row, reaching a
    /// point above a change's first line to meet its outline.
    private func drawMarkers(columns: MergeEditorColumns, in rect: NSRect, context: CGContext) {
        guard let strip = columns.gutter(.left).markerStrip else { return }
        let layout = rows.column(.result)
        let shift = rowShift(.result)
        for marker in markers {
            let rise = marker.rises ? MergeEditorMetrics.dot : 0
            guard let top = layout.top(of: marker.line).map({ $0 + shift - rise }) else { continue }
            let bottom = top + MergeEditorMetrics.row + rise
            guard bottom >= rect.minY, top <= rect.maxY else { continue }
            context.setFillColor(marker.color.nsColor.cgColor)
            context.fill(CGRect(x: strip.lowerBound, y: top, width: strip.length, height: bottom - top))
        }
    }

    /// A column's line numbers, centred in its column of a gutter on the column's rows; the current conflict's
    /// first line brighter.
    private func drawNumbers(of column: MergeEditorLayout.Column, columns: MergeEditorColumns, in rect: NSRect) {
        typealias Dims = MergeEditorMetrics
        let slot = columns.numbers(of: column)
        let plain: [NSAttributedString.Key: Any] = [
            .font: MergeEditorFonts.number, .foregroundColor: Theme.Color.textFaint.nsColor,
        ]
        let current: [NSAttributedString.Key: Any] = [
            .font: MergeEditorFonts.number, .foregroundColor: Theme.Color.textPrimary.nsColor,
        ]
        let currentLine = currentConflictStart(in: column)
        for (band, span) in bands(of: column, crossing: rect, shift: rowShift(column)) {
            let lines = band.lines.of(column)
            for offset in ColumnLayout.rows(lines.count, from: span.lowerBound, crossing: rect) {
                let line = lines.lowerBound + offset
                let text = NSAttributedString(string: "\(line + 1)", attributes: line == currentLine ? current : plain)
                let size = text.size()
                text.draw(
                    at: NSPoint(
                        x: slot.lowerBound + ((slot.upperBound - slot.lowerBound - size.width) / 2).rounded(),
                        y: span.lowerBound + CGFloat(offset) * Dims.row + ((Dims.row - size.height) / 2).rounded()
                    )
                )
            }
        }
    }

    /// The current conflict's first line in a column; `nil` with no current conflict, or none of its lines there.
    private func currentConflictStart(in column: MergeEditorLayout.Column) -> Int? {
        guard let index = model.currentConflict, model.changes.indices.contains(index) else { return nil }
        let change = model.changes[index]
        let lines =
            switch column {
            case .left: change.leftRange
            case .result: change.resultRange
            case .right: change.rightRange
            }
        return lines.isEmpty ? nil : lines.lowerBound
    }

    /// The result's code padding, in the code view's rows: its background, the caret line's band and the rows'
    /// fills and outlines, without text or words.
    func drawResultPadding(in rect: NSRect) {
        Theme.Color.surfaceTerminal.nsColor.setFill()
        rect.fill()
        if let band = textView.lineBand(at: textView.caretLineOffset) {
            Theme.Color.surfaceChrome.nsColor.setFill()
            NSRect(x: 0, y: band.minY, width: MergeEditorMetrics.codePadding, height: band.height).fill()
        }
        drawResultBands(in: rect, left: 0, width: MergeEditorMetrics.codePadding, words: false)
    }

    /// The fills, strips and outlines of the result's changes from `left`, `width` wide, where the column's left
    /// edge is `left`, in the code view's rows; with `words`, the changed words too.
    func drawResultBands(in rect: NSRect, left: CGFloat, width: CGFloat, words: Bool) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let canvasX = columns.codeX(.result)
        for (band, span) in bands(of: .result, crossing: rect, shift: 0) {
            guard let index = band.kind.change, looks.indices.contains(index) else { continue }
            let look = looks[index]
            drawRows(span, across: left..<(left + width), canvasX: canvasX, paint: look.resultPaint, context: context)
            if words, look.marksResultWords {
                drawResultWords(of: model.changes[index], in: band, top: span.lowerBound, color: look.word.fill)
            }
        }
    }

    /// The changed words of a waiting change in the result, which still holds its base lines there from `top`.
    private func drawResultWords(
        of change: MergeEditorModel.Change,
        in band: MergeEditorLayout.Band,
        top: CGFloat,
        color: NSColor
    ) {
        let font = FilesFonts.code
        let left = change.canIgnore(.left)
        let right = change.canIgnore(.right)
        let taken = change.leftState == .taken || change.rightState == .taken
        color.setFill()
        for (offset, line) in band.lines.result.enumerated() where folded.starts.indices.contains(line) {
            let key = BaseWordsKey(line: change.baseRange.lowerBound + offset, left: left, right: right, taken: taken)
            let words = baseWords[key] ?? change.changedBaseWords(line: offset)
            baseWords[key] = words
            let wordTop = top + CGFloat(offset) * MergeEditorMetrics.row + CodeTextView.centredBaseline - font.ascender
            for word in words {
                let range = NSRange(location: folded.starts[line] + word.lowerBound, length: word.count)
                for rect in textView.rects(for: range) {
                    NSRect(x: rect.minX, y: wordTop, width: rect.width, height: font.ascender - font.descender).fill()
                }
            }
        }
    }
}

extension Range where Bound == CGFloat {
    /// How far the range runs.
    fileprivate var length: CGFloat { upperBound - lowerBound }
}
