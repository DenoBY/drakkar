import AppKit
import DrakkarCore

/// The document view of the transcript's scroll view: draws only the rows in the dirty rect.
final class TranscriptCanvas: NSView {
    let document: TranscriptDocument
    let style: TranscriptStyle
    /// The prompt block drawn with the accent edge.
    var currentPromptBlock: Int? {
        didSet {
            if currentPromptBlock != oldValue { needsDisplay = true }
        }
    }
    /// Index into ``TranscriptDocument/matches`` drawn as the current hit.
    var currentMatch: Int? {
        didSet {
            if currentMatch != oldValue { needsDisplay = true }
        }
    }
    /// Called when a fold label is clicked, with the block to fold or unfold.
    var onToggle: ((Int) -> Void)?

    private var lineCache: [RowKey: CTLine] = [:]
    /// Table borders and rules, which repeat across rows.
    private var borderCache: [String: CTLine] = [:]
    /// The strip whose scroll bar is being dragged.
    private var barDrag: BarDrag?
    /// What the scroll gesture under way scrolls.
    private var wheelTarget: WheelTarget?
    /// The cache is dropped whole past this size; only a screenful of rows is ever needed at once.
    private static let lineCacheLimit = 4000

    /// A slice of a line: a row of text or a cell's part of a table row.
    private struct RowKey: Hashable {
        var block: Int
        var line: Int
        var range: Range<Int>
    }

    init(document: TranscriptDocument, style: TranscriptStyle) {
        self.document = document
        self.style = style
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }

    /// Forgets drawn rows of blocks from `first` on, after their content changed.
    func invalidateRows(from first: Int) {
        lineCache = lineCache.filter { $0.key.block < first }
        barDrag = nil
        needsDisplay = true
    }

    func invalidateAllRows() {
        lineCache = [:]
        barDrag = nil
        needsDisplay = true
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        Theme.Color.surfaceTerminal.nsColor.setFill()
        dirtyRect.fill()
        guard let geometry = document.geometry, let context = NSGraphicsContext.current?.cgContext,
            let first = document.block(at: dirtyRect.minY - geometry.paddingTop)
        else { return }
        if lineCache.count > Self.lineCacheLimit {
            lineCache = [:]
        }
        if borderCache.count > Self.lineCacheLimit {
            borderCache = [:]
        }
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        let hits = visibleHits(from: first, to: dirtyRect.maxY, geometry: geometry)
        let pass = DrawPass(geometry: geometry, context: context, dirtyRect: dirtyRect)
        for index in first..<document.blocks.count {
            let top = geometry.paddingTop + document.tops[index]
            if top > dirtyRect.maxY { break }
            drawBlock(index, top: top, hits: hits[index] ?? [], pass: pass)
        }
    }

    /// Search hits of the blocks in view, by block, with the index of each hit.
    private func visibleHits(
        from first: Int,
        to maxY: CGFloat,
        geometry: TranscriptGeometry
    ) -> [Int: [(Int, TranscriptDocument.Match)]] {
        let matches = document.matches
        guard !matches.isEmpty else { return [:] }
        var low = 0
        var high = matches.count
        while low < high {
            let mid = (low + high) / 2
            if matches[mid].block < first { low = mid + 1 } else { high = mid }
        }
        var hits: [Int: [(Int, TranscriptDocument.Match)]] = [:]
        var index = low
        while index < matches.count {
            let match = matches[index]
            if geometry.paddingTop + document.tops[match.block] > maxY { break }
            hits[match.block, default: []].append((index, match))
            index += 1
        }
        return hits
    }

    /// What one `draw(_:)` call draws into.
    private struct DrawPass {
        let geometry: TranscriptGeometry
        let context: CGContext
        let dirtyRect: NSRect
    }

    private func drawBlock(_ index: Int, top: CGFloat, hits: [(Int, TranscriptDocument.Match)], pass: DrawPass) {
        let geometry = pass.geometry
        let context = pass.context
        let dirtyRect = pass.dirtyRect
        let block = document.blocks[index]
        let layout = block.layout
        if let card = layout.card {
            drawCard(card, top: top, block: index, geometry: geometry)
        }
        let firstRow = layout.firstRow(below: dirtyRect.minY - top, lineHeight: geometry.lineHeight)
        for rowIndex in firstRow..<layout.rows.count {
            let row = layout.rows[rowIndex]
            let rowTop = top + row.y
            if rowTop > dirtyRect.maxY { break }
            let line = block.content.lines[row.line]
            if case .foldLabel(let isOpen) = row.kind {
                let origin = NSPoint(x: geometry.textX(level: line.level), y: rowTop)
                drawFoldLabel(isOpen: isOpen, block: index, at: origin, in: context)
                continue
            }
            let x = textX(of: line, row: row, card: layout.card != nil, geometry: geometry)
            if let fill = line.fill {
                style.color(fill).setFill()
                NSRect(x: geometry.paddingLeft, y: rowTop, width: geometry.contentWidth, height: geometry.lineHeight)
                    .fill()
            }
            if row.isFirst, let gutter = line.gutter {
                drawGutter(gutter, x: x - geometry.gutterWidth, rowTop: rowTop, in: context)
            }
            if layout.card != nil, row.isFirst, row.line == 0 {
                drawPromptMarker(content: block.content, rowTop: rowTop, geometry: geometry, in: context)
            }
            let rowHits = hits.filter { $0.1.line == row.line && row.overlaps($0.1.range) }
            guard let strip = layout.strip(holding: rowIndex) else {
                drawRow(row, block: index, at: NSPoint(x: x, y: rowTop), hits: rowHits, pass: pass)
                continue
            }
            NSGraphicsContext.saveGraphicsState()
            NSRect(x: strip.x, y: rowTop, width: strip.visibleWidth, height: geometry.lineHeight).clip()
            let offset = document.offset(of: strip, block: index)
            drawRow(row, block: index, at: NSPoint(x: x - offset, y: rowTop), hits: rowHits, pass: pass)
            NSGraphicsContext.restoreGraphicsState()
        }
        for strip in layout.strips where top + strip.barY <= dirtyRect.maxY {
            drawBar(of: strip, block: index, top: top, geometry: geometry)
        }
    }

    private func textX(of line: TranscriptLine, row: TranscriptRow, card: Bool, geometry: TranscriptGeometry)
        -> CGFloat
    {
        if card {
            return geometry.paddingLeft + geometry.cardPadding.width + geometry.cardMarkerWidth
        }
        let hanging = row.isFirst ? 0 : CGFloat(line.hanging) * geometry.charWidth
        return geometry.textX(level: line.level) + hanging
    }

    private func drawCard(_ card: ClosedRange<CGFloat>, top: CGFloat, block: Int, geometry: TranscriptGeometry) {
        let rect = NSRect(
            x: geometry.paddingLeft,
            y: top + card.lowerBound,
            width: geometry.contentWidth,
            height: card.upperBound - card.lowerBound
        )
        let path = NSBezierPath(roundedRect: rect, xRadius: Theme.Radius.sm, yRadius: Theme.Radius.sm)
        Theme.Color.surfaceChrome.nsColor.setFill()
        path.fill()
        guard block == currentPromptBlock else { return }
        NSGraphicsContext.saveGraphicsState()
        path.addClip()
        Theme.Color.accent.nsColor.setFill()
        NSRect(x: rect.minX, y: rect.minY, width: TranscriptStyle.currentEdgeWidth, height: rect.height).fill()
        NSGraphicsContext.restoreGraphicsState()
    }

    /// `>` at the left of a prompt card and its time at the right.
    private func drawPromptMarker(
        content: TranscriptBlockContent,
        rowTop: CGFloat,
        geometry: TranscriptGeometry,
        in context: CGContext
    ) {
        let markerX = geometry.paddingLeft + geometry.cardPadding.width
        let marker = NSAttributedString(
            string: ">",
            attributes: [.font: style.font, .foregroundColor: style.color(.muted)]
        )
        draw(CTLineCreateWithAttributedString(marker), x: markerX, rowTop: rowTop, in: context)
        guard case .prompt(let time?) = content.kind else { return }
        let label = NSAttributedString(
            string: time,
            attributes: [.font: style.timeFont, .foregroundColor: style.color(.muted)]
        )
        let line = CTLineCreateWithAttributedString(label)
        let width = CTLineGetTypographicBounds(line, nil, nil, nil)
        let right = geometry.paddingLeft + geometry.contentWidth - geometry.cardPadding.width
        draw(line, x: right - width, rowTop: rowTop, in: context)
    }

    private func drawGutter(_ gutter: TranscriptGutter, x: CGFloat, rowTop: CGFloat, in context: CGContext) {
        let glyph = NSAttributedString(
            string: gutter.glyph,
            attributes: [.font: style.font, .foregroundColor: style.color(gutter.ink)]
        )
        draw(CTLineCreateWithAttributedString(glyph), x: x, rowTop: rowTop, in: context)
    }

    private func drawRow(
        _ row: TranscriptRow,
        block: Int,
        at origin: NSPoint,
        hits: [(Int, TranscriptDocument.Match)],
        pass: DrawPass
    ) {
        switch row.kind {
        case .text:
            let slice = RowKey(block: block, line: row.line, range: row.range)
            drawSlice(slice, at: origin, hits: hits, in: pass.context)
        case .tableRule(let rule, let widths):
            drawBorder(TranscriptTable.rule(rule, widths: widths), at: origin, in: pass.context)
        case .tableCells(let cells, let widths):
            drawBorder(TranscriptTable.borders(widths: widths), at: origin, in: pass.context)
            for (cell, column) in zip(cells, TranscriptTable.cellColumns(widths: widths)) where !cell.isEmpty {
                let cellOrigin = NSPoint(x: origin.x + CGFloat(column) * pass.geometry.charWidth, y: origin.y)
                let cellHits = hits.filter { $0.1.range.overlaps(cell) }
                let slice = RowKey(block: block, line: row.line, range: cell)
                drawSlice(slice, at: cellOrigin, hits: cellHits, in: pass.context)
            }
        case .foldLabel:
            // Drawn by the block, without the fill and gutter of its line.
            break
        }
    }

    /// Draws a slice of a line's text at `origin`, with its marks and search hits.
    private func drawSlice(
        _ slice: RowKey,
        at origin: NSPoint,
        hits: [(Int, TranscriptDocument.Match)],
        in context: CGContext
    ) {
        let range = slice.range
        let line = document.blocks[slice.block].content.lines[slice.line]
        let currentRange = hits.first { $0.0 == currentMatch }.map { $0.1.range.clamped(to: range) }
        let ctLine: CTLine
        if let currentRange {
            // The current hit changes the text colour, so this slice is not cached.
            ctLine = CTLineCreateWithAttributedString(attributedSlice(range, of: line, current: currentRange))
        } else {
            if let cached = lineCache[slice] {
                ctLine = cached
            } else {
                ctLine = CTLineCreateWithAttributedString(attributedSlice(range, of: line, current: nil))
                lineCache[slice] = ctLine
            }
        }
        drawMarks(of: line, slice: range, line: ctLine, origin: origin)
        for (hitIndex, match) in hits {
            let color = hitIndex == currentMatch ? Theme.Color.searchMatchCurrent : Theme.Color.searchMatch
            fillRange(match.range.clamped(to: range), of: range, in: ctLine, origin: origin, color: color.nsColor)
        }
        draw(ctLine, x: origin.x, rowTop: origin.y, in: context)
    }

    /// `… +N lines` or `▾ N more lines` under the rows a fold keeps.
    private func drawFoldLabel(isOpen: Bool, block: Int, at origin: NSPoint, in context: CGContext) {
        let label = NSAttributedString(
            string: TranscriptWords.foldLabel(hidden: document.foldedRows(of: block), isOpen: isOpen),
            attributes: [.font: style.font, .foregroundColor: style.color(.muted)]
        )
        draw(CTLineCreateWithAttributedString(label), x: origin.x, rowTop: origin.y, in: context)
    }

    /// Table box lines in the faint colour.
    private func drawBorder(_ text: String, at origin: NSPoint, in context: CGContext) {
        let ctLine: CTLine
        if let cached = borderCache[text] {
            ctLine = cached
        } else {
            let string = NSAttributedString(
                string: text,
                attributes: [.font: style.font, .foregroundColor: style.color(.faint)]
            )
            ctLine = CTLineCreateWithAttributedString(string)
            borderCache[text] = ctLine
        }
        draw(ctLine, x: origin.x, rowTop: origin.y, in: context)
    }

    /// Inline code and changed-word backgrounds, and lines through struck text.
    private func drawMarks(of line: TranscriptLine, slice: Range<Int>, line ctLine: CTLine, origin: NSPoint) {
        var offset = 0
        for run in line.runs {
            let length = run.text.utf16.count
            defer { offset += length }
            let range = offset..<(offset + length)
            guard range.overlaps(slice) else { continue }
            if let mark = run.mark {
                fillRange(range.clamped(to: slice), of: slice, in: ctLine, origin: origin, color: style.color(mark))
            }
            if run.isStruck {
                strike(range.clamped(to: slice), of: slice, in: ctLine, origin: origin, color: style.color(run.ink))
            }
        }
    }

    /// Draws a line through `range` of `slice` at the middle of the lowercase letters; Core Text
    /// draws no strikethrough itself.
    private func strike(_ range: Range<Int>, of slice: Range<Int>, in ctLine: CTLine, origin: NSPoint, color: NSColor) {
        let start = CTLineGetOffsetForStringIndex(ctLine, range.lowerBound - slice.lowerBound, nil)
        let end = CTLineGetOffsetForStringIndex(ctLine, range.upperBound - slice.lowerBound, nil)
        let thickness = max(1, style.font.underlineThickness)
        let y = origin.y + style.baseline - style.font.xHeight / 2 - thickness / 2
        color.setFill()
        NSRect(x: origin.x + start, y: y, width: end - start, height: thickness).fill()
    }

    /// Fills the background of `range` (offsets in the line) of `slice`, drawn at `origin`.
    private func fillRange(
        _ range: Range<Int>,
        of slice: Range<Int>,
        in ctLine: CTLine,
        origin: NSPoint,
        color: NSColor
    ) {
        guard !range.isEmpty else { return }
        let start = CTLineGetOffsetForStringIndex(ctLine, range.lowerBound - slice.lowerBound, nil)
        let end = CTLineGetOffsetForStringIndex(ctLine, range.upperBound - slice.lowerBound, nil)
        color.setFill()
        let rect = NSRect(x: origin.x + start, y: origin.y, width: end - start, height: style.lineHeight)
        NSBezierPath(roundedRect: rect, xRadius: Theme.Radius.xs, yRadius: Theme.Radius.xs).fill()
    }

    private func draw(_ line: CTLine, x: CGFloat, rowTop: CGFloat, in context: CGContext) {
        context.textPosition = CGPoint(x: x, y: rowTop + style.baseline)
        CTLineDraw(line, context)
    }

    /// The `slice` of a line's runs, with the current search hit in backdrop colour.
    private func attributedSlice(_ slice: Range<Int>, of line: TranscriptLine, current: Range<Int>?)
        -> NSAttributedString
    {
        let result = NSMutableAttributedString()
        var offset = 0
        for run in line.runs {
            let length = run.text.utf16.count
            let range = offset..<(offset + length)
            offset += length
            guard range.overlaps(slice) || (range.isEmpty && slice.isEmpty) else { continue }
            let part = range.clamped(to: slice)
            let utf16 = run.text.utf16
            let start = utf16.index(utf16.startIndex, offsetBy: part.lowerBound - range.lowerBound)
            let end = utf16.index(start, offsetBy: part.count)
            let text = String(run.text[start..<end])
            result.append(
                NSAttributedString(
                    string: text,
                    attributes: [.font: style.font(for: run), .foregroundColor: style.color(run.ink)]
                )
            )
        }
        if let current, !current.isEmpty {
            let local = NSRange(location: current.lowerBound - slice.lowerBound, length: current.count)
            result.addAttribute(.foregroundColor, value: Theme.Color.backdrop.nsColor, range: local)
        }
        return result
    }

    // MARK: - Mouse

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if beginBarDrag(at: point) { return }
        guard let block = toggleBlock(at: point) else {
            super.mouseDown(with: event)
            return
        }
        onToggle?(block)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if trackingAreas.isEmpty {
            addTrackingArea(
                NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self)
            )
        }
    }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        (toggleBlock(at: point) != nil ? NSCursor.pointingHand : NSCursor.arrow).set()
    }

    /// The block whose fold label is under `point`.
    private func toggleBlock(at point: NSPoint) -> Int? {
        guard let geometry = document.geometry,
            let index = document.block(at: point.y - geometry.paddingTop)
        else { return nil }
        let block = document.blocks[index]
        let y = point.y - geometry.paddingTop - document.tops[index]
        let rowIndex = block.layout.firstRow(below: y, lineHeight: geometry.lineHeight)
        guard rowIndex < block.layout.rows.count else { return nil }
        let row = block.layout.rows[rowIndex]
        let isLabel = if case .foldLabel = row.kind { true } else { false }
        guard row.y <= y, isLabel || block.content.lines[row.line].isToggle,
            point.x >= geometry.paddingLeft, point.x <= geometry.paddingLeft + geometry.contentWidth
        else { return nil }
        return index
    }

    // MARK: - Sideways scrolling

    /// A strip of a block, found again by its first line after a layout.
    private struct StripTarget: Equatable {
        var block: Int
        var line: Int
    }

    private enum WheelTarget {
        case transcript
        case strip(StripTarget)
    }

    private struct BarDrag {
        var target: StripTarget
        var startX: CGFloat
        var startOffset: CGFloat
    }

    private func strip(_ target: StripTarget) -> TranscriptStrip? {
        guard document.blocks.indices.contains(target.block) else { return nil }
        return document.blocks[target.block].layout.strips.first { $0.line == target.line }
    }

    /// A strip under the pointer.
    private struct StripHit {
        var target: StripTarget
        var strip: TranscriptStrip
        /// Top of the strip's block in the view.
        var top: CGFloat
    }

    /// The strip under `point` with its scroll bar.
    private func strip(at point: NSPoint) -> StripHit? {
        guard let geometry = document.geometry,
            let index = document.block(at: point.y - geometry.paddingTop)
        else { return nil }
        let layout = document.blocks[index].layout
        let top = geometry.paddingTop + document.tops[index]
        let y = point.y - top
        for strip in layout.strips {
            let rows = layout.rows[strip.rows.lowerBound].y...(strip.barY + geometry.stripBarSpace)
            if rows.contains(y), point.x >= strip.x, point.x <= strip.x + strip.visibleWidth {
                return StripHit(target: StripTarget(block: index, line: strip.line), strip: strip, top: top)
            }
        }
        return nil
    }

    /// The track and thumb of the scroll bar of `strip`, in the block at `top`.
    private func barRects(of strip: TranscriptStrip, block: Int, top: CGFloat, geometry: TranscriptGeometry)
        -> (track: NSRect, thumb: NSRect)
    {
        let height = TranscriptStyle.stripBarHeight
        let track = NSRect(
            x: strip.x,
            y: top + strip.barY + (geometry.stripBarSpace - height) / 2,
            width: strip.visibleWidth,
            height: height
        )
        let width = max(TranscriptStyle.stripThumbMinWidth, track.width * strip.visibleWidth / strip.contentWidth)
        let progress = strip.maxOffset > 0 ? document.offset(of: strip, block: block) / strip.maxOffset : 0
        let thumb = NSRect(
            x: track.minX + progress * (track.width - width),
            y: track.minY,
            width: width,
            height: height
        )
        return (track, thumb)
    }

    private func drawBar(of strip: TranscriptStrip, block: Int, top: CGFloat, geometry: TranscriptGeometry) {
        if let fill = strip.fill {
            style.color(fill).setFill()
            NSRect(
                x: geometry.paddingLeft,
                y: top + strip.barY,
                width: geometry.contentWidth,
                height: geometry.stripBarSpace
            )
            .fill()
        }
        let (track, thumb) = barRects(of: strip, block: block, top: top, geometry: geometry)
        let radius = TranscriptStyle.stripBarHeight / 2
        // On a code block the track would vanish into the fill, so it takes the divider colour there.
        (strip.fill == nil ? Theme.Color.surfaceChrome : Theme.Color.borderDivider).nsColor.setFill()
        NSBezierPath(roundedRect: track, xRadius: radius, yRadius: radius).fill()
        Theme.Color.borderControl.nsColor.setFill()
        NSBezierPath(roundedRect: thumb, xRadius: radius, yRadius: radius).fill()
    }

    /// Scrolls `target` sideways to `offset` and redraws it.
    private func scroll(_ target: StripTarget, to offset: CGFloat) {
        guard let strip = strip(target), let geometry = document.geometry else { return }
        document.setOffset(offset, of: strip, block: target.block)
        let layout = document.blocks[target.block].layout
        let top = geometry.paddingTop + document.tops[target.block]
        let minY = top + layout.rows[strip.rows.lowerBound].y
        setNeedsDisplay(
            NSRect(x: 0, y: minY, width: bounds.width, height: top + strip.barY + geometry.stripBarSpace - minY)
        )
    }

    // A gesture that goes mostly sideways over a wide strip scrolls the strip, any other one the
    // transcript; it keeps the direction it started with, momentum included.
    override func scrollWheel(with event: NSEvent) {
        if event.phase.contains(.began) || event.phase.contains(.mayBegin)
            || (event.phase.isEmpty && event.momentumPhase.isEmpty)
        {
            wheelTarget = nil
        }
        let deltaX = event.scrollingDeltaX
        let deltaY = event.scrollingDeltaY
        if wheelTarget == nil, deltaX != 0 || deltaY != 0 {
            let point = convert(event.locationInWindow, from: nil)
            let target = abs(deltaX) > abs(deltaY) ? strip(at: point)?.target : nil
            wheelTarget = target.map(WheelTarget.strip) ?? .transcript
        }
        guard case .strip(let target) = wheelTarget, let strip = strip(target) else {
            super.scrollWheel(with: event)
            return
        }
        let step = event.hasPreciseScrollingDeltas ? deltaX : deltaX * style.lineHeight
        scroll(target, to: document.offset(of: strip, block: target.block) - step)
    }

    /// Starts dragging the scroll bar under `point`; a click beside the thumb first moves it there.
    private func beginBarDrag(at point: NSPoint) -> Bool {
        guard let geometry = document.geometry, let hit = strip(at: point), point.y >= hit.top + hit.strip.barY
        else { return false }
        let (target, strip, top) = (hit.target, hit.strip, hit.top)
        let (track, thumb) = barRects(of: strip, block: target.block, top: top, geometry: geometry)
        if point.x < thumb.minX || point.x > thumb.maxX {
            let progress = (point.x - track.minX - thumb.width / 2) / max(1, track.width - thumb.width)
            scroll(target, to: progress * strip.maxOffset)
        }
        barDrag = BarDrag(target: target, startX: point.x, startOffset: document.offset(of: strip, block: target.block))
        return true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let drag = barDrag, let strip = strip(drag.target), let geometry = document.geometry else {
            super.mouseDragged(with: event)
            return
        }
        let point = convert(event.locationInWindow, from: nil)
        let top = geometry.paddingTop + document.tops[drag.target.block]
        let (track, thumb) = barRects(of: strip, block: drag.target.block, top: top, geometry: geometry)
        let travel = max(1, track.width - thumb.width)
        scroll(drag.target, to: drag.startOffset + (point.x - drag.startX) * strip.maxOffset / travel)
    }

    override func mouseUp(with event: NSEvent) {
        guard barDrag != nil else {
            super.mouseUp(with: event)
            return
        }
        barDrag = nil
    }
}
