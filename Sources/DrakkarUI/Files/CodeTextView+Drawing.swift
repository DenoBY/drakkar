import AppKit
import DrakkarCore

// MARK: - Drawing around the text

extension CodeTextView {
    // TextKit 2 draws the text in subviews above this view and fills the background itself
    // when `drawsBackground` is on, over anything drawn here; so the view fills it here.
    func drawUnderText(in rect: NSRect) {
        Theme.Color.surfaceTerminal.nsColor.setFill()
        bounds.intersection(rect).fill()
        // The band is under the caret's line, also with a selection; the selection colour paints over it.
        if let band = lineBand(at: caretLineOffset), band.intersects(rect) {
            Theme.Color.surfaceChrome.nsColor.setFill()
            band.fill()
        }
        underlay?(rect)
        if drawsGuides {
            drawIndentGuides(in: rect)
            drawRightMargin(in: rect)
        }
        Theme.Color.searchMatch.nsColor.setFill()
        for match in Self.ranges(matches, meeting: characterRange(in: rect)) where match != currentMatch {
            rects(for: match).forEach(fillMatch)
        }
        if let currentMatch {
            Theme.Color.searchMatchCurrent.nsColor.setFill()
            rects(for: currentMatch).forEach(fillMatch)
        }
    }

    /// Draws the indent guides of the lines in `rect`, each a point wide through the middle of its column.
    private func drawIndentGuides(in rect: NSRect) {
        let text = string as NSString
        let shown = characterRange(in: rect)
        var lines: [NSRange] = []
        var end = shown.location
        text.enumerateSubstrings(in: shown, options: [.byLines, .substringNotRequired]) { _, line, enclosing, _ in
            lines.append(line)
            end = NSMaxRange(enclosing)
        }
        guard let first = lines.first else { return }
        // A blank line at either end takes its guides from the lines beyond the rectangle.
        let indents =
            [indent(around: first.location, backwards: true)] + lines.map { indent(of: $0, in: text) }
            + [indent(around: end, backwards: false)]
        let openers = CodeGuides.openers(indentsAbove: indentsAbove(first.location))
        let columns = CodeGuides.columns(indents: indents, openers: openers).dropFirst().dropLast()
        let columnWidth = Self.columnWidth
        let originX = textContainerOrigin.x
        Theme.Color.editorIndentGuide.nsColor.setFill()
        for (line, guides) in zip(lines, columns) where !guides.isEmpty {
            guard let band = lineBand(at: line.location), band.intersects(rect) else { continue }
            for guide in guides {
                let x = (originX + (CGFloat(guide) + 0.5) * columnWidth).rounded(.down)
                NSRect(x: x, y: band.minY, width: 1, height: band.height).intersection(rect).fill()
            }
        }
    }

    /// Columns of a line's indentation, `nil` for a blank line.
    private func indent(of line: NSRange, in text: NSString) -> Int? {
        CodeGuides.indent(
            of: (line.location..<NSMaxRange(line)).lazy.map { text.character(at: $0) },
            tabColumns: FilesMetrics.tabColumns
        )
    }

    /// Indentation of the lines before `offset`, nearest first, up to one at column 0 or
    /// ``guideLookBack`` lines: a block opened further up loses its guide on screen.
    private func indentsAbove(_ offset: Int) -> [Int?] {
        let text = string as NSString
        var indents: [Int?] = []
        let options: NSString.EnumerationOptions = [.byLines, .substringNotRequired, .reverse]
        text.enumerateSubstrings(in: NSRange(0..<offset), options: options) { _, line, _, stop in
            let width = self.indent(of: line, in: text)
            indents.append(width)
            if width == 0 || indents.count >= Self.guideLookBack { stop.pointee = true }
        }
        return indents
    }

    /// How many lines above the screen are read for the blocks it is in.
    private static let guideLookBack = 5000

    /// The indentation of the nearest non-blank line before `offset` or from it on, `nil` when there is none.
    private func indent(around offset: Int, backwards: Bool) -> Int? {
        let text = string as NSString
        let range = backwards ? NSRange(0..<offset) : NSRange(offset..<text.length)
        var options: NSString.EnumerationOptions = [.byLines, .substringNotRequired]
        if backwards { options.insert(.reverse) }
        var found: Int?
        text.enumerateSubstrings(in: range, options: options) { _, line, _, stop in
            if let width = self.indent(of: line, in: text) {
                found = width
                stop.pointee = true
            }
        }
        return found
    }

    /// Draws the right margin just after its column, the full height of `rect`.
    private func drawRightMargin(in rect: NSRect) {
        let x = (textContainerOrigin.x + CGFloat(CodeGuides.rightMarginColumn) * Self.columnWidth).rounded(.down)
        let margin = NSRect(x: x, y: rect.minY, width: 1, height: rect.height).intersection(bounds)
        guard !margin.isEmpty else { return }
        Theme.Color.editorRightMargin.nsColor.setFill()
        margin.fill()
    }

    private static let matchRadius = DesignTokens.Radius.s2xs

    /// A match is a rounded pill inset from the line box and a point wider than the glyphs,
    /// so neighbouring characters are not butted against its edges.
    private func fillMatch(_ rect: NSRect) {
        NSBezierPath(roundedRect: rect.insetBy(dx: -1, dy: 1.5), xRadius: Self.matchRadius, yRadius: Self.matchRadius)
            .fill()
    }

    /// The text in `rect` by whole lines, with the newline after the last: only what meets it is
    /// laid out to draw, as a find for `e` in a long file has tens of thousands of matches.
    private func characterRange(in rect: NSRect) -> NSRange {
        let length = (string as NSString).length
        let first = characterIndexForInsertion(at: NSPoint(x: bounds.minX, y: rect.minY))
        let last = characterIndexForInsertion(at: NSPoint(x: bounds.maxX, y: rect.maxY))
        let start = max(0, min(first, last, length))
        let end = min(length, max(first, last) + 1)
        return NSRange(location: start, length: max(0, end - start))
    }

    /// The ranges that meet `range`, found by halving: `ranges` are in text order and do not overlap,
    /// as the matches of a find are.
    static func ranges(_ ranges: [NSRange], meeting range: NSRange) -> ArraySlice<NSRange> {
        var low = 0
        var high = ranges.count
        while low < high {
            let middle = (low + high) / 2
            if NSMaxRange(ranges[middle]) < range.location { low = middle + 1 } else { high = middle }
        }
        var end = low
        while end < ranges.count, ranges[end].location <= NSMaxRange(range) { end += 1 }
        return ranges[low..<end]
    }

    func drawOverText(in rect: NSRect) {
        let shown = characterRange(in: rect)
        for mark in marks
        where mark.range.location <= NSMaxRange(shown) && NSMaxRange(mark.range) >= shown.location {
            if mark.isDeprecated { drawStrike(through: mark, in: rect) }
            guard let color = mark.squiggle else { continue }
            for line in rects(for: mark.range) where line.intersects(rect) {
                drawSquiggle(under: line, color: color)
            }
        }
        if let definitionLink {
            Theme.Color.codeLink.nsColor.setFill()
            for line in rects(for: definitionLink) where line.intersects(rect) {
                NSRect(x: line.minX, y: Self.baseline(in: line), width: line.width, height: 1).fill()
            }
        }
    }

    /// Just under the glyphs' baseline in a line rectangle (flipped coordinates).
    private static func baseline(in rect: NSRect) -> CGFloat {
        rect.minY + centredBaseline + 1
    }

    // MARK: - Rendering attributes

    /// Draws the text of `range` again as the marks and the link have it now.
    ///
    /// Faded text and the link's colour are rendering attributes, drawn over the storage's syntax
    /// colours: they leave the text storage, undo and the document's saved state alone, and the
    /// syntax colouring, which rewrites the storage's colours on every edit, leaves them alone.
    /// They are added here rather than left to the validator: on macOS 26 invalidating rendering
    /// attributes does not run it again, so they never showed.
    func restyle(_ range: NSRange) {
        guard let layout = textLayoutManager, let textRange = textRange(for: range) else { return }
        // The link and the faded marks share the attribute: taking off one puts back the others.
        layout.removeRenderingAttribute(.foregroundColor, for: textRange)
        addRenderingAttributes(in: textRange, layout: layout)
        for rect in rects(for: range) {
            redrawText(in: rect, of: self)
        }
    }

    /// Draws the whole text again as the marks have it: an edit moves them all.
    func restyleAll() {
        guard let layout = textLayoutManager, let content = layout.textContentManager else { return }
        layout.removeRenderingAttribute(.foregroundColor, for: content.documentRange)
        addRenderingAttributes(in: content.documentRange, layout: layout)
        redrawText(in: visibleRect, of: self)
    }

    /// Adds the colours of the faded marks and the link that meet `range`: the link's over the
    /// faded one.
    ///
    /// The layout manager drops them when it lays a line out again, as after scrolling it out of
    /// view and back, and asks its validator for them then.
    func addRenderingAttributes(in range: NSTextRange, layout: NSTextLayoutManager) {
        guard let content = layout.textContentManager else { return }
        let start = content.offset(from: content.documentRange.location, to: range.location)
        let span = NSRange(location: start, length: content.offset(from: range.location, to: range.endLocation))
        for mark in marks where mark.isUnnecessary && NSIntersectionRange(mark.range, span).length > 0 {
            guard let markRange = textRange(for: mark.range), let shared = range.intersection(markRange) else {
                continue
            }
            layout.addRenderingAttribute(.foregroundColor, value: Theme.Color.textFaint.nsColor, for: shared)
        }
        guard let definitionLink, let linkRange = textRange(for: definitionLink),
            let shared = range.intersection(linkRange)
        else { return }
        layout.addRenderingAttribute(.foregroundColor, value: Theme.Color.codeLink.nsColor, for: shared)
    }

    // TextKit 2 draws each line in a subview of its own, which `needsDisplay` on this view leaves stale.
    private func redrawText(in rect: NSRect, of view: NSView) {
        for subview in view.subviews {
            let local = subview.convert(rect, from: view)
            guard subview.bounds.intersects(local) else { continue }
            subview.setNeedsDisplay(local)
            redrawText(in: local, of: subview)
        }
    }

    /// Strikes a deprecated mark's text through, a point thick, in the colour its glyphs are drawn in.
    ///
    /// TextKit 2 does not draw a strike-through rendering attribute, and one in the text storage
    /// would go into undo and be rewritten by the syntax colouring. The line lies under the text,
    /// which hides it only where a glyph of the same colour crosses it.
    private func drawStrike(through mark: CodeMark, in dirtyRect: NSRect) {
        guard let storage = textStorage else { return }
        let range = NSIntersectionRange(mark.range, NSRange(location: 0, length: storage.length))
        storage.enumerateAttribute(.foregroundColor, in: range) { value, run, _ in
            let color =
                if let definitionLink, NSIntersectionRange(run, definitionLink).length > 0 {
                    Theme.Color.codeLink.nsColor
                } else if mark.isUnnecessary {
                    Theme.Color.textFaint.nsColor
                } else {
                    value as? NSColor ?? Theme.Color.textTerminal.nsColor
                }
            color.setFill()
            for rect in rects(for: run) where rect.intersects(dirtyRect) {
                NSRect(x: rect.minX, y: rect.minY + Self.strikeOffset, width: rect.width, height: 1).fill()
            }
        }
    }

    private func drawSquiggle(under rect: NSRect, color: NSColor) {
        let height = FilesMetrics.squiggleHeight
        let step = FilesMetrics.squiggleStep
        let baseline = Self.baseline(in: rect)
        let path = NSBezierPath()
        var x = rect.minX
        path.move(to: NSPoint(x: x, y: baseline))
        var up = true
        let width = max(rect.width, step * 2)
        while x < rect.minX + width {
            x += step / 2
            path.line(to: NSPoint(x: x, y: baseline + (up ? height : 0)))
            up.toggle()
        }
        color.setStroke()
        path.lineWidth = Metrics.borderWidth
        path.stroke()
    }
}
