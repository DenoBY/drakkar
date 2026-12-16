import AppKit
import DrakkarCore
import DrakkarState

/// The command of the code view that every owner carries out.
@MainActor
protocol CodeTextViewSaving: AnyObject {
    /// ⌘S, as File › Save has it.
    func codeViewSave()
}

/// The rest of the code view's commands, which a file's editor carries out: an owner that only saves, as an editor
/// of Settings, leaves the view's find, completion, definitions and the context menu's file items off.
@MainActor
protocol CodeTextViewCommands: CodeTextViewSaving {
    /// ⌘F; with `replace`, ⌘R.
    func codeViewFind(replace: Bool)
    /// ⌘G and ⇧⌘G.
    func codeViewFindNext(backwards: Bool)
    /// Esc when no popup of the view is open; true when it closed something (the find bar).
    func codeViewCancel() -> Bool
    /// The context menu's "Go to definition" at a text offset.
    func codeViewGoToDefinition(at offset: Int)
    /// The mouse moved over the text or ⌘ changed: the character under the mouse, `nil` off the text.
    func codeViewHover(at offset: Int?, isCommandDown: Bool)
    /// ⌘-click on a character; true when it went to a definition, false leaves the click to the text.
    func codeViewCommandClick(at offset: Int) -> Bool
    /// A key the completion list may want: ↑ ↓ ↵ ⇥ Esc; true when it was taken.
    func codeViewCompletionKey(_ key: CodeTextView.CompletionKey) -> Bool
    /// ⌃Space.
    func codeViewRequestCompletion()
    /// ⇥ while a snippet's placeholders are active; true when it moved.
    func codeViewNextPlaceholder() -> Bool
    /// The context menu is opening: what it offers for the file.
    func codeViewMenuWillOpen() -> CodeMenuContext
    /// Open in Review from the context menu.
    func codeViewOpenInReview()
    /// Ask about lines or Ask about file from the context menu.
    func codeViewAsk()
    /// The text gave up the keyboard focus: another pane, tab or window took it.
    func codeViewFocusLost()
}

/// The file side of the editor's context menu: what only the pane knows.
struct CodeMenuContext {
    /// Open in Review, by how the file stands in git.
    enum Review {
        /// Not a git repository: the menu has no such item.
        case unavailable
        /// Shown but disabled: nothing to review in this file.
        case unchanged
        case changed
    }

    /// The file's language server finds definitions.
    var hasDefinition = false
    var review = Review.unavailable
    /// Absolute path of the file, for Copy path.
    var path: String
    /// The shortcut Settings › Keymap gives Replace.
    var replaceKeys: String?
    /// The lines Ask about lines names, `nil` for Ask about file.
    var askLines: ClosedRange<Int>?
    /// The shortcut Settings › Keymap gives Ask.
    var askKeys: String?
}

/// The editor's menu commands, for the app menu's Save and Find items.
@MainActor
@objc package protocol EditorMenuCommands {
    /// File › Save (⌘S).
    func saveFile(_ sender: Any?)
    /// Edit › Find… (⌘F).
    func findInFile(_ sender: Any?)
    /// Edit › Replace… (⌘R).
    func replaceInFile(_ sender: Any?)
}

/// The editor's text view: TextKit 2, mono code on 22-point lines, the Darcula colours.
///
/// It draws the caret line band, indent guides and the right margin, search matches, diagnostic
/// squiggles and the strike-through of deprecated code itself; syntax colours are attributes of the
/// text storage, faded unused code and the ⌘-hover link rendering attributes over them.
final class CodeTextView: NSTextView, EditorMenuCommands {
    /// Keys the completion list handles while it is open.
    enum CompletionKey {
        case up
        case down
        case accept
        case tab
        case cancel
    }

    /// What the view wants in sight: a range of its text, or a rectangle of its own.
    enum SightRequest {
        case range(NSRange)
        case rect(NSRect)
    }

    weak var commands: (any CodeTextViewSaving)?
    /// The owner's commands besides saving; `nil` for an owner that only saves.
    var fileCommands: (any CodeTextViewCommands)? { commands as? any CodeTextViewCommands }
    /// Controls floating over the text, such as the Markdown mode switch: the I-beam stays off them.
    var controlsOnTop: [NSView] = [] {
        didSet { window?.invalidateCursorRects(for: self) }
    }
    /// Search matches to fill, the current one in its own colour; the text on them keeps its colours.
    var matches: [NSRange] = [] {
        didSet { needsDisplay = true }
    }
    var currentMatch: NSRange? {
        didSet { needsDisplay = true }
    }
    /// Diagnostics on the text: squiggles, faded and struck-through text, and the tooltip over them.
    var marks: [CodeMark] = [] {
        didSet {
            guard marks != oldValue else { return }
            needsDisplay = true
            if marks.filter(\.isUnnecessary) != oldValue.filter(\.isUnnecessary) { restyleAll() }
            updateToolTip()
        }
    }
    /// Indentation inserted by ⇥ and kept by ↵.
    var indentUnit = "    "
    /// Draws indent guides and the right margin: a file's code has them, other text does not.
    var drawsGuides = false {
        didSet { needsDisplay = true }
    }
    /// Width of the longest line with its padding: the view is never narrower.
    var widestLineWidth: CGFloat = 0
    /// The size the view keeps whatever AppKit or TextKit 2 ask, for an owner that lays out wrapped text itself.
    ///
    /// AppKit gives the view the clip view's width on each tile, which throws the layout of every wrapped line
    /// away, and its own guess at the height.
    var keptSize: NSSize?
    /// Paints under the text, over the background and the caret line band, in the dirty rectangle given:
    /// the fills and outlines of the changes in the Merge… editor's result.
    var underlay: ((NSRect) -> Void)?
    /// Scrolls in place of AppKit for a code view that is not its scroll view's document and whose rows scroll by
    /// a rule of their own, as the Merge… editor's result: gets what typing, the arrows, ⇞ ⇟ and a drag past the
    /// edge want in sight, returns whether it scrolled.
    var bringsIntoSight: ((SightRequest) -> Bool)?
    /// The ⌘-hover link: an identifier with a definition, in the link colour, underlined, under
    /// the pointing hand.
    var definitionLink: NSRange? {
        didSet {
            guard definitionLink != oldValue else { return }
            oldValue.map(restyle)
            definitionLink.map(restyle)
            needsDisplay = true
            if isMouseOverText { setTextCursor() }
        }
    }
    private var isMouseOverText = false
    private var flagsMonitor: Any?
    /// The caret of a non-empty selection, which AppKit hides: it stays at the end that moves,
    /// in the colour and blink of AppKit's own.
    private let selectionCaret = NSTextInsertionIndicator()
    // The layout manager holds its delegate weakly.
    private let fragmentSource = CodeLayoutDelegate(centredBaseline: CodeTextView.centredBaseline)
    /// Where the caret of the selection stands, one of its ends.
    private(set) var selectionCaretOffset = 0
    /// The selection changes by ⇧ and an arrow or by the mouse, which keep its anchor.
    private var extendsSelection = false
    /// A double or triple click: its word or line is a new selection, the caret at its end.
    private var selectsUnit = false

    static func make() -> CodeTextView {
        let view = CodeTextView(usingTextLayoutManager: true)
        view.configure()
        return view
    }

    private func configure() {
        let font = FilesFonts.code
        isRichText = false
        textLayoutManager?.delegate = fragmentSource
        textLayoutManager?.renderingAttributesValidator = { [weak self] layout, fragment in
            self?.addRenderingAttributes(in: fragment.rangeInElement, layout: layout)
        }
        importsGraphics = false
        allowsUndo = true
        usesFindBar = false
        usesFontPanel = false
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isAutomaticTextReplacementEnabled = false
        isAutomaticSpellingCorrectionEnabled = false
        isContinuousSpellCheckingEnabled = false
        isGrammarCheckingEnabled = false
        isAutomaticLinkDetectionEnabled = false
        isAutomaticDataDetectionEnabled = false
        isAutomaticTextCompletionEnabled = false
        writingToolsBehavior = .none
        smartInsertDeleteEnabled = false
        drawsBackground = false
        backgroundColor = Theme.Color.surfaceTerminal.nsColor
        insertionPointColor = Theme.Color.textBody.nsColor
        selectedTextAttributes = [.backgroundColor: Theme.Color.termSelection.nsColor]
        textContainerInset = NSSize(width: FilesMetrics.codePadding, height: 0)
        textContainer?.lineFragmentPadding = 0
        textContainer?.widthTracksTextView = false
        textContainer?.containerSize = NSSize(width: FilesMetrics.maximumLineWidth, height: .greatestFiniteMagnitude)
        isHorizontallyResizable = true
        isVerticallyResizable = true
        maxSize = NSSize(width: FilesMetrics.maximumLineWidth, height: .greatestFiniteMagnitude)
        autoresizingMask = [.width, .height]
        self.font = font
        let attributes = Self.baseAttributes
        typingAttributes = attributes
        defaultParagraphStyle = attributes[.paragraphStyle] as? NSParagraphStyle
        selectionCaret.displayMode = .hidden
        selectionCaret.automaticModeOptions = []
        addSubview(selectionCaret)
        addTrackingArea(
            NSTrackingArea(
                rect: .zero,
                options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                owner: self
            )
        )
    }

    isolated deinit {
        if let flagsMonitor { NSEvent.removeMonitor(flagsMonitor) }
    }

    /// Width of one column of the monospaced code font.
    private static let matchRadius = DesignTokens.Radius.s2xs

    static var columnWidth: CGFloat {
        ("0" as NSString).size(withAttributes: [.font: FilesFonts.code]).width
    }

    /// Plain code: font, colour, the 22-point line; `CodeLayoutFragment` centres the glyphs in it.
    static var baseAttributes: [NSAttributedString.Key: Any] {
        let font = FilesFonts.code
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = FilesMetrics.codeLineHeight
        paragraph.maximumLineHeight = FilesMetrics.codeLineHeight
        paragraph.defaultTabInterval = columnWidth * CGFloat(FilesMetrics.tabColumns)
        paragraph.tabStops = []
        return [
            .font: font,
            .foregroundColor: Theme.Color.textTerminal.nsColor,
            .paragraphStyle: paragraph,
        ]
    }

    /// Distance from a line's top to the baseline of glyphs centred in the 22-point line,
    /// as the gutter's numbers sit.
    static var centredBaseline: CGFloat {
        let font = FilesFonts.code
        return (FilesMetrics.codeLineHeight - (font.ascender - font.descender)) / 2 + font.ascender
    }

    /// Distance from a line's top to the strike-through of deprecated code: half the x-height above
    /// the baseline.
    static var strikeOffset: CGFloat {
        centredBaseline - (FilesFonts.code.xHeight / 2).rounded()
    }

    // MARK: - Geometry

    /// The TextKit 2 range of a text range; `nil` when it is past the end.
    private func textRange(for range: NSRange) -> NSTextRange? {
        guard let content = textLayoutManager?.textContentManager,
            let start = content.location(content.documentRange.location, offsetBy: range.location),
            let end = content.location(start, offsetBy: range.length)
        else { return nil }
        return NSTextRange(location: start, end: end)
    }

    /// Rectangles of a text range in view coordinates, one per line fragment.
    func rects(for range: NSRange) -> [NSRect] {
        guard let layout = textLayoutManager, let textRange = textRange(for: range) else { return [] }
        var rects: [NSRect] = []
        let origin = textContainerOrigin
        layout.enumerateTextSegments(in: textRange, type: .standard, options: []) { _, frame, _, _ in
            rects.append(frame.offsetBy(dx: origin.x, dy: origin.y))
            return true
        }
        return rects
    }

    /// The text offset of the first character of the row at `y` in view coordinates, a wrapped line having many.
    func rowStart(at y: CGFloat) -> Int? {
        let y = y - textContainerOrigin.y
        guard let layout = textLayoutManager, let content = layout.textContentManager,
            let fragment = layout.textLayoutFragment(for: CGPoint(x: 0, y: y))
        else { return nil }
        let below = y - fragment.layoutFragmentFrame.minY
        let rows = fragment.textLineFragments
        guard let row = rows.first(where: { $0.typographicBounds.maxY > below }) ?? rows.last else { return nil }
        let start = content.offset(from: content.documentRange.location, to: fragment.rangeInElement.location)
        return start + row.characterRange.location
    }

    /// The line band at a text offset: full width, one line high.
    func lineBand(at offset: Int) -> NSRect? {
        guard let layout = textLayoutManager, let content = layout.textContentManager else { return nil }
        let text = string as NSString
        // Past the last character the caret is still on the last line, unless that character is a
        // newline: only then does it stand on the empty line after it.
        let endsOnEmptyLine = text.length == 0 || text.character(at: text.length - 1) == 0x0A
        let lineOffset = offset >= text.length && !endsOnEmptyLine ? text.length - 1 : offset
        var band: NSRect?
        if lineOffset < text.length,
            let location = content.location(content.documentRange.location, offsetBy: lineOffset),
            let fragment = layout.textLayoutFragment(for: location)
        {
            // Lines do not wrap, so a paragraph's fragment is one line.
            let frame = fragment.layoutFragmentFrame
            band = NSRect(x: 0, y: frame.minY + textContainerOrigin.y, width: bounds.width, height: frame.height)
        } else if text.length == 0 {
            band = rects(for: NSRange(location: 0, length: 0)).first
        } else if lineOffset >= text.length,
            let last = rects(for: NSRange(location: text.length - 1, length: 0)).last
        {
            // The empty line after a final newline has no fragment yet: it starts under the newline's line.
            band = NSRect(x: 0, y: last.maxY, width: bounds.width, height: FilesMetrics.codeLineHeight)
        }
        return band.map { NSRect(x: 0, y: $0.minY, width: bounds.width, height: FilesMetrics.codeLineHeight) }
    }

    /// The text offset of the caret: the selection's active end, the insertion point when nothing is selected.
    var caretLineOffset: Int {
        SelectionCaret.offset(in: selectedRange(), caret: selectionCaretOffset)
    }

    /// The caret's rectangle in view coordinates.
    var caretRect: NSRect? {
        rects(for: NSRange(location: selectedRange().location, length: 0)).first
    }

    // MARK: - Drawing

    // TextKit 2 draws the text in subviews above this view and fills the background itself
    // when `drawsBackground` is on, over anything drawn here; so the view fills it here.
    private func drawUnderText(in rect: NSRect) {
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

    override func draw(_ dirtyRect: NSRect) {
        drawUnderText(in: dirtyRect)
        super.draw(dirtyRect)
        let shown = characterRange(in: dirtyRect)
        for mark in marks
        where mark.range.location <= NSMaxRange(shown) && NSMaxRange(mark.range) >= shown.location {
            if mark.isDeprecated { drawStrike(through: mark, in: dirtyRect) }
            guard let color = mark.squiggle else { continue }
            for rect in rects(for: mark.range) where rect.intersects(dirtyRect) {
                drawSquiggle(under: rect, color: color)
            }
        }
        if let definitionLink {
            Theme.Color.codeLink.nsColor.setFill()
            for rect in rects(for: definitionLink) where rect.intersects(dirtyRect) {
                NSRect(x: rect.minX, y: Self.baseline(in: rect), width: rect.width, height: 1).fill()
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
    private func restyle(_ range: NSRange) {
        guard let layout = textLayoutManager, let textRange = textRange(for: range) else { return }
        // The link and the faded marks share the attribute: taking off one puts back the others.
        layout.removeRenderingAttribute(.foregroundColor, for: textRange)
        addRenderingAttributes(in: textRange, layout: layout)
        for rect in rects(for: range) {
            redrawText(in: rect, of: self)
        }
    }

    /// Draws the whole text again as the marks have it: an edit moves them all.
    private func restyleAll() {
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
    private func addRenderingAttributes(in range: NSTextRange, layout: NSTextLayoutManager) {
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

    override func setSelectedRanges(
        _ ranges: [NSValue],
        affinity: NSSelectionAffinity,
        stillSelecting stillSelectingFlag: Bool
    ) {
        let old = selectedRange()
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelectingFlag)
        let new = selectedRange()
        if extendsSelection, !(selectsUnit && new.length > 0) {
            selectionCaretOffset = SelectionCaret.extended(new, from: old, caret: selectionCaretOffset)
        } else {
            if new.length > 0 { selectsUnit = false }
            selectionCaretOffset = NSMaxRange(new)
        }
        updateSelectionCaret()
        needsDisplay = true
        enclosingScrollView?.verticalRulerView?.needsDisplay = true
    }

    override func doCommand(by selector: Selector) {
        extendsSelection = NSStringFromSelector(selector).hasSuffix("AndModifySelection:")
        defer { extendsSelection = false }
        super.doCommand(by: selector)
    }

    // MARK: - Selection caret

    /// Shows the selection's caret while the view has the focus in the key window, where AppKit
    /// shows its own; `focused` stands for the first responder while the focus is changing.
    private func updateSelectionCaret(focused: Bool? = nil) {
        guard selectedRange().length > 0, selectedRanges.count == 1, isEditable, !hasMarkedText(),
            let window, window.isKeyWindow, focused ?? (window.firstResponder === self),
            let frame = caretFrame(at: selectionCaretOffset)
        else {
            selectionCaret.displayMode = .hidden
            return
        }
        selectionCaret.color = insertionPointColor
        selectionCaret.frame = frame
        selectionCaret.displayMode = .automatic
    }

    /// The caret at a text offset as AppKit places its own: no width, the line's height.
    func caretFrame(at offset: Int) -> NSRect? {
        if let rect = rects(for: NSRange(location: offset, length: 0)).first {
            return NSRect(x: rect.minX, y: rect.minY, width: 0, height: rect.height)
        }
        // The empty line after a final newline has no fragment yet.
        guard let band = lineBand(at: offset) else { return nil }
        return NSRect(x: textContainerOrigin.x, y: band.minY, width: 0, height: band.height)
    }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { updateSelectionCaret(focused: true) }
        return accepted
    }

    override func resignFirstResponder() -> Bool {
        let accepted = super.resignFirstResponder()
        if accepted {
            updateSelectionCaret(focused: false)
            fileCommands?.codeViewFocusLost()
        }
        return accepted
    }

    override func didChangeText() {
        super.didChangeText()
        updateSelectionCaret()
        // A blank line's guides follow the lines around it: an edit changes lines it did not touch.
        if drawsGuides { needsDisplay = true }
    }

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        updateSelectionCaret()
    }

    override func unmarkText() {
        super.unmarkText()
        updateSelectionCaret()
    }

    // MARK: - Keys

    /// File › Save (⌘S).
    package func saveFile(_ sender: Any?) {
        commands?.codeViewSave()
    }

    /// Edit › Find… (⌘F).
    package func findInFile(_ sender: Any?) {
        fileCommands?.codeViewFind(replace: false)
    }

    /// Edit › Replace… (⌘R).
    package func replaceInFile(_ sender: Any?) {
        fileCommands?.codeViewFind(replace: true)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self else { return super.performKeyEquivalent(with: event) }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let key = event.shortcutCharacters?.lowercased() ?? ""
        switch (key, flags) {
        case ("s", .command):
            commands?.codeViewSave()
        case ("f", .command):
            fileCommands?.codeViewFind(replace: false)
        case ("g", .command):
            fileCommands?.codeViewFindNext(backwards: false)
        case ("g", [.command, .shift]):
            fileCommands?.codeViewFindNext(backwards: true)
        default:
            return super.performKeyEquivalent(with: event)
        }
        return true
    }

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags == .control, event.charactersIgnoringModifiers == " " {
            fileCommands?.codeViewRequestCompletion()
            return
        }
        super.keyDown(with: event)
    }

    override func moveUp(_ sender: Any?) {
        if fileCommands?.codeViewCompletionKey(.up) == true { return }
        super.moveUp(sender)
    }

    override func moveDown(_ sender: Any?) {
        if fileCommands?.codeViewCompletionKey(.down) == true { return }
        super.moveDown(sender)
    }

    override func cancelOperation(_ sender: Any?) {
        if fileCommands?.codeViewCompletionKey(.cancel) == true { return }
        if fileCommands?.codeViewCancel() == true { return }
        // Not `super`: NSTextView's Esc starts autocompletion.
        if let caret = SelectionCaret.collapsed(selectedRange(), caret: selectionCaretOffset) {
            setSelectedRange(NSRange(location: caret, length: 0))
        }
    }

    override func insertNewline(_ sender: Any?) {
        if fileCommands?.codeViewCompletionKey(.accept) == true { return }
        let text = string as NSString
        let caret = selectedRange().location
        let lineRange = text.lineRange(for: NSRange(location: caret, length: 0))
        let line = text.substring(with: NSRange(location: lineRange.location, length: caret - lineRange.location))
        var indent = String(line.prefix { $0 == " " || $0 == "\t" })
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if let last = trimmed.last, ":{([".contains(last) { indent += indentUnit }
        insertText("\n" + indent, replacementRange: selectedRange())
    }

    override func insertTab(_ sender: Any?) {
        if fileCommands?.codeViewCompletionKey(.tab) == true { return }
        if fileCommands?.codeViewNextPlaceholder() == true { return }
        let selection = selectedRange()
        if selection.length > 0, (string as NSString).substring(with: selection).contains("\n") {
            shiftLines(by: 1)
            return
        }
        guard indentUnit != "\t" else {
            super.insertTab(sender)
            return
        }
        let text = string as NSString
        let lineStart = text.lineRange(for: NSRange(location: selection.location, length: 0)).location
        let column = selection.location - lineStart
        let width = indentUnit.count
        insertText(String(repeating: " ", count: width - column % width), replacementRange: selection)
    }

    override func insertBacktab(_ sender: Any?) {
        shiftLines(by: -1)
    }

    /// Indents or outdents the lines of the selection by one level as one undo step.
    private func shiftLines(by direction: Int) {
        let text = string as NSString
        let selection = selectedRange()
        let lines = text.lineRange(for: selection)
        let block = text.substring(with: lines)
        let parts = block.split(separator: "\n", omittingEmptySubsequences: false)
        let shifted = parts.enumerated().map { index, line -> String in
            // The line after a final newline is not a line of the selection.
            if index == parts.count - 1, line.isEmpty { return "" }
            if direction > 0 { return line.isEmpty ? "" : indentUnit + line }
            if line.hasPrefix(indentUnit) { return String(line.dropFirst(indentUnit.count)) }
            if line.hasPrefix("\t") { return String(line.dropFirst()) }
            return String(line.drop { $0 == " " })
        }
        let replacement = shifted.joined(separator: "\n")
        guard replacement != block, shouldChangeText(in: lines, replacementString: replacement) else { return }
        textStorage?.replaceCharacters(in: lines, with: replacement)
        didChangeText()
        setSelectedRange(NSRange(location: lines.location, length: (replacement as NSString).length))
    }

    override func mouseDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags == .control {
            rightMouseDown(with: event)
            return
        }
        if Self.isCommandOnly(flags), let offset = character(under: convert(event.locationInWindow, from: nil)),
            fileCommands?.codeViewCommandClick(at: offset) == true
        {
            setSelectedRange(NSRange(location: offset, length: 0))
            return
        }
        extendsSelection = true
        selectsUnit = event.clickCount > 1
        defer {
            extendsSelection = false
            selectsUnit = false
        }
        super.mouseDown(with: event)
    }

    override func mouseDragged(with event: NSEvent) {
        extendsSelection = true
        defer { extendsSelection = false }
        super.mouseDragged(with: event)
    }

    // MARK: - ⌘-hover link

    /// ⌘ alone: with ⇧, ⌥ or ⌃ it is a selection gesture, not a link.
    private static func isCommandOnly(_ flags: NSEvent.ModifierFlags) -> Bool {
        flags.intersection([.command, .shift, .option, .control]) == .command
    }

    /// The character whose glyph is under a point, `nil` past the end of a line or the text.
    private func character(under point: NSPoint) -> Int? {
        let index = characterIndexForInsertion(at: point)
        let length = (string as NSString).length
        for candidate in [index, index - 1] where candidate >= 0 && candidate < length {
            let hit = rects(for: NSRange(location: candidate, length: 1)).contains { $0.contains(point) }
            if hit { return candidate }
        }
        return nil
    }

    /// Tells the owner what is under the mouse, with ⌘ as `flags` have it, and shows the messages
    /// of the marks there.
    /// - Parameters:
    ///   - flags: The modifier keys, read for ⌘.
    ///   - windowPoint: The mouse in window coordinates; `nil` reads where it is now.
    private func reportHover(flags: NSEvent.ModifierFlags, at windowPoint: NSPoint? = nil) {
        // Finding the character lays the text out on every move, and sizes a view without a
        // `minSize` down to the text: only an owner or a mark needs it.
        guard fileCommands != nil || !marks.isEmpty else { return }
        let offset = character(underMouseAt: windowPoint)
        updateToolTip(at: offset)
        fileCommands?.codeViewHover(at: offset, isCommandDown: Self.isCommandOnly(flags))
    }

    /// Finds the character under the mouse.
    /// - Parameter windowPoint: The mouse in window coordinates; `nil` reads where it is now.
    /// - Returns: The character's offset; `nil` while the mouse is off the text.
    private func character(underMouseAt windowPoint: NSPoint? = nil) -> Int? {
        guard isMouseOverText, let window else { return nil }
        return character(under: convert(windowPoint ?? window.mouseLocationOutsideOfEventStream, from: nil))
    }

    /// Sets the tooltip to the messages of the marks on the character under the mouse.
    ///
    /// One tooltip for the view, changed as the mouse moves, rather than one per mark: those would
    /// have to be placed again on every layout and scroll.
    private func updateToolTip(at offset: Int?) {
        let tip = CodeMark.toolTip(at: offset, in: marks)
        if toolTip != tip { toolTip = tip }
    }

    private func updateToolTip() {
        updateToolTip(at: marks.isEmpty ? nil : character(underMouseAt: nil))
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        isMouseOverText = true
        reportHover(flags: event.modifierFlags)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        isMouseOverText = false
        reportHover(flags: event.modifierFlags)
    }

    override func mouseMoved(with event: NSEvent) {
        isMouseOverText = receivesMouse(at: event.locationInWindow)
        // NSTextView sets the I-beam on every move, also under a control or dialog on top, which
        // sets its own cursor only as the mouse enters it.
        if isMouseOverText { super.mouseMoved(with: event) }
        reportHover(flags: event.modifierFlags, at: event.locationInWindow)
        setTextCursor(at: event.locationInWindow)
    }

    override func cursorUpdate(with event: NSEvent) {
        if !setTextCursor(at: event.locationInWindow) { super.cursorUpdate(with: event) }
    }

    override func flagsChanged(with event: NSEvent) {
        super.flagsChanged(with: event)
        if isMouseOverText { setTextCursor() }
    }

    /// Sets the cursor for the mouse over the text: the hand on a link, the I-beam elsewhere.
    ///
    /// NSTextView turns it into a crosshair while ⌥ is held, offering a column selection; here ⌥
    /// alone keeps the I-beam. ⌥-drag still selects a column, under the crosshair while it drags.
    /// - Parameter windowPoint: The mouse in window coordinates; `nil` reads where it is now.
    /// - Returns: False when the mouse is off the text, over a scroller, outside the view or over
    ///   another view on top of it.
    @discardableResult
    private func setTextCursor(at windowPoint: NSPoint? = nil) -> Bool {
        guard let window else { return false }
        let windowPoint = windowPoint ?? window.mouseLocationOutsideOfEventStream
        guard rectClear(ofScrollersIn: visibleRect).contains(convert(windowPoint, from: nil)),
            receivesMouse(at: windowPoint)
        else { return false }
        (definitionLink == nil ? NSCursor.iBeam : NSCursor.pointingHand).set()
        return true
    }

    // AppKit sizes the view to the clip view and TextKit 2 to the lines it has laid out, which leave out
    // a long line further down.
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(keptSize ?? NSSize(width: max(newSize.width, widestLineWidth), height: newSize.height))
    }

    // AppKit's version lays the whole text out on every call, seconds in a long file, and drawing, hit
    // testing and each frame change ask for it. The container sits at the top left, so the inset
    // is the origin.
    override var textContainerOrigin: NSPoint {
        NSPoint(x: textContainerInset.width, y: textContainerInset.height)
    }

    override func scrollWheel(with event: NSEvent) {
        super.scrollWheel(with: event)
        if isMouseOverText { reportHover(flags: NSEvent.modifierFlags) }
    }

    // MARK: - Scrolling into sight

    // Typing, the arrows, ⌘↑ ⌘↓, Home and End ask for their range; outside its scroll view's document TextKit 2
    // scrolls nothing for it.
    override func scrollRangeToVisible(_ range: NSRange) {
        guard let bringsIntoSight else { return super.scrollRangeToVisible(range) }
        _ = bringsIntoSight(.range(range))
    }

    override func scrollToVisible(_ rect: NSRect) -> Bool {
        bringsIntoSight?(.rect(rect)) ?? super.scrollToVisible(rect)
    }

    // ⇞ ⇟ scroll the scroll view's document by its page: here, a page of this view's own rows.
    override func scrollPageDown(_ sender: Any?) {
        guard let bringsIntoSight else { return super.scrollPageDown(sender) }
        _ = bringsIntoSight(.rect(visibleRect.offsetBy(dx: 0, dy: pageHeight)))
    }

    override func scrollPageUp(_ sender: Any?) {
        guard let bringsIntoSight else { return super.scrollPageUp(sender) }
        _ = bringsIntoSight(.rect(visibleRect.offsetBy(dx: 0, dy: -pageHeight)))
    }

    /// One step of ⇞ ⇟: the rows on screen less the scroll view's overlap of pages.
    private var pageHeight: CGFloat {
        max(0, visibleRect.height - (enclosingScrollView?.verticalPageScroll ?? 0))
    }

    // A drag past the edge brings the text under the pointer into sight.
    override func autoscroll(with event: NSEvent) -> Bool {
        guard let bringsIntoSight else { return super.autoscroll(with: event) }
        return bringsIntoSight(.rect(NSRect(origin: convert(event.locationInWindow, from: nil), size: .zero)))
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: NSWindow.didBecomeKeyNotification, object: nil)
        updateSelectionCaret()
        guard let window else {
            if let flagsMonitor { NSEvent.removeMonitor(flagsMonitor) }
            flagsMonitor = nil
            return
        }
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(windowResignedKey),
            name: NSWindow.didResignKeyNotification,
            object: window
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(windowBecameKey),
            name: NSWindow.didBecomeKeyNotification,
            object: window
        )
        // ⌘ goes down and up with the mouse at rest and the focus anywhere: only a monitor hears it.
        guard flagsMonitor == nil else { return }
        flagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            if let self, self.isMouseOverText, event.window === self.window {
                self.reportHover(flags: event.modifierFlags)
            }
            return event
        }
    }

    // ⌘-Tab away releases ⌘ in another app, where no event reaches this view.
    @objc private func windowResignedKey(_ notification: Notification) {
        isMouseOverText = false
        reportHover(flags: [])
        updateSelectionCaret()
    }

    @objc private func windowBecameKey(_ notification: Notification) {
        updateSelectionCaret()
    }

    // Cursor rects ignore which view is on top: an I-beam under a control would replace its hand
    // as the mouse, inside the control, crosses the edge of the scroller's rect.
    override func resetCursorRects() {
        super.resetCursorRects()
        var text = [rectClear(ofScrollersIn: visibleRect)]
        for control in controlsOnTop where control.superview != nil && !control.isHidden {
            let hole = convert(control.bounds, from: control)
            text = text.flatMap { $0.subtracting(hole) }
        }
        text.forEach { addCursorRect($0, cursor: .iBeam) }
    }

    // MARK: - Context menu

    // The system's text menu (Share, Spelling, Speech, Writing Tools, AutoFill, Services) is no use
    // in code: neither the default menu nor the one AppKit builds per event exists here.
    override static var defaultMenu: NSMenu? { nil }

    override func menu(for event: NSEvent) -> NSMenu? { nil }

    override func rightMouseDown(with event: NSEvent) {
        let offset = characterIndexForInsertion(at: convert(event.locationInWindow, from: nil))
        let selection = selectedRange()
        // A click outside the selection moves the caret there, so Go to definition acts on the
        // clicked word; inside, Cut and Copy keep the selection.
        if selection.length == 0 || !NSLocationInRange(offset, selection) {
            setSelectedRange(NSRange(location: offset, length: 0))
        }
        showContextMenu(at: event.locationInWindow)
    }

    // VoiceOver's Show menu (VO-⇧-M) gets the same menu, under the caret.
    override func accessibilityPerformShowMenu() -> Bool {
        guard let caret = caretRect else { return false }
        showContextMenu(at: convert(NSPoint(x: caret.minX, y: caret.maxY), to: nil))
        return true
    }

    /// Shows the editor's menu at a window point.
    func showContextMenu(at windowPoint: NSPoint) {
        guard let window else { return }
        window.makeFirstResponder(self)
        let menu = PopupMenu(contextMenuEntries(), width: Metrics.rowMenuWidth)
        menu.show(in: window, anchor: nil, placement: .at(windowPoint))
    }

    /// Rows of the context menu: editing, finding, then the file.
    func contextMenuEntries() -> [MenuEntry] {
        let context = fileCommands?.codeViewMenuWillOpen()
        let hasSelection = selectedRange().length > 0
        let canPaste = NSPasteboard.general.canReadObject(forClasses: [NSString.self], options: nil)
        var entries: [MenuEntry] = [
            menuItem("Cut", key: "⌘X", isEnabled: isEditable && hasSelection) { $0.cut(nil) },
            menuItem("Copy", key: "⌘C", isEnabled: hasSelection) { $0.copy(nil) },
            menuItem("Paste", key: "⌘V", isEnabled: isEditable && canPaste) { $0.paste(nil) },
            .divider,
        ]
        if let context {
            entries += [
                menuItem(AskPanelText.askAbout(context.askLines), key: context.askKeys) {
                    $0.fileCommands?.codeViewAsk()
                },
                .divider,
            ]
        }
        if context?.hasDefinition == true {
            entries.append(
                menuItem("Go to definition") {
                    $0.fileCommands?.codeViewGoToDefinition(at: $0.selectedRange().location)
                }
            )
        }
        entries += [
            menuItem("Find…", key: "⌘F") { $0.fileCommands?.codeViewFind(replace: false) },
            menuItem("Replace…", key: context?.replaceKeys, isEnabled: isEditable) {
                $0.fileCommands?.codeViewFind(replace: true)
            },
        ]
        guard let context else { return entries }
        entries.append(.divider)
        if context.review != .unavailable {
            let changed = context.review == .changed
            let hint = changed ? nil : "No changes in this file"
            entries.append(
                menuItem("Open in Review", hint: hint, isEnabled: changed) {
                    $0.fileCommands?.codeViewOpenInReview()
                }
            )
        }
        let path = context.path
        let copyPath = MenuItem("Copy path", hint: path) { [weak self] in
            CopyNotice.copy(path, as: .path, in: self?.window)
        }
        entries.append(.item(copyPath))
        return entries
    }

    /// A menu row that runs `action` on this view, if it is still there.
    private func menuItem(
        _ title: String,
        key: String? = nil,
        hint: String? = nil,
        isEnabled: Bool = true,
        action: @escaping (CodeTextView) -> Void
    ) -> MenuEntry {
        var item = MenuItem(title, key: key, hint: hint) { [weak self] in self.map(action) }
        item.isEnabled = isEnabled
        return .item(item)
    }
}

package extension NSTextView {
    /// Reports ⌘ held over a character as the mouse would, for the Files harness's `link` state.
    func reportCommandHover(at offset: Int) {
        (self as? CodeTextView)?.fileCommands?.codeViewHover(at: offset, isCommandDown: true)
    }

    /// The text ranges the code view strikes through as deprecated, for the scenarios: the line is
    /// drawn, not an attribute of the text.
    var struckRanges: [NSRange] {
        (self as? CodeTextView)?.marks.filter(\.isDeprecated).map(\.range) ?? []
    }

    /// The text ranges the code view draws a squiggle under, for the scenarios.
    var squiggledRanges: [NSRange] {
        (self as? CodeTextView)?.marks.filter { $0.squiggle != nil }.map(\.range) ?? []
    }
}

extension NSRect {
    /// The parts of the rect outside `hole`: up to four rects around it.
    fileprivate func subtracting(_ hole: NSRect) -> [NSRect] {
        let cut = intersection(hole)
        guard !cut.isEmpty else { return isEmpty ? [] : [self] }
        return [
            NSRect(x: minX, y: minY, width: width, height: cut.minY - minY),
            NSRect(x: minX, y: cut.maxY, width: width, height: maxY - cut.maxY),
            NSRect(x: minX, y: cut.minY, width: cut.minX - minX, height: cut.height),
            NSRect(x: cut.maxX, y: cut.minY, width: maxX - cut.maxX, height: cut.height),
        ]
        .filter { !$0.isEmpty }
    }
}
