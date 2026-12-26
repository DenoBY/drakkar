import AppKit
import DrakkarCore
import DrakkarModel

/// Text picked inside one row of a diff.
struct DiffTextSelection: Equatable {
    var row: Int
    /// UTF-16 offsets in the row's code.
    var range: Range<Int>
}

/// The scrolled document of ``DiffView``: draws only the rows in the dirty rect.
///
/// The columns left of the code are drawn by ``gutter``, which stays at the left edge of the visible
/// part while a long line scrolls the code sideways under it.
final class DiffContentView: NSView {
    /// What a click landed on.
    enum Hit {
        case lineNumber(DiffRowLine)
        case fold(DiffFold, DiffFoldOpening)
    }

    /// A mouse event the view passes on to ``DiffView``.
    enum Mouse {
        case down
        case dragged
        case up
        case right
        /// The mouse moved over the rows without a button down.
        case moved
        /// The mouse left the visible rows.
        case exited
    }

    let metrics: DiffMetrics
    let renderer: DiffLineRenderer
    var rows: [DiffRow] = [] {
        didSet {
            foldIndices = rows.indices.filter { if case .fold = rows[$0] { true } else { false } }
            litFold = nil
        }
    }
    var layout = DiffLayout(rows: [], rowHeight: 0, foldHeight: 0, topPadding: 0, bottomPadding: 0)
    var columns: DiffColumns {
        didSet {
            placeGutter()
            gutter.needsDisplay = true
        }
    }
    let gutter = DiffGutterView()
    var mode = DiffMode.changes
    var syntaxColors = DiffSyntaxColors.none
    var noteLines: Set<DiffLineID> = []
    /// Note lines whose note is outdated: a ring instead of the dot.
    var outdatedNoteLines: Set<DiffLineID> = []
    /// A note line whose dot gives its place to ↶ while the mouse is over its one-line block.
    var hiddenNoteLine: DiffLineID? {
        didSet { if hiddenNoteLine != oldValue { gutter.needsDisplay = true } }
    }
    var findHighlights: [DiffLineID: [LineHighlight]] = [:]
    /// Shown centred when there are no rows: a file without text (binary, too large, not UTF-8), a deleted
    /// file in Final.
    var placeholder = ""
    /// Called on every mouse press, drag and release in the rows.
    var onMouse: ((Mouse, NSEvent) -> Void)?
    /// True when the code can be picked: the I-beam shows over it.
    var selectsText = false
    /// What the text's I-beam stops short of at the right: the change map and the scroller beyond it.
    var textEndInset: CGFloat = 0
    /// The line cursor's row, drawn only while ``showsCursor`` is on.
    var cursorRow: Int? {
        didSet { if cursorRow != oldValue { redraw([oldValue, cursorRow].compactMap(\.self)) } }
    }
    /// True while the diff has the keyboard: the cursor shows only then, as in a terminal pane.
    var showsCursor = false {
        didSet {
            guard showsCursor != oldValue else { return }
            redraw([cursorRow].compactMap(\.self))
            refresh(Set(selectedRows.map(Array.init) ?? []).union([textSelection?.row].compactMap(\.self)))
        }
    }
    /// Rows picked whole: sign and code under the selection colour, numbers bright.
    var selectedRows: ClosedRange<Int>? {
        didSet {
            guard selectedRows != oldValue else { return }
            let old = oldValue.map { Set($0) } ?? []
            refresh(old.symmetricDifference(selectedRows.map { Set($0) } ?? []))
        }
    }
    /// Text picked inside one row.
    var textSelection: DiffTextSelection? {
        didSet {
            if textSelection != oldValue { refresh(Set([oldValue?.row, textSelection?.row].compactMap(\.self))) }
        }
    }
    /// The ⌘-hover link: an identifier with a definition, in the link colour, underlined, under the pointing hand.
    var definitionLink: DiffTextSelection? {
        didSet {
            guard definitionLink != oldValue else { return }
            refresh(Set([oldValue?.row, definitionLink?.row].compactMap(\.self)))
            window?.invalidateCursorRects(for: self)
        }
    }

    /// Prepared code lines by row index; rows off screen are dropped when it grows past the limit.
    private var lineCache: [Int: DiffLineRenderer.Line] = [:]
    private static let lineCacheLimit = 2_000
    /// Rows that are folds, redrawn when the visible part moves sideways.
    private var foldIndices: [Int] = []
    /// The visible part the fold labels were last centred in.
    private var foldCentringRect = NSRect.zero
    /// The fold row under the mouse and the part of it a press would open, drawn bright.
    private var litFold: (row: Int, part: DiffFoldOpening)? {
        didSet {
            guard litFold?.row != oldValue?.row || litFold?.part != oldValue?.part else { return }
            for row in Set([oldValue?.row, litFold?.row].compactMap(\.self)) where row < layout.rowCount {
                setNeedsDisplay(NSRect(x: 0, y: layout.top(of: row), width: bounds.width, height: metrics.foldHeight))
            }
        }
    }
    private weak var observedClip: NSClipView?

    init(metrics: DiffMetrics) {
        self.metrics = metrics
        renderer = DiffLineRenderer(font: metrics.codeFont, advance: metrics.advance)
        columns = DiffColumns(metrics: metrics, mode: .changes, maxNumber: 1)
        super.init(frame: .zero)
        gutter.content = self
        addSubview(gutter)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        placeGutter()
    }

    /// Left edge of the visible part, where the gutter stays: the horizontal scroll.
    var gutterX: CGFloat {
        // Not below 0: while the rows bounce past their left edge, the gutter bounces with them.
        max(0, (superview as? NSClipView)?.bounds.minX ?? 0)
    }

    private func placeGutter() {
        gutter.frame = NSRect(x: gutterX, y: 0, width: columns.codeX, height: bounds.height)
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        guard let clip = superview as? NSClipView, clip !== observedClip else { return }
        observedClip = clip
        // Selector-based observers are dropped automatically when the view goes away.
        for name in [NSView.boundsDidChangeNotification, NSView.frameDidChangeNotification] {
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(clipViewDidChange),
                name: name,
                object: clip
            )
        }
    }

    /// Keeps the gutter at the left edge, and redraws the fold rows when the visible part moves sideways
    /// or changes width: their text is centred in it, and scrolling only draws the newly exposed strip.
    @objc private func clipViewDidChange(_ notification: Notification) {
        placeGutter()
        // Rows and steps move under a mouse that stays.
        if litFold != nil, let window { updateLitFold(at: window.mouseLocationOutsideOfEventStream) }
        let visible = visibleRect
        defer { foldCentringRect = visible }
        guard visible.minX != foldCentringRect.minX || visible.width != foldCentringRect.width else { return }
        for index in foldIndices {
            setNeedsDisplay(NSRect(x: 0, y: layout.top(of: index), width: bounds.width, height: metrics.foldHeight))
        }
    }

    /// Drops prepared lines after rows, colours or highlights change.
    func invalidateLines() {
        lineCache.removeAll(keepingCapacity: true)
        redrawAll()
    }

    /// Redraws every row, the gutter too.
    func redrawAll() {
        needsDisplay = true
        gutter.needsDisplay = true
    }

    /// Redraws rows whose cursor fill changed.
    private func redraw(_ indices: [Int]) {
        for index in indices where index < layout.rowCount {
            let top = layout.top(of: index)
            let height = layout.height(of: index)
            setNeedsDisplay(NSRect(x: 0, y: top, width: bounds.width, height: height))
            gutter.setNeedsDisplay(NSRect(x: 0, y: top, width: gutter.bounds.width, height: height))
        }
    }

    /// Prepares again and redraws `indices`: a picked row draws without changed words, picked text
    /// is part of the prepared line.
    private func refresh(_ indices: Set<Int>) {
        for index in indices {
            lineCache[index] = nil
        }
        redraw(Array(indices))
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        Theme.Color.surfaceTerminal.nsColor.setFill()
        dirtyRect.fill()
        if rows.isEmpty {
            drawPlaceholder()
            return
        }
        if lineCache.count > Self.lineCacheLimit {
            let visible = visibleRect
            let onScreen = layout.rows(from: visible.minY, to: visible.maxY)
            lineCache = lineCache.filter { onScreen.contains($0.key) }
        }
        for index in layout.rows(from: dirtyRect.minY, to: dirtyRect.maxY) {
            let top = layout.top(of: index)
            switch rows[index] {
            case .line(let line): drawLine(line, index: index, top: top, in: context)
            case .hunkHeader(let text): drawHunkHeader(text, top: top)
            case .fold(let fold): drawFold(fold, index: index, top: top)
            }
        }
    }

    /// Draws the row's background and code; the gutter draws its columns over the left part.
    private func drawLine(_ line: DiffRowLine, index: Int, top: CGFloat, in context: CGContext) {
        let rowRect = NSRect(x: 0, y: top, width: bounds.width, height: metrics.rowHeight)
        let isPicked = selectedRows?.contains(index) == true
        if let fill = rowFill(for: line.kind, index: index) {
            fill.setFill()
            rowRect.fill(using: .sourceOver)
        }
        if isPicked {
            selectionColor.setFill()
            NSRect(x: selectionX, y: top, width: bounds.width - selectionX, height: metrics.rowHeight).fill()
        }
        let prepared = lineCache[index] ?? prepare(line, index: index, picked: isPicked)
        lineCache[index] = prepared
        renderer.draw(
            prepared,
            x: columns.codeX,
            row: top..<(top + metrics.rowHeight),
            baseline: metrics.baseline,
            in: context
        )
        if line.endsWithoutLineBreak { drawLineBreakNote(after: prepared, top: top) }
        if let definitionLink, definitionLink.row == index {
            let span = prepared.offsets(of: definitionLink.range)
            Theme.Color.codeLink.nsColor.setFill()
            let width = span.upperBound - span.lowerBound
            NSRect(x: columns.codeX + span.lowerBound, y: top + metrics.baseline + 1, width: width, height: 1).fill()
        }
    }

    /// "no newline at end of file" with a crossed-out ⏎ after the code, pale, inside the row: numbers and
    /// the cursor stay on their lines.
    private func drawLineBreakNote(after line: DiffLineRenderer.Line, top: CGFloat) {
        let color = Theme.Color.textMuted
        let icon = metrics.lineBreakIcon
        let x = columns.codeX + line.width + metrics.lineBreakNoteGap
        IconView.draw(
            .noLineBreak,
            color: color,
            in: NSRect(x: x, y: top + ((metrics.rowHeight - icon) / 2).rounded(), width: icon, height: icon)
        )
        let note = NSAttributedString(
            string: DiffMetrics.lineBreakNote,
            attributes: [.font: metrics.lineBreakNoteFont, .foregroundColor: color.nsColor]
        )
        let height = note.size().height
        note.draw(
            at: NSPoint(x: x + icon + metrics.lineBreakIconGap, y: top + ((metrics.rowHeight - height) / 2).rounded())
        )
    }

    /// Width the "no newline at end of file" note takes after a line's code, its leading space included.
    var lineBreakNoteWidth: CGFloat {
        let note = NSAttributedString(string: DiffMetrics.lineBreakNote, attributes: [.font: metrics.lineBreakNoteFont])
        return metrics.lineBreakNoteGap + metrics.lineBreakIcon + metrics.lineBreakIconGap + ceil(note.size().width)
    }

    private func prepare(_ line: DiffRowLine, index: Int, picked: Bool) -> DiffLineRenderer.Line {
        var highlights: [LineHighlight] = []
        // On picked rows the selection colour alone shows, without word highlights.
        if mode != .final, !picked {
            let style: LineHighlight.Style = line.kind == .removed ? .removedWord : .addedWord
            highlights = line.changedRanges.map { LineHighlight(range: $0, style: style) }
        }
        highlights += findHighlights[line.id] ?? []
        if let textSelection, textSelection.row == index {
            let style: LineHighlight.Style = showsCursor ? .selection : .inactiveSelection
            highlights.append(LineHighlight(range: textSelection.range, style: style))
        }
        return renderer.line(
            line.text,
            color: Theme.Color.textTerminal.nsColor,
            tokens: syntaxColors.tokens(for: line.id),
            highlights: highlights,
            link: definitionLink?.row == index ? definitionLink?.range : nil
        )
    }

    var selectionColor: NSColor {
        (showsCursor ? Theme.Color.diffSelection : Theme.Color.surfaceSelected).nsColor
    }

    /// Where the selection colour starts: the sign column, or right after the bar in Final.
    var selectionX: CGFloat {
        mode == .final ? columns.signX + metrics.finalBarWidth : columns.signX
    }

    /// The background of line row `index`: the cursor's fill, or green or red on changed rows outside Final.
    func rowFill(for kind: DiffLine.Kind, index: Int) -> NSColor? {
        if showsCursor, cursorRow == index { return cursorFill(for: kind) }
        return mode == .final ? nil : Self.fill(for: kind)
    }

    /// The cursor's fill: a stronger green or red on changed rows, the caret-line grey on the rest and in Final.
    private func cursorFill(for kind: DiffLine.Kind) -> NSColor {
        guard mode != .final else { return Theme.Color.diffCursorLine.nsColor }
        return switch kind {
        case .added: Theme.Color.diffAddCursor.nsColor
        case .removed: Theme.Color.diffDelCursor.nsColor
        case .context: Theme.Color.diffCursorLine.nsColor
        }
    }

    private static func fill(for kind: DiffLine.Kind) -> NSColor? {
        switch kind {
        case .added: Theme.Color.diffAddFill.nsColor
        case .removed: Theme.Color.diffDelFill.nsColor
        case .context: nil
        }
    }

    private func drawHunkHeader(_ text: String, top: CGFloat) {
        Theme.Color.diffHunkFill.nsColor.setFill()
        NSRect(x: 0, y: top, width: bounds.width, height: metrics.rowHeight).fill(using: .sourceOver)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: metrics.codeFont, .foregroundColor: Theme.Color.statusWorking.nsColor,
        ]
        (text as NSString).draw(at: textOrigin(x: metrics.bannerInset, top: top), withAttributes: attributes)
    }

    private func drawFold(_ fold: DiffFold, index: Int, top: CGFloat) {
        let isCursor = showsCursor && cursorRow == index
        foldStrip.draw(
            fold,
            lit: litFold?.row == index ? litFold?.part : nil,
            in: NSRect(x: 0, y: top, width: bounds.width, height: metrics.foldHeight),
            visible: visibleRect,
            fill: (isCursor ? Theme.Color.diffCursorLine : Theme.Color.surfaceSidebar).nsColor
        )
    }

    private var foldStrip: DiffFoldStrip {
        DiffFoldStrip(dashFont: metrics.codeFont, labelFont: metrics.foldFont, inset: metrics.bannerInset)
    }

    private func drawPlaceholder() {
        let label = NSAttributedString(
            string: placeholder,
            attributes: [.font: DesignTokens.Text.body.nsFont, .foregroundColor: Theme.Color.textMuted.nsColor]
        )
        let size = label.size()
        let visible = visibleRect
        label.draw(at: NSPoint(x: visible.midX - size.width / 2, y: (visible.midY - size.height / 2).rounded()))
    }

    func textOrigin(x: CGFloat, top: CGFloat) -> NSPoint {
        // NSString drawing in a flipped view places the line's top at y; this centres the font in the row.
        NSPoint(x: x, y: top + metrics.baseline - metrics.codeFont.ascender)
    }

    // MARK: - Mouse

    func hit(at point: NSPoint) -> Hit? {
        guard let index = layout.row(at: point.y) else { return nil }
        let offset = point.y - layout.top(of: index)
        switch rows[index] {
        case .fold(let fold):
            guard fold.canExpand else { return nil }
            return .fold(fold, foldStrip.opening(of: fold, atX: point.x, visible: visibleRect))
        case .line(let line):
            // Below the line is its accessory view, which takes its own clicks.
            guard isInGutter(point.x), offset < metrics.rowHeight else { return nil }
            return .lineNumber(line)
        case .hunkHeader:
            return nil
        }
    }

    /// True when `x` is in the gutter's note dots and line numbers, wherever it stands.
    func isInGutter(_ x: CGFloat) -> Bool {
        (0..<columns.gutterEnd).contains(x - gutterX)
    }

    /// The UTF-16 offset in the code of row `index` nearest to `x`, `nil` for a row without code.
    ///
    /// Code scrolled under the gutter is out of reach: `x` over the gutter is the first code right of it.
    func characterIndex(row index: Int, x: CGFloat) -> Int? {
        preparedLine(row: index)?.characterIndex(at: max(x, gutterX + columns.codeX) - columns.codeX)
    }

    /// The UTF-16 offset of the character under `x` in the code of row `index`; `nil` off the code, and over code
    /// scrolled under the gutter.
    func character(row index: Int, x: CGFloat) -> Int? {
        guard x >= gutterX + columns.codeX, let line = preparedLine(row: index) else { return nil }
        let local = x - columns.codeX
        guard local >= 0, local < line.width, line.length > 0 else { return nil }
        let offset = line.characterIndex(at: local)
        // The caret position nearest to `x` is after the character when `x` is in its right half.
        let under = offset > 0 && line.offsets(of: offset..<offset).lowerBound > local ? offset - 1 : offset
        return min(under, line.length - 1)
    }

    /// Left and right edges of the UTF-16 offsets `range` in the code of row `index`, in this view's
    /// points; `nil` for a row without code.
    func codeSpan(row index: Int, range: Range<Int>) -> Range<CGFloat>? {
        guard let span = preparedLine(row: index)?.offsets(of: range) else { return nil }
        return (columns.codeX + span.lowerBound)..<(columns.codeX + span.upperBound)
    }

    private func preparedLine(row index: Int) -> DiffLineRenderer.Line? {
        guard rows.indices.contains(index), let line = rows[index].line else { return nil }
        let prepared = lineCache[index] ?? prepare(line, index: index, picked: selectedRows?.contains(index) == true)
        lineCache[index] = prepared
        return prepared
    }

    override func mouseDown(with event: NSEvent) {
        onMouse?(.down, event)
    }

    override func mouseDragged(with event: NSEvent) {
        onMouse?(.dragged, event)
    }

    override func mouseUp(with event: NSEvent) {
        onMouse?(.up, event)
    }

    override func rightMouseDown(with event: NSEvent) {
        onMouse?(.right, event)
    }

    override func mouseMoved(with event: NSEvent) {
        let receives = receivesMouse(at: event.locationInWindow)
        updateLitFold(at: receives ? event.locationInWindow : nil)
        onMouse?(receives ? .moved : .exited, event)
    }

    override func mouseExited(with event: NSEvent) {
        updateLitFold(at: nil)
        onMouse?(.exited, event)
    }

    /// Lights the part of the fold under the mouse that a press would open; only that row redraws.
    ///
    /// - Parameter windowPoint: The mouse in the window; `nil` when it left the rows.
    private func updateLitFold(at windowPoint: NSPoint?) {
        guard let windowPoint else {
            litFold = nil
            return
        }
        let point = convert(windowPoint, from: nil)
        guard visibleRect.contains(point), let index = layout.row(at: point.y),
            case .fold(_, let part) = hit(at: point)
        else {
            litFold = nil
            return
        }
        litFold = (index, part)
    }

    override func updateTrackingAreas() {
        resetTrackingArea([.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect])
        super.updateTrackingAreas()
    }

    override func resetCursorRects() {
        let visible = visibleRect
        let gutterEnd = gutterX + columns.gutterEnd
        if selectsText {
            let width = max(0, visible.maxX - gutterEnd - textEndInset)
            let code = NSRect(x: gutterEnd, y: visible.minY, width: width, height: visible.height)
            let text = rectClear(ofScrollersIn: code)
            let link = linkRect.map { $0.intersection(text) } ?? .zero
            for part in Self.parts(of: text, around: link) { addCursorRect(part, cursor: .iBeam) }
            if !link.isEmpty { addCursorRect(link, cursor: .pointingHand) }
        }
        addCursorRect(
            NSRect(x: gutterX, y: visible.minY, width: columns.gutterEnd, height: visible.height),
            cursor: .pointingHand
        )
        for index in layout.rows(from: visible.minY, to: visible.maxY) {
            guard case .fold(let fold) = rows[index], fold.canExpand else { continue }
            let rect = NSRect(x: 0, y: layout.top(of: index), width: bounds.width, height: metrics.foldHeight)
            addCursorRect(rect, cursor: .pointingHand)
        }
    }

    /// Where the ⌘-hover link is drawn, `nil` without one.
    var linkRect: NSRect? {
        guard let definitionLink, let span = codeSpan(row: definitionLink.row, range: definitionLink.range) else {
            return nil
        }
        let top = layout.top(of: definitionLink.row)
        return NSRect(x: span.lowerBound, y: top, width: span.upperBound - span.lowerBound, height: metrics.rowHeight)
    }

    /// `rect` less `hole`, in up to four rectangles: cursor rects that overlap do not say which wins.
    private static func parts(of rect: NSRect, around hole: NSRect) -> [NSRect] {
        guard !hole.isEmpty else { return [rect] }
        let parts = [
            NSRect(x: rect.minX, y: rect.minY, width: rect.width, height: hole.minY - rect.minY),
            NSRect(x: rect.minX, y: hole.maxY, width: rect.width, height: rect.maxY - hole.maxY),
            NSRect(x: rect.minX, y: hole.minY, width: hole.minX - rect.minX, height: hole.height),
            NSRect(x: hole.maxX, y: hole.minY, width: rect.maxX - hole.maxX, height: hole.height),
        ]
        return parts.filter { $0.width > 0 && $0.height > 0 }
    }
}
