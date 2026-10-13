import AppKit
import DrakkarCore
import DrakkarState

/// Commands of the code view that its owner carries out.
@MainActor
protocol CodeTextViewCommands: AnyObject {
    /// ⌘S.
    func codeViewSave()
    /// ⌘F; with `replace`, ⌥⌘F.
    func codeViewFind(replace: Bool)
    /// ⌘G and ⇧⌘G.
    func codeViewFindNext(backwards: Bool)
    /// Esc when no popup of the view is open.
    func codeViewCancel()
    /// ⌘B or ⌥-click at a text offset.
    func codeViewGoToDefinition(at offset: Int)
    /// ⌘[ and ⌘].
    func codeViewNavigate(back: Bool)
    /// A key the completion list may want: ↑ ↓ ↵ ⇥ Esc; true when it was taken.
    func codeViewCompletionKey(_ key: CodeTextView.CompletionKey) -> Bool
    /// ⌃Space.
    func codeViewRequestCompletion()
    /// ⇥ while a snippet's placeholders are active; true when it moved.
    func codeViewNextPlaceholder() -> Bool
}

/// The editor's menu commands, for the app menu's Save and Find items.
@MainActor
@objc package protocol EditorMenuCommands {
    /// File › Save (⌘S).
    func saveFile(_ sender: Any?)
    /// Edit › Find… (⌘F).
    func findInFile(_ sender: Any?)
    /// Edit › Replace… (⌥⌘F).
    func replaceInFile(_ sender: Any?)
}

/// The editor's text view: TextKit 2, mono code on 22-point lines, the Darcula colours.
///
/// It draws the caret line band, search matches and diagnostic squiggles itself; syntax
/// colours are attributes of the text storage.
final class CodeTextView: NSTextView, EditorMenuCommands {
    /// Keys the completion list handles while it is open.
    enum CompletionKey {
        case up
        case down
        case accept
        case tab
        case cancel
    }

    weak var commands: (any CodeTextViewCommands)?
    /// Search matches to fill, the current one brighter.
    var matches: [NSRange] = [] {
        didSet { needsDisplay = true }
    }
    var currentMatch: NSRange? {
        didSet { needsDisplay = true }
    }
    /// Diagnostics as text ranges with their colour.
    var squiggles: [(range: NSRange, color: NSColor)] = [] {
        didSet { needsDisplay = true }
    }
    /// Indentation inserted by ⇥ and kept by ↵.
    var indentUnit = "    "

    static func make() -> CodeTextView {
        let view = CodeTextView(usingTextLayoutManager: true)
        view.configure()
        return view
    }

    private func configure() {
        let font = FilesFonts.code
        isRichText = false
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
        smartInsertDeleteEnabled = false
        drawsBackground = false
        backgroundColor = Theme.Color.surfaceTerminal.nsColor
        insertionPointColor = Theme.Color.accent.nsColor
        selectedTextAttributes = [.backgroundColor: Theme.Color.termSelection.nsColor]
        textContainerInset = NSSize(width: 0, height: 0)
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
    }

    /// Plain code: font, colour, the 22-point line with the glyphs centred in it.
    static var baseAttributes: [NSAttributedString.Key: Any] {
        let font = FilesFonts.code
        let natural = font.ascender - font.descender
        // TextKit 2 takes the baseline offset out of the line height, so the line asks for that
        // much more to stay 22 points with the glyphs centred.
        let offset = ((FilesMetrics.codeLineHeight - natural) / 2).rounded()
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = FilesMetrics.codeLineHeight + offset
        paragraph.maximumLineHeight = FilesMetrics.codeLineHeight + offset
        let advance = ("0" as NSString).size(withAttributes: [.font: font]).width
        paragraph.defaultTabInterval = advance * 4
        paragraph.tabStops = []
        return [
            .font: font,
            .foregroundColor: Theme.Color.textTerminal.nsColor,
            .paragraphStyle: paragraph,
            .baselineOffset: offset,
        ]
    }

    // MARK: - Geometry

    /// Rectangles of a text range in view coordinates, one per line fragment.
    func rects(for range: NSRange) -> [NSRect] {
        guard let layout = textLayoutManager, let content = layout.textContentManager,
            let start = content.location(content.documentRange.location, offsetBy: range.location),
            let end = content.location(start, offsetBy: range.length),
            let textRange = NSTextRange(location: start, end: end)
        else { return [] }
        var rects: [NSRect] = []
        let origin = textContainerOrigin
        layout.enumerateTextSegments(in: textRange, type: .standard, options: []) { _, frame, _, _ in
            rects.append(frame.offsetBy(dx: origin.x, dy: origin.y))
            return true
        }
        return rects
    }

    /// The line band at a text offset: full width, one line high.
    func lineBand(at offset: Int) -> NSRect? {
        guard let layout = textLayoutManager, let content = layout.textContentManager,
            let location = content.location(content.documentRange.location, offsetBy: offset)
        else { return nil }
        var band: NSRect?
        if let fragment = layout.textLayoutFragment(for: location), offset < (string as NSString).length {
            // Lines do not wrap, so a paragraph's fragment is one line.
            let frame = fragment.layoutFragmentFrame
            band = NSRect(x: 0, y: frame.minY + textContainerOrigin.y, width: bounds.width, height: frame.height)
        }
        if band == nil, offset >= (string as NSString).length {
            // The empty line after a final newline has no fragment yet.
            let last = rects(for: NSRange(location: max(0, offset - 1), length: 0)).last
            if let last {
                band = NSRect(x: 0, y: last.maxY, width: bounds.width, height: FilesMetrics.codeLineHeight)
            }
        }
        return band.map { NSRect(x: 0, y: $0.minY, width: bounds.width, height: FilesMetrics.codeLineHeight) }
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
        let selection = selectedRange()
        if selection.length == 0, let band = lineBand(at: selection.location), band.intersects(rect) {
            Theme.Color.surfaceChrome.nsColor.setFill()
            band.fill()
        }
        for match in matches where match != currentMatch {
            Theme.Color.searchMatch.nsColor.setFill()
            rects(for: match).forEach { $0.fill() }
        }
        if let currentMatch {
            Theme.Color.searchMatchCurrent.nsColor.setFill()
            rects(for: currentMatch).forEach { $0.fill() }
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        drawUnderText(in: dirtyRect)
        super.draw(dirtyRect)
        for squiggle in squiggles {
            for rect in rects(for: squiggle.range) where rect.intersects(dirtyRect) {
                drawSquiggle(under: rect, color: squiggle.color)
            }
        }
    }

    private func drawSquiggle(under rect: NSRect, color: NSColor) {
        let height = FilesMetrics.squiggleHeight
        let step = FilesMetrics.squiggleStep
        let font = FilesFonts.code
        let natural = font.ascender - font.descender
        let baseline = rect.minY + (rect.height - natural) / 2 + font.ascender + 1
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
        path.lineWidth = 1
        path.stroke()
    }

    override func setSelectedRanges(
        _ ranges: [NSValue],
        affinity: NSSelectionAffinity,
        stillSelecting stillSelectingFlag: Bool
    ) {
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelectingFlag)
        // The caret line band follows the caret.
        needsDisplay = true
        enclosingScrollView?.verticalRulerView?.needsDisplay = true
    }

    // MARK: - Keys

    /// File › Save (⌘S).
    package func saveFile(_ sender: Any?) {
        commands?.codeViewSave()
    }

    /// Edit › Find… (⌘F).
    package func findInFile(_ sender: Any?) {
        commands?.codeViewFind(replace: false)
    }

    /// Edit › Replace… (⌥⌘F).
    package func replaceInFile(_ sender: Any?) {
        commands?.codeViewFind(replace: true)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self else { return super.performKeyEquivalent(with: event) }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let key = event.shortcutCharacters?.lowercased() ?? ""
        switch (key, flags) {
        case ("s", .command):
            commands?.codeViewSave()
        case ("f", .command):
            commands?.codeViewFind(replace: false)
        case ("f", [.command, .option]):
            commands?.codeViewFind(replace: true)
        case ("g", .command):
            commands?.codeViewFindNext(backwards: false)
        case ("g", [.command, .shift]):
            commands?.codeViewFindNext(backwards: true)
        case ("b", .command):
            commands?.codeViewGoToDefinition(at: selectedRange().location)
        case ("[", .command):
            commands?.codeViewNavigate(back: true)
        case ("]", .command):
            commands?.codeViewNavigate(back: false)
        default:
            return super.performKeyEquivalent(with: event)
        }
        return true
    }

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags == .control, event.charactersIgnoringModifiers == " " {
            commands?.codeViewRequestCompletion()
            return
        }
        super.keyDown(with: event)
    }

    override func moveUp(_ sender: Any?) {
        if commands?.codeViewCompletionKey(.up) == true { return }
        super.moveUp(sender)
    }

    override func moveDown(_ sender: Any?) {
        if commands?.codeViewCompletionKey(.down) == true { return }
        super.moveDown(sender)
    }

    override func cancelOperation(_ sender: Any?) {
        if commands?.codeViewCompletionKey(.cancel) == true { return }
        commands?.codeViewCancel()
    }

    override func insertNewline(_ sender: Any?) {
        if commands?.codeViewCompletionKey(.accept) == true { return }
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
        if commands?.codeViewCompletionKey(.tab) == true { return }
        if commands?.codeViewNextPlaceholder() == true { return }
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
        if flags == .option {
            let point = convert(event.locationInWindow, from: nil)
            let offset = characterIndexForInsertion(at: point)
            setSelectedRange(NSRange(location: offset, length: 0))
            commands?.codeViewGoToDefinition(at: offset)
            return
        }
        super.mouseDown(with: event)
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(visibleRect, cursor: .iBeam)
    }
}
