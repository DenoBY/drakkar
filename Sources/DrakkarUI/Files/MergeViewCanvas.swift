import AppKit
import DrakkarCore
import DrakkarState

/// How a difference of Files' comparison paints.
///
/// While it waits for a side, both sides' rows and the ribbon between them are red, the current one stronger, the
/// changed words marked; a side with no line gets a strip where its lines would go. Once a side is chosen, or was
/// taken by itself, the side going into the file lies on a faint green and the other is muted and struck through;
/// a dotted outline runs round both, red where both changed it, in the change's tone where it was taken by itself.
/// Where the side going into the file has no line, a green line on its border takes the place of its outline.
struct CompareLook: Equatable {
    typealias Column = CompareLayout.Column

    /// The side going into the file; `nil` while the difference waits.
    var kept: Column?
    /// Whether the difference waits and is the one in focus.
    var isCurrent: Bool
    /// The fill of the rows while the difference waits.
    var fill: RGBA
    /// The outline's colour over the code's background.
    var outline: RGBA

    init(_ difference: ThreeWayMerge.Difference, choice: ThreeWayMerge.Side?, isCurrent: Bool) {
        kept = choice
        self.isCurrent = isCurrent && choice == nil
        fill = MergePalette(.conflict, isCurrent: self.isCurrent).fill
        outline = MergePalette(Self.type(of: difference), isCurrent: false).tone.over(Theme.Color.surfaceTerminal)
    }

    /// A conflict where both changed it; otherwise what the one who changed it made of the base.
    static func type(of difference: ThreeWayMerge.Difference) -> MergeEditorModel.ChangeType {
        let changed: [String]
        switch difference.origin {
        case .both: return .conflict
        case .theirs: changed = difference.theirs
        case .mine: changed = difference.mine
        }
        if difference.base.isEmpty { return .added }
        return changed.isEmpty ? .deleted : .modified
    }

    var isWaiting: Bool { kept == nil }

    /// The fill of a column's rows: red while waiting, the faint green on the side going into the file, none on the
    /// other.
    func fill(of column: Column) -> RGBA? {
        guard let kept else { return fill }
        return kept == column ? Theme.Color.mergeKeptFill : nil
    }

    /// Whether a column's lines are struck through: they leave the file.
    func strikes(_ column: Column) -> Bool {
        kept.map { $0 != column } ?? false
    }
}

/// The rows of Files' comparison: your lines and the agent's drawn in their columns, each column's rows one under
/// another; the gutter between them with both columns' line numbers and the ribbons joining a difference's sides; a
/// ✓ on each side of every difference on top, riding on its column's rows.
final class CompareCanvas: ClipWidthView {
    typealias Column = CompareLayout.Column

    /// What the canvas shows.
    struct Content: Equatable {
        var merge: ThreeWayMerge
        /// Side chosen for each difference; `nil` while it waits.
        var choices: [ThreeWayMerge.Side?]
        /// The difference in focus.
        var current: Int
        var agent: AgentKind?

        init(_ session: MergeSession) {
            merge = session.merge
            choices = session.choices
            current = session.current
            agent = session.agent
        }

        func choice(of index: Int) -> ThreeWayMerge.Side? {
            choices.indices.contains(index) ? choices[index] : nil
        }
    }

    var onChoose: ((Int, ThreeWayMerge.Side) -> Void)?
    var onFocus: ((Int) -> Void)?
    private(set) var rows = CompareLayout(ThreeWayMerge(base: [], mine: [], theirs: []))
    private var content: Content?
    private var differences: [ThreeWayMerge.Difference] = []
    /// How each difference paints, by its index.
    private var looks: [CompareLook] = []
    private var lines: (mine: [String], theirs: [String]) = ([], [])
    private var colors: (mine: [[SyntaxToken]], theirs: [[SyntaxToken]]) = ([], [])
    /// Changed words of each pair of a waiting difference's lines, by the difference's index; worked out when first
    /// drawn.
    private var words: [Int: (old: [[Range<Int>]], new: [[Range<Int>]])] = [:]
    private var prepared: [PreparedKey: DiffLineRenderer.Line] = [:]
    /// ✓ of each side of each difference, by the difference's index.
    private var buttons: [(mine: IconButton, theirs: IconButton)] = []
    /// How far down the canvas each column's rows are drawn from where its own layout puts them: the axis's offset
    /// less the column's own; 0 for both while nothing is scrolled.
    private var shifts: [Column: CGFloat] = [:]
    /// The ✓ on each column's rows, moved down with them.
    private let controls = Dictionary(uniqueKeysWithValues: CompareLayout.columns.map { ($0, RowControls()) })
    private let renderer: DiffLineRenderer

    /// How a line is drawn.
    private enum Paint: Hashable {
        case plain
        /// A waiting difference's line, its changed words marked.
        case words
        /// A line leaving the file: muted, without syntax colours.
        case struck
    }

    private struct PreparedKey: Hashable {
        var column: Column
        var line: Int
        var paint: Paint
    }

    /// A difference's rows in each column, where the canvas draws them.
    private struct DifferenceRows {
        var index: Int
        var mine: Range<CGFloat>
        var theirs: Range<CGFloat>

        func of(_ column: Column) -> Range<CGFloat> {
            column == .mine ? mine : theirs
        }
    }

    override init(frame: NSRect) {
        renderer = DiffLineRenderer(font: FilesFonts.code, advance: CodeTextView.columnWidth)
        super.init(frame: frame)
        for column in CompareLayout.columns {
            controls[column].map(addSubview)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    var columns: CompareColumns {
        CompareColumns(width: bounds.width, maxNumber: max(lines.mine.count, lines.theirs.count))
    }

    /// Shows a comparison; true when it is another one than shown, its rows and buttons built anew.
    @discardableResult
    func show(_ content: Content, path: String) -> Bool {
        let old = self.content
        let isNew = old?.merge != content.merge
        self.content = content
        if isNew { build(content.merge, language: SyntaxLanguage.forPath(path)) }
        guard isNew || old?.choices != content.choices || old?.current != content.current || old?.agent != content.agent
        else { return false }
        let shown = looks
        looks = differences.indices.map {
            CompareLook(differences[$0], choice: content.choice(of: $0), isCurrent: $0 == content.current)
        }
        updateButtons(agent: content.agent?.name ?? "disk")
        if isNew || shown.count != looks.count {
            needsDisplay = true
        } else {
            // Moving the focus or choosing a side repaints only the differences it changed.
            for index in looks.indices where looks[index] != shown[index] {
                setNeedsDisplay(rect(ofDifference: index))
            }
        }
        return isNew
    }

    /// Where a difference is drawn across the canvas: its rows in both columns, the ribbon between them, and the
    /// strips and lines on their borders.
    private func rect(ofDifference index: Int) -> NSRect {
        guard rows.differenceBands.indices.contains(index) else { return .zero }
        let spans = CompareLayout.columns.map { drawn(rows.differenceBands[index], in: $0) }
        let top = spans.map(\.lowerBound).min() ?? 0
        let bottom = spans.map(\.upperBound).max() ?? 0
        let reach = MergeEditorMetrics.ribbonStrip
        return NSRect(x: 0, y: top - reach, width: bounds.width, height: bottom - top + reach * 2)
    }

    /// Where on the canvas a difference's rows in a column start.
    func top(ofDifference index: Int, in column: Column) -> CGFloat? {
        guard rows.differenceBands.indices.contains(index) else { return nil }
        return drawn(rows.differenceBands[index], in: column).lowerBound
    }

    /// The rows of a column in a band of the axis, by the band's index, where the canvas draws them: where the
    /// column's own layout puts them, moved down by its shift.
    private func drawn(_ band: Int, in column: Column) -> Range<CGFloat> {
        let segment = rows.column(column).segments[band]
        return (segment.lowerBound + shift(column))..<(segment.upperBound + shift(column))
    }

    /// The marks of the differences on the map: each one's band of the axis and the colour of its state.
    var marks: [MapMark] {
        differences.indices.compactMap { index in
            rows.band(ofDifference: index).map { band in
                MapMark(
                    top: band.top,
                    height: band.height,
                    color: content?.choice(of: index) == nil ? Theme.Color.statusError : Theme.Color.statusDone
                )
            }
        }
    }

    private func build(_ merge: ThreeWayMerge, language: SyntaxLanguage?) {
        rows = CompareLayout(merge)
        differences = merge.differences
        lines = ([], [])
        for segment in merge.segments {
            switch segment {
            case .same(let same):
                lines.mine += same
                lines.theirs += same
            case .difference(let difference):
                lines.mine += difference.mine
                lines.theirs += difference.theirs
            }
        }
        colors = (Self.colors(lines.mine, language: language), Self.colors(lines.theirs, language: language))
        words = [:]
        prepared = [:]
        makeButtons()
        needsLayout = true
    }

    private static func colors(_ lines: [String], language: SyntaxLanguage?) -> [[SyntaxToken]] {
        language.map { DiffSyntaxColors.highlight(lines, language: $0) } ?? []
    }

    // MARK: Buttons

    private func makeButtons() {
        buttons.forEach { pair in [pair.mine, pair.theirs].forEach { $0.removeFromSuperview() } }
        buttons = differences.indices.map { index in
            let pair = (mine: button(.mine, of: index), theirs: button(.theirs, of: index))
            controls[.mine]?.addSubview(pair.mine)
            controls[.theirs]?.addSubview(pair.theirs)
            return pair
        }
    }

    /// ✓ of one side: chooses it; on the side already chosen it does nothing.
    private func button(_ side: Column, of index: Int) -> IconButton {
        let button = IconButton(MergeIcon.tick, idle: Theme.Color.textFaint, hover: Theme.Color.textBody)
        button.onPress = { [weak self] in
            guard let self, content?.choice(of: index) != side else { return }
            onChoose?(index, side)
        }
        return button
    }

    /// Faint ✓ on a side not in use, green on the one going into the file; VoiceOver reads the chosen one so.
    private func updateButtons(agent: String) {
        for (index, pair) in buttons.enumerated() where looks.indices.contains(index) {
            for (side, button) in [(Column.mine, pair.mine), (.theirs, pair.theirs)] {
                let chosen = looks[index].kept == side
                button.idle = chosen ? Theme.Color.statusDone : Theme.Color.textFaint
                button.hover = chosen ? Theme.Color.statusDone : Theme.Color.textBody
                button.accessibleValue = chosen ? "chosen" : nil
                let label = side == .mine ? "Use mine" : "Use \(agent)'s"
                if button.toolTip != label { button.toolTip = label }
            }
        }
    }

    /// Top of the row a side's ✓ stands on, in the column's rows: the side's first line; for a side with no line,
    /// the line after where its lines would go, or the last line at the end of the file.
    private func buttonRow(_ span: Range<CGFloat>, in column: Column) -> CGFloat {
        typealias Dims = MergeEditorMetrics
        let end = rows.column(column).height - Dims.bodyPadding
        guard span.isEmpty, span.lowerBound + Dims.row > end else { return span.lowerBound }
        return max(Dims.bodyPadding, span.lowerBound - Dims.row)
    }

    override func layout() {
        super.layout()
        typealias Dims = MergeEditorMetrics
        // New rows or a new height on screen may move the columns.
        updateShifts()
        placeRows()
        let gutter = columns.gutter
        let size = Dims.rowButton
        let inset = ((Dims.row - size) / 2).rounded()
        for (index, pair) in buttons.enumerated() {
            for (column, button) in [(Column.mine, pair.mine), (.theirs, pair.theirs)] {
                guard let span = rows.span(ofDifference: index, in: column) else { continue }
                let slot = gutter.button(of: column)
                button.frame = NSRect(
                    x: slot.lowerBound + ((slot.upperBound - slot.lowerBound - size) / 2).rounded(),
                    y: buttonRow(span, in: column) + inset,
                    width: size,
                    height: size
                )
            }
        }
    }

    // MARK: Scrolling

    private func shift(_ column: Column) -> CGFloat {
        shifts[column] ?? 0
    }

    /// Moves each column's rows to where the axis on screen puts them; when one moves, redraws the rows on screen
    /// and brings the buttons along.
    func follow() {
        guard updateShifts() else { return }
        placeRows()
    }

    /// Works out each column's shift for the rows on screen and redraws them when one changed; false when none did.
    @discardableResult
    private func updateShifts() -> Bool {
        guard let clip = superview as? NSClipView else { return false }
        let visible = clip.bounds
        let scale = window?.backingScaleFactor ?? 2
        var wanted: [Column: CGFloat] = [:]
        for column in CompareLayout.columns {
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

    private func placeRows() {
        for (column, layer) in controls {
            layer.frame = NSRect(x: 0, y: shift(column), width: bounds.width, height: bounds.height)
        }
    }

    // A click on a difference's lines focuses it.
    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let bend = columns.gutter.bend
        let column: Column = point.x < (bend.lowerBound + bend.upperBound) / 2 ? .mine : .theirs
        guard let band = rows.band(at: point.y - shift(column), in: column),
            let index = rows.bands[band].difference
        else { return }
        onFocus?(index)
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        Theme.Color.surfaceTerminal.nsColor.setFill()
        dirtyRect.fill()
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let columns = columns
        let gutter = columns.gutter
        let changes = differenceRows(crossing: dirtyRect)
        drawGutter(changes, gutter: gutter, in: dirtyRect, context: context)
        drawRibbons(changes, gutter: gutter, context: context)
        for column in CompareLayout.columns {
            drawColumn(column, columns: columns, in: dirtyRect, context: context)
            drawNumbers(of: column, in: gutter.numbers(of: column), crossing: dirtyRect)
        }
    }

    /// The bands whose rows of `column` cross `rect` where the canvas draws them; a strip or a dotted line on a
    /// border just past it counts.
    private func bands(of column: Column, crossing rect: NSRect) -> Range<Int> {
        let segments = rows.column(column).segments
        let reach = MergeEditorMetrics.ribbonStrip
        let top = rect.minY - shift(column) - reach
        let bottom = rect.maxY - shift(column) + reach
        // The first segment that does not end above `top`.
        var low = 0
        var high = segments.count
        while low < high {
            let middle = (low + high) / 2
            if segments[middle].upperBound < top { low = middle + 1 } else { high = middle }
        }
        var end = low
        while end < segments.count, segments[end].lowerBound <= bottom { end += 1 }
        return low..<end
    }

    /// The differences with rows in either column near `rect`.
    private func differenceRows(crossing rect: NSRect) -> [DifferenceRows] {
        let mine = bands(of: .mine, crossing: rect)
        let theirs = bands(of: .theirs, crossing: rect)
        return (min(mine.lowerBound, theirs.lowerBound)..<max(mine.upperBound, theirs.upperBound)).compactMap { place in
            guard let index = rows.bands[place].difference, looks.indices.contains(index) else { return nil }
            return DifferenceRows(index: index, mine: drawn(place, in: .mine), theirs: drawn(place, in: .theirs))
        }
    }

    /// The gutter: a chrome band, the fills of the rows running on into it to the bend, its edges wherever no fill
    /// reaches them.
    private func drawGutter(
        _ changes: [DifferenceRows],
        gutter: CompareColumns.Gutter,
        in rect: NSRect,
        context: CGContext
    ) {
        Theme.Color.surfaceChrome.nsColor.setFill()
        NSRect(
            x: gutter.span.lowerBound,
            y: rect.minY,
            width: gutter.span.upperBound - gutter.span.lowerBound,
            height: rect.height
        )
        .fill()
        var fills: [(rect: CGRect, color: RGBA)] = []
        for change in changes {
            let look = looks[change.index]
            for column in CompareLayout.columns {
                guard let fill = look.fill(of: column) else { continue }
                let rows = change.of(column)
                let x = gutter.rows(of: column)
                if !rows.isEmpty {
                    let width = x.upperBound - x.lowerBound
                    let height = rows.upperBound - rows.lowerBound
                    fills.append((CGRect(x: x.lowerBound, y: rows.lowerBound, width: width, height: height), fill))
                } else if look.isWaiting {
                    fills.append((MergeRibbon.insertion(at: rows.lowerBound, across: x), fill))
                }
            }
        }
        for fill in fills {
            context.setFillColor(fill.color.nsColor.cgColor)
            context.fill(fill.rect)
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

    /// The bend: a waiting difference's ribbon filled between its sides' rows, a decided one's dotted edges, or the
    /// green line where the side going into the file has no line.
    private func drawRibbons(_ changes: [DifferenceRows], gutter: CompareColumns.Gutter, context: CGContext) {
        for change in changes {
            let look = looks[change.index]
            guard let kept = look.kept else {
                context.addPath(MergeRibbon.band(across: gutter.bend, from: change.mine, to: change.theirs))
                context.setFillColor(look.fill.nsColor.cgColor)
                context.fillPath()
                continue
            }
            guard change.of(kept).isEmpty else {
                for (from, to) in [
                    (change.mine.lowerBound, change.theirs.lowerBound),
                    (change.mine.upperBound, change.theirs.upperBound),
                ] {
                    let edge = MergeRibbon.edge(through: gutter.span, bend: gutter.bend, from: from, to: to)
                    MergeRibbon.draw(edge, color: look.outline, in: context)
                }
                continue
            }
            // From the border where the kept side's lines would go to both borders of the other side's rows.
            let at = change.of(kept).lowerBound
            let other = change.of(kept == .mine ? .theirs : .mine)
            for border in [other.lowerBound, other.upperBound] {
                let (from, to) = kept == .mine ? (at, border) : (border, at)
                context.addPath(MergeRibbon.line(through: gutter.span, bend: gutter.bend, from: from, to: to))
            }
            context.saveGState()
            context.setStrokeColor(Self.keptLine.nsColor.cgColor)
            context.setLineWidth(MergeEditorMetrics.dot)
            context.setLineJoin(.round)
            context.strokePath()
            context.restoreGState()
        }
    }

    /// The line where the side going into the file has no line, opaque over the gutter.
    private static var keptLine: RGBA {
        Theme.Color.mergeMarkerAdd.over(Theme.Color.surfaceTerminal)
    }

    /// A column's rows crossing `rect`: a difference's fill, the lines, then what lies on the borders of the
    /// difference's rows.
    private func drawColumn(_ column: Column, columns: CompareColumns, in rect: NSRect, context: CGContext) {
        typealias Dims = MergeEditorMetrics
        let codeX = columns.codeX(column)
        let codeWidth = columns.codeWidth(column)
        let across = codeX..<(codeX + codeWidth)
        let textX = codeX + CompareMetrics.codePadding
        for place in bands(of: column, crossing: rect) {
            let band = rows.bands[place]
            let span = drawn(place, in: column)
            let look = band.difference.flatMap { looks.indices.contains($0) ? looks[$0] : nil }
            if let fill = look?.fill(of: column), !span.isEmpty {
                context.setFillColor(fill.nsColor.cgColor)
                context.fill(
                    CGRect(x: codeX, y: span.lowerBound, width: codeWidth, height: span.upperBound - span.lowerBound)
                )
            }
            let paint: Paint = look.map { $0.isWaiting ? .words : $0.strikes(column) ? .struck : .plain } ?? .plain
            let lines = band.lines.of(column)
            for offset in ColumnLayout.rows(lines.count, from: span.lowerBound, crossing: rect) {
                let key = PreparedKey(column: column, line: lines.lowerBound + offset, paint: paint)
                let line = prepared[key] ?? prepare(key, difference: band.difference, offset: offset)
                let top = span.lowerBound + CGFloat(offset) * Dims.row
                context.saveGState()
                context.clip(to: CGRect(x: codeX, y: top, width: codeWidth, height: Dims.row))
                renderer.draw(
                    line,
                    x: textX,
                    row: top..<(top + Dims.row),
                    baseline: CodeTextView.centredBaseline,
                    in: context
                )
                if paint == .struck { strike(line, key: key, x: textX, top: top, context: context) }
                context.restoreGState()
            }
            if let look { drawBorders(of: look, rows: span, in: column, across: across, context: context) }
        }
    }

    /// What lies on the borders of a difference's rows in a column: where a waiting one has no line, a strip of its
    /// fill; round a decided one, its dotted outline, or the green line where the column goes into the file with no
    /// line.
    private func drawBorders(
        of look: CompareLook,
        rows: Range<CGFloat>,
        in column: Column,
        across x: Range<CGFloat>,
        context: CGContext
    ) {
        if look.isWaiting {
            guard rows.isEmpty else { return }
            context.setFillColor(look.fill.nsColor.cgColor)
            context.fill(MergeRibbon.insertion(at: rows.lowerBound, across: x))
        } else if look.kept == column, rows.isEmpty {
            let dot = MergeEditorMetrics.dot
            context.setFillColor(Self.keptLine.nsColor.cgColor)
            context.fill(
                CGRect(x: x.lowerBound, y: rows.lowerBound - dot, width: x.upperBound - x.lowerBound, height: dot)
            )
        } else {
            let borders = rows.isEmpty ? [rows.lowerBound] : [rows.lowerBound, rows.upperBound]
            MergeRibbon.drawDots(on: borders, across: x, canvasX: x.lowerBound, color: look.outline, in: context)
        }
    }

    /// The line through a struck line's text, from its first character past the indent.
    private func strike(_ line: DiffLineRenderer.Line, key: PreparedKey, x: CGFloat, top: CGFloat, context: CGContext) {
        let indent = text(of: key).utf16.prefix { $0 == 0x20 || $0 == 0x09 }.count
        let span = line.offsets(of: indent..<line.length)
        guard span.upperBound > span.lowerBound else { return }
        context.setFillColor(Theme.Color.textMuted.nsColor.cgColor)
        context.fill(
            CGRect(
                x: x + span.lowerBound,
                y: top + CodeTextView.strikeOffset,
                width: span.upperBound - span.lowerBound,
                height: 1
            )
        )
    }

    private func text(of key: PreparedKey) -> String {
        let lines = key.column == .mine ? lines.mine : lines.theirs
        return lines.indices.contains(key.line) ? lines[key.line] : ""
    }

    /// Lays out a line once, for every draw after.
    ///
    /// - Parameters:
    ///   - key: The line and how it is drawn.
    ///   - difference: The difference the line is in, whose paired lines give its changed words.
    ///   - offset: The line's offset in its side of the difference.
    /// - Returns: The line laid out.
    private func prepare(_ key: PreparedKey, difference: Int?, offset: Int) -> DiffLineRenderer.Line {
        let tokens = key.column == .mine ? colors.mine : colors.theirs
        let line: DiffLineRenderer.Line
        switch key.paint {
        case .struck:
            line = renderer.line(text(of: key), color: Theme.Color.textMuted.nsColor, tokens: [], highlights: [])
        case .plain, .words:
            let words =
                key.paint == .words ? difference.map { changedWords(of: $0, in: key.column, offset: offset) } : nil
            line = renderer.line(
                text(of: key),
                color: Theme.Color.textTerminal.nsColor,
                tokens: tokens.indices.contains(key.line) ? tokens[key.line] : [],
                highlights: (words ?? []).map { LineHighlight(range: $0, style: .conflictWord) }
            )
        }
        prepared[key] = line
        return line
    }

    /// The changed words of a difference's line against the other side's line beside it.
    private func changedWords(of index: Int, in column: Column, offset: Int) -> [Range<Int>] {
        let pairs: (old: [[Range<Int>]], new: [[Range<Int>]])
        if let known = words[index] {
            pairs = known
        } else {
            let difference = differences[index]
            pairs = WordDiff.changedRanges(old: difference.mine, new: difference.theirs)
            words[index] = pairs
        }
        let ranges = column == .mine ? pairs.old : pairs.new
        return ranges.indices.contains(offset) ? ranges[offset] : []
    }

    /// A column's line numbers, centred in `slot` on the column's rows; the first line of the current difference
    /// waiting for a side brighter.
    private func drawNumbers(of column: Column, in slot: Range<CGFloat>, crossing rect: NSRect) {
        typealias Dims = MergeEditorMetrics
        let plain: [NSAttributedString.Key: Any] = [
            .font: MergeEditorFonts.number, .foregroundColor: Theme.Color.textFaint.nsColor,
        ]
        let current: [NSAttributedString.Key: Any] = [
            .font: MergeEditorFonts.number, .foregroundColor: Theme.Color.textPrimary.nsColor,
        ]
        let currentLine = currentStart(in: column)
        for place in bands(of: column, crossing: rect) {
            let top = drawn(place, in: column).lowerBound
            let lines = rows.bands[place].lines.of(column)
            for offset in ColumnLayout.rows(lines.count, from: top, crossing: rect) {
                let line = lines.lowerBound + offset
                let text = NSAttributedString(string: "\(line + 1)", attributes: line == currentLine ? current : plain)
                let size = text.size()
                text.draw(
                    at: NSPoint(
                        x: slot.lowerBound + ((slot.upperBound - slot.lowerBound - size.width) / 2).rounded(),
                        y: top + CGFloat(offset) * Dims.row + ((Dims.row - size.height) / 2).rounded()
                    )
                )
            }
        }
    }

    /// The first line in a column of the current difference while it waits; `nil` without one, or where the column
    /// has none of its lines.
    private func currentStart(in column: Column) -> Int? {
        guard let index = content?.current, looks.indices.contains(index), looks[index].isCurrent,
            let lines = rows.band(ofDifference: index)?.lines.of(column), !lines.isEmpty
        else { return nil }
        return lines.lowerBound
    }
}

/// A difference on the map: where it is on the axis and the colour of its state.
struct MapMark {
    var top: CGFloat
    var height: CGFloat
    var color: RGBA
}
