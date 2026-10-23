import AppKit
import DrakkarCore

/// Text picked inside one row of a diff.
struct DiffTextSelection: Equatable {
    var row: Int
    /// UTF-16 offsets in the row's code.
    var range: Range<Int>
}

/// The scrolled document of ``DiffView``: draws only the rows in the dirty rect.
final class DiffContentView: NSView {
    /// What a click landed on.
    enum Hit {
        case lineNumber(DiffRowLine)
        case fold(DiffFold)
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
        }
    }
    var layout = DiffLayout(rows: [], rowHeight: 0, foldHeight: 0, topPadding: 0, bottomPadding: 0)
    var columns: DiffColumns
    var mode = DiffMode.changes
    var syntaxColors = DiffSyntaxColors.none
    var noteLines: Set<DiffLineID> = []
    /// A note line whose dot gives its place to ↶ while the mouse is over its one-line block.
    var hiddenNoteLine: DiffLineID? {
        didSet { if hiddenNoteLine != oldValue { needsDisplay = true } }
    }
    var findHighlights: [DiffLineID: [LineHighlight]] = [:]
    /// Shown centred when there are no rows: a file without text (binary, too large, not UTF-8), a deleted
    /// file in Final.
    var placeholder = ""
    /// Called on every mouse press, drag and release in the rows.
    var onMouse: ((Mouse, NSEvent) -> Void)?
    /// True when the code can be picked: the I-beam shows over it.
    var selectsText = false
    /// True when a click on a line number does something (starts a note): the pointing hand shows there.
    var gutterTakesClicks = true
    /// The line cursor's row, drawn only while ``showsCursor`` is on.
    var cursorRow: Int? {
        didSet { if cursorRow != oldValue { redraw([oldValue, cursorRow].compactMap(\.self)) } }
    }
    /// True while the diff has the keyboard: the cursor shows only then, as in a terminal pane.
    var showsCursor = false {
        didSet { if showsCursor != oldValue { redraw([cursorRow].compactMap(\.self)) } }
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

    /// Prepared code lines by row index; rows off screen are dropped when it grows past the limit.
    private var lineCache: [Int: DiffLineRenderer.Line] = [:]
    private static let lineCacheLimit = 2_000
    /// Rows that are folds, redrawn when the visible part moves sideways.
    private var foldIndices: [Int] = []
    /// The visible part the fold labels were last centred in.
    private var foldCentringRect = NSRect.zero
    private weak var observedClip: NSClipView?

    init(metrics: DiffMetrics) {
        self.metrics = metrics
        renderer = DiffLineRenderer(font: metrics.codeFont, advance: metrics.advance)
        columns = DiffColumns(metrics: metrics, mode: .changes, maxNumber: 1)
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }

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

    /// Redraws the fold rows when the visible part moves sideways or changes width: their text is
    /// centred in it, and scrolling only draws the newly exposed strip.
    @objc private func clipViewDidChange(_ notification: Notification) {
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
        needsDisplay = true
    }

    /// Redraws rows whose cursor fill changed.
    private func redraw(_ indices: [Int]) {
        for index in indices where index < layout.rowCount {
            setNeedsDisplay(
                NSRect(x: 0, y: layout.top(of: index), width: bounds.width, height: layout.height(of: index))
            )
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
            case .fold(let fold): drawFold(fold, top: top, isCursor: showsCursor && cursorRow == index)
            }
        }
    }

    private func drawLine(_ line: DiffRowLine, index: Int, top: CGFloat, in context: CGContext) {
        let rowRect = NSRect(x: 0, y: top, width: bounds.width, height: metrics.rowHeight)
        let isCursor = showsCursor && cursorRow == index
        let isPicked = selectedRows?.contains(index) == true
        if let fill = isCursor ? cursorFill(for: line.kind) : (mode == .final ? nil : Self.fill(for: line.kind)) {
            fill.setFill()
            rowRect.fill(using: .sourceOver)
        }
        if isPicked {
            Theme.Color.diffSelection.nsColor.setFill()
            NSRect(x: selectionX, y: top, width: bounds.width - selectionX, height: metrics.rowHeight).fill()
        }
        if noteLines.contains(line.id), line.id != hiddenNoteLine {
            drawCentered("●", color: Theme.Color.accent.nsColor, x: columns.noteX, width: metrics.noteColumn, top: top)
        }
        let numberColor = (isCursor || isPicked ? Theme.Color.textBody : Theme.Color.textFaint).nsColor
        if let right = columns.oldNumberRight, let number = line.oldNumber {
            drawRightAligned(String(number), color: numberColor, right: right, top: top)
        }
        if let number = line.newNumber {
            drawRightAligned(String(number), color: numberColor, right: columns.newNumberRight, top: top)
        }
        if mode == .final {
            drawFinalMarker(line.finalMarker, top: top)
        } else {
            drawSign(for: line.kind, top: top)
        }
        let prepared = lineCache[index] ?? prepare(line, index: index, picked: isPicked)
        lineCache[index] = prepared
        renderer.draw(prepared, x: columns.codeX, rowTop: top, baseline: metrics.baseline, in: context)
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
            highlights.append(LineHighlight(range: textSelection.range, style: .selection))
        }
        return renderer.line(
            line.text,
            color: Theme.Color.textTerminal.nsColor,
            tokens: syntaxColors.tokens(for: line.id),
            highlights: highlights
        )
    }

    /// Where the selection colour starts: the sign column, or right after the bar in Final.
    private var selectionX: CGFloat {
        mode == .final ? columns.signX + metrics.finalBarWidth : columns.signX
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

    private func drawSign(for kind: DiffLine.Kind, top: CGFloat) {
        let sign: (String, NSColor)? =
            switch kind {
            case .added: ("+", Theme.Color.statusDone.nsColor)
            case .removed: ("\u{2212}", Theme.Color.statusError.nsColor)
            case .context: nil
            }
        guard let sign else { return }
        drawCentered(sign.0, color: sign.1, x: columns.signX, width: columns.signWidth, top: top)
    }

    private func drawFinalMarker(_ marker: FinalMarker?, top: CGFloat) {
        guard let marker else { return }
        let bar = NSRect(x: columns.signX, y: top, width: metrics.finalBarWidth, height: metrics.rowHeight)
        switch marker {
        case .added:
            Theme.Color.statusDone.nsColor.setFill()
            bar.fill()
        case .modified:
            Theme.Color.statusWorking.nsColor.setFill()
            bar.fill()
        case .cutAbove:
            Theme.Color.statusError.nsColor.setFill()
            NSRect(x: bar.minX, y: bar.minY, width: bar.width, height: metrics.finalCutHeight).fill()
        case .cutBelow:
            Theme.Color.statusError.nsColor.setFill()
            NSRect(x: bar.minX, y: bar.maxY - metrics.finalCutHeight, width: bar.width, height: metrics.finalCutHeight)
                .fill()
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

    private func drawFold(_ fold: DiffFold, top: CGFloat, isCursor: Bool) {
        let rect = NSRect(x: 0, y: top, width: bounds.width, height: metrics.foldHeight)
        (isCursor ? Theme.Color.diffCursorLine : Theme.Color.surfaceSidebar).nsColor.setFill()
        rect.fill()
        let color = Theme.Color.textMuted.nsColor
        let dashes = NSAttributedString(
            string: "\u{2508}\u{2508}\u{2508}\u{2508}",
            attributes: [.font: metrics.codeFont, .foregroundColor: color]
        )
        let label = NSAttributedString(
            string: fold.label,
            attributes: [.font: metrics.foldFont, .foregroundColor: color]
        )
        // Dashes on both sides keep the label itself in the middle. The group is centred in the visible
        // part, not the document, so it stays in view when a long line scrolls the diff sideways; a view
        // too narrow for it keeps the left inset.
        let visible = visibleRect
        let dashesWidth = dashes.size().width
        let gap = Theme.Space.s10
        let groupWidth = dashesWidth + gap + label.size().width + gap + dashesWidth
        let leftX = max(visible.minX + metrics.bannerInset, (visible.midX - groupWidth / 2).rounded())
        let labelX = leftX + dashesWidth + gap
        let rightX = leftX + groupWidth - dashesWidth
        // Centre by the glyphs, not by the line box: the dashes sit mid-way between ascender and
        // descender, the label's capitals around half the cap height above the baseline.
        let code = metrics.codeFont
        let fold = metrics.foldFont
        let dashesY = rect.midY - (code.ascender - code.descender) / 2
        dashes.draw(at: NSPoint(x: leftX, y: dashesY))
        label.draw(at: NSPoint(x: labelX, y: rect.midY - (fold.ascender - fold.capHeight / 2)))
        dashes.draw(at: NSPoint(x: rightX, y: dashesY))
    }

    private func drawPlaceholder() {
        let label = NSAttributedString(
            string: placeholder,
            attributes: [.font: Theme.Text.body.nsFont, .foregroundColor: Theme.Color.textMuted.nsColor]
        )
        let size = label.size()
        let visible = visibleRect
        label.draw(at: NSPoint(x: visible.midX - size.width / 2, y: (visible.midY - size.height / 2).rounded()))
    }

    private func textOrigin(x: CGFloat, top: CGFloat) -> NSPoint {
        // NSString drawing in a flipped view places the line's top at y; this centres the font in the row.
        NSPoint(x: x, y: top + metrics.baseline - metrics.codeFont.ascender)
    }

    private func drawRightAligned(_ text: String, color: NSColor, right: CGFloat, top: CGFloat) {
        let attributes: [NSAttributedString.Key: Any] = [.font: metrics.codeFont, .foregroundColor: color]
        let width = CGFloat(text.utf16.count) * metrics.advance
        (text as NSString).draw(at: textOrigin(x: right - width, top: top), withAttributes: attributes)
    }

    private func drawCentered(_ text: String, color: NSColor, x: CGFloat, width: CGFloat, top: CGFloat) {
        let attributes: [NSAttributedString.Key: Any] = [.font: metrics.codeFont, .foregroundColor: color]
        let size = (text as NSString).size(withAttributes: attributes)
        (text as NSString).draw(at: textOrigin(x: x + (width - size.width) / 2, top: top), withAttributes: attributes)
    }

    // MARK: - Mouse

    func hit(at point: NSPoint) -> Hit? {
        guard let index = layout.row(at: point.y) else { return nil }
        let offset = point.y - layout.top(of: index)
        switch rows[index] {
        case .fold(let fold):
            return fold.canExpand ? .fold(fold) : nil
        case .line(let line):
            // Below the line is its accessory view, which takes its own clicks.
            guard point.x < columns.gutterEnd, offset < metrics.rowHeight else { return nil }
            return .lineNumber(line)
        case .hunkHeader:
            return nil
        }
    }

    /// True when `x` is in the gutter: note dots and line numbers.
    func isInGutter(_ x: CGFloat) -> Bool {
        x < columns.gutterEnd
    }

    /// The UTF-16 offset in the code of row `index` nearest to `x`, `nil` for a row without code.
    func characterIndex(row index: Int, x: CGFloat) -> Int? {
        guard rows.indices.contains(index), let line = rows[index].line else { return nil }
        let prepared = lineCache[index] ?? prepare(line, index: index, picked: selectedRows?.contains(index) == true)
        lineCache[index] = prepared
        return prepared.characterIndex(at: x - columns.codeX)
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
        onMouse?(receivesMouse(at: event.locationInWindow) ? .moved : .exited, event)
    }

    override func mouseExited(with event: NSEvent) {
        onMouse?(.exited, event)
    }

    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(
            NSTrackingArea(
                rect: .zero,
                options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                owner: self
            )
        )
        super.updateTrackingAreas()
    }

    override func resetCursorRects() {
        let visible = visibleRect
        if selectsText {
            let text = NSRect(x: columns.gutterEnd, y: visible.minY, width: visible.maxX, height: visible.height)
            addCursorRect(rectClear(ofScrollersIn: text), cursor: .iBeam)
        }
        if gutterTakesClicks {
            addCursorRect(
                NSRect(x: 0, y: visible.minY, width: columns.gutterEnd, height: visible.height),
                cursor: .pointingHand
            )
        }
        for index in layout.rows(from: visible.minY, to: visible.maxY) {
            guard case .fold(let fold) = rows[index], fold.canExpand else { continue }
            let rect = NSRect(x: 0, y: layout.top(of: index), width: bounds.width, height: metrics.foldHeight)
            addCursorRect(rect, cursor: .pointingHand)
        }
    }
}
