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
    /// The cache is dropped whole past this size; only a screenful of rows is ever needed at once.
    private static let lineCacheLimit = 4000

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
        needsDisplay = true
    }

    func invalidateAllRows() {
        lineCache = [:]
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
            let rowHits = hits.filter { $0.1.line == row.line && $0.1.range.overlaps(row.range) }
            drawRow(row, block: index, at: NSPoint(x: x, y: rowTop), hits: rowHits, in: context)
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
        in context: CGContext
    ) {
        let line = document.blocks[block].content.lines[row.line]
        let currentRange = hits.first { $0.0 == currentMatch }.map { clip($0.1.range, to: row.range) }
        let ctLine: CTLine
        if let currentRange {
            // The current hit changes the text colour, so this row is not cached.
            ctLine = CTLineCreateWithAttributedString(attributedRow(row, of: line, current: currentRange))
        } else {
            let key = RowKey(block: block, line: row.line, range: row.range)
            if let cached = lineCache[key] {
                ctLine = cached
            } else {
                ctLine = CTLineCreateWithAttributedString(attributedRow(row, of: line, current: nil))
                lineCache[key] = ctLine
            }
        }
        drawMarks(of: line, row: row, line: ctLine, origin: origin)
        for (index, match) in hits {
            let color = index == currentMatch ? Theme.Color.searchMatchCurrent : Theme.Color.searchMatch
            fillRange(clip(match.range, to: row.range), of: row, in: ctLine, origin: origin, color: color.nsColor)
        }
        draw(ctLine, x: origin.x, rowTop: origin.y, in: context)
    }

    /// Inline code and changed-word backgrounds.
    private func drawMarks(of line: TranscriptLine, row: TranscriptRow, line ctLine: CTLine, origin: NSPoint) {
        var offset = 0
        for run in line.runs {
            let length = run.text.utf16.count
            defer { offset += length }
            guard let mark = run.mark else { continue }
            let range = offset..<(offset + length)
            guard range.overlaps(row.range) else { continue }
            fillRange(clip(range, to: row.range), of: row, in: ctLine, origin: origin, color: style.color(mark))
        }
    }

    /// Fills the background of `range` (offsets in the line) of `row`, drawn at `origin`.
    private func fillRange(
        _ range: Range<Int>,
        of row: TranscriptRow,
        in ctLine: CTLine,
        origin: NSPoint,
        color: NSColor
    ) {
        guard !range.isEmpty else { return }
        let start = CTLineGetOffsetForStringIndex(ctLine, range.lowerBound - row.range.lowerBound, nil)
        let end = CTLineGetOffsetForStringIndex(ctLine, range.upperBound - row.range.lowerBound, nil)
        color.setFill()
        let rect = NSRect(x: origin.x + start, y: origin.y, width: end - start, height: style.lineHeight)
        NSBezierPath(roundedRect: rect, xRadius: Theme.Radius.xs, yRadius: Theme.Radius.xs).fill()
    }

    private func clip(_ range: Range<Int>, to bounds: Range<Int>) -> Range<Int> {
        range.clamped(to: bounds)
    }

    private func draw(_ line: CTLine, x: CGFloat, rowTop: CGFloat, in context: CGContext) {
        context.textPosition = CGPoint(x: x, y: rowTop + style.baseline)
        CTLineDraw(line, context)
    }

    /// The slice of a line's runs in `row`, with the current search hit in backdrop colour.
    private func attributedRow(_ row: TranscriptRow, of line: TranscriptLine, current: Range<Int>?)
        -> NSAttributedString
    {
        let result = NSMutableAttributedString()
        var offset = 0
        for run in line.runs {
            let length = run.text.utf16.count
            let range = offset..<(offset + length)
            offset += length
            guard range.overlaps(row.range) || (range.isEmpty && row.range.isEmpty) else { continue }
            let slice = range.clamped(to: row.range)
            let utf16 = run.text.utf16
            let start = utf16.index(utf16.startIndex, offsetBy: slice.lowerBound - range.lowerBound)
            let end = utf16.index(start, offsetBy: slice.count)
            let text = String(run.text[start..<end])
            result.append(
                NSAttributedString(
                    string: text,
                    attributes: [.font: style.font(for: run), .foregroundColor: style.color(run.ink)]
                )
            )
        }
        if let current, !current.isEmpty {
            let local = NSRange(location: current.lowerBound - row.range.lowerBound, length: current.count)
            result.addAttribute(.foregroundColor, value: Theme.Color.backdrop.nsColor, range: local)
        }
        return result
    }

    // MARK: - Mouse

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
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
        guard row.y <= y, block.content.lines[row.line].isToggle,
            point.x >= geometry.paddingLeft, point.x <= geometry.paddingLeft + geometry.contentWidth
        else { return nil }
        return index
    }
}
