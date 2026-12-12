import AppKit
import DrakkarCore
import DrakkarState

/// Line starts of a text, for line numbers and line-to-offset lookups.
struct LineIndex {
    /// UTF-16 offset where each line starts; the first is 0.
    private(set) var starts: [Int] = [0]
    private(set) var length = 0
    /// Columns of the longest line: a tab runs to the next stop, a surrogate pair is one column.
    private(set) var widestColumns = 0

    init(_ text: String = "") {
        rebuild(text)
    }

    mutating func rebuild(_ text: String) {
        var starts = [0]
        var offset = 0
        var column = 0
        var widest = 0
        for unit in text.utf16 {
            offset += 1
            switch unit {
            case 0x0A:
                starts.append(offset)
                widest = max(widest, column)
                column = 0
            case 0x09:
                column += FilesMetrics.tabColumns - column % FilesMetrics.tabColumns
            case 0xDC00...0xDFFF:
                break
            default:
                column += 1
            }
        }
        self.starts = starts
        length = offset
        widestColumns = max(widest, column)
    }

    var lineCount: Int { starts.count }

    /// Zero-based line of a UTF-16 offset.
    func line(of offset: Int) -> Int {
        var low = 0
        var high = starts.count
        while low < high {
            let middle = (low + high) / 2
            if starts[middle] <= offset {
                low = middle + 1
            } else {
                high = middle
            }
        }
        return max(0, low - 1)
    }

    /// UTF-16 offset of a zero-based line and column, clamped to the text.
    func offset(line: Int, column: Int) -> Int {
        guard !starts.isEmpty else { return 0 }
        let line = min(max(0, line), starts.count - 1)
        let end = line + 1 < starts.count ? starts[line + 1] - 1 : length
        return starts[line] + min(max(0, column), end - starts[line])
    }

    /// Buffer position of a UTF-16 offset.
    func position(of offset: Int) -> BufferPosition {
        let line = line(of: offset)
        return BufferPosition(line: line, column: offset - starts[line])
    }
}

/// The editor's gutter: line numbers, the caret line band and the change bars.
final class CodeGutter: NSRulerView {
    weak var codeView: CodeTextView?
    var lines = LineIndex() {
        didSet {
            numberColumn = FilesMetrics.numberColumn(lineCount: lines.lineCount)
            needsDisplay = true
        }
    }
    /// Width of the numbers' column, grown with the digits of the last line's number.
    private var numberColumn = FilesMetrics.numberColumn {
        didSet {
            guard numberColumn != oldValue else { return }
            ruleThickness = numberColumn + FilesMetrics.changeBarWidth + FilesMetrics.gutterDivider
            scrollView?.tile()
        }
    }
    /// Change kind by one-based line, kept with `changes` so drawing only looks it up.
    private var changedByLine: [Int: LineChange.Kind] = [:]
    var changes: [LineChange] = [] {
        didSet {
            changedByLine = Self.byLine(changes)
            needsDisplay = true
        }
    }

    init(scrollView: NSScrollView, codeView: CodeTextView) {
        self.codeView = codeView
        super.init(scrollView: scrollView, orientation: .verticalRuler)
        clientView = codeView
        // Since macOS 14 views draw outside their bounds unless told not to; the gutter must not
        // paint over the code.
        clipsToBounds = true
        ruleThickness = FilesMetrics.gutterWidth
    }

    @available(*, unavailable)
    required init(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override package var isFlipped: Bool { true }

    override package var requiredThickness: CGFloat { ruleThickness }

    override package func drawHashMarksAndLabels(in rect: NSRect) {
        Theme.Color.surfaceTerminal.nsColor.setFill()
        rect.fill()
        guard let codeView, let layout = codeView.textLayoutManager, let content = layout.textContentManager else {
            return
        }
        // AppKit asks for rows past the gutter's bounds too and scrolls them into sight later without asking again.
        let asked = convert(rect, to: codeView)
        let caretLine = lines.line(of: codeView.caretLineOffset)
        let changed = changedByLine
        let origin = codeView.textContainerOrigin
        let start =
            layout.textLayoutFragment(for: CGPoint(x: 0, y: max(0, asked.minY - origin.y)))?.rangeInElement
            .location ?? content.documentRange.location
        var lastLine = -1
        var lastBottom: CGFloat = 0
        layout.enumerateTextLayoutFragments(from: start, options: [.ensuresLayout]) { fragment in
            let frame = fragment.layoutFragmentFrame
            let top = frame.minY + origin.y
            if top > asked.maxY { return false }
            let offset = content.offset(from: content.documentRange.location, to: fragment.rangeInElement.location)
            let line = lines.line(of: offset)
            let y = convert(NSPoint(x: 0, y: top), from: codeView).y
            draw(
                line: line,
                y: y,
                isCaretLine: line == caretLine,
                change: changed[line + 1]
            )
            lastLine = line
            // The final empty line is a second line fragment inside the last paragraph's fragment,
            // so the fragment is two lines high: the empty line starts where that line fragment does.
            let extra = fragment.textLineFragments.count > 1 ? fragment.textLineFragments.last : nil
            lastBottom = y + (extra?.typographicBounds.minY ?? FilesMetrics.codeLineHeight)
            return true
        }
        // The empty line after a final newline has no layout fragment of its own; a final line break
        // added since the base makes it an added line.
        if lastLine >= 0, lastLine + 1 == lines.lineCount - 1, lastLine + 1 < lines.lineCount {
            draw(
                line: lastLine + 1,
                y: lastBottom,
                isCaretLine: lastLine + 1 == caretLine,
                change: changed[lastLine + 2]
            )
        } else if lastLine >= 0, lastLine == lines.lineCount - 1, changed[lines.lineCount + 1] == .removed {
            // Lines removed below the last one, such as a dropped final line break: the mark sits under it.
            drawRemovedTick(y: lastBottom)
        }
        // The divider goes over the caret line's band too: it marks where the text starts on every line.
        Theme.Color.borderDivider.nsColor.setFill()
        let divider = FilesMetrics.gutterDivider
        NSRect(x: bounds.maxX - divider, y: rect.minY, width: divider, height: rect.height).fill()
    }

    private func draw(
        line: Int,
        y: CGFloat,
        isCaretLine: Bool,
        change: LineChange.Kind?
    ) {
        let font = FilesFonts.code
        let right = numberColumn - FilesMetrics.numberPadding
        let natural = font.ascender - font.descender
        let height = FilesMetrics.codeLineHeight
        if isCaretLine {
            Theme.Color.surfaceChrome.nsColor.setFill()
            NSRect(x: 0, y: y, width: bounds.width, height: height).fill()
        }
        let color = isCaretLine ? Theme.Color.textBody : Theme.Color.textFaint
        let number = NSAttributedString(
            string: "\(line + 1)",
            attributes: [.font: font, .foregroundColor: color.nsColor]
        )
        let width = number.size().width
        number.draw(at: NSPoint(x: right - width, y: y + (height - natural) / 2 - (font.leading / 2)))
        guard let change else { return }
        let barX = numberColumn
        switch change {
        case .added, .changed:
            (change == .added ? Theme.Color.statusDone : Theme.Color.statusWorking).nsColor.setFill()
            NSRect(x: barX, y: y, width: FilesMetrics.changeBarWidth, height: height).fill()
        case .removed:
            drawRemovedTick(y: y)
        }
    }

    /// The red tick of removed lines on the line boundary at `y`.
    private func drawRemovedTick(y: CGFloat) {
        Theme.Color.statusError.nsColor.setFill()
        let tick = FilesMetrics.removedTick
        // As wide as before, ending at the bar's right edge so it stays inside the gutter.
        let width = FilesMetrics.changeBarWidth * 2
        let x = numberColumn + FilesMetrics.changeBarWidth - width
        NSRect(x: x, y: y - tick / 2, width: width, height: tick).fill()
    }

    /// Change kind by one-based line.
    private static func byLine(_ changes: [LineChange]) -> [Int: LineChange.Kind] {
        var result: [Int: LineChange.Kind] = [:]
        for change in changes {
            for line in change.lines { result[line] = change.kind }
        }
        return result
    }

    override package func mouseDown(with event: NSEvent) {
        guard let codeView else { return }
        let point = codeView.convert(event.locationInWindow, from: nil)
        let offset = codeView.characterIndexForInsertion(at: NSPoint(x: 0, y: point.y))
        let line = lines.line(of: offset)
        let start = lines.offset(line: line, column: 0)
        let end = line + 1 < lines.lineCount ? lines.offset(line: line + 1, column: 0) : lines.length
        codeView.window?.makeFirstResponder(codeView)
        codeView.setSelectedRange(NSRange(location: start, length: end - start))
    }
}

/// The strip right of the code: one mark per changed run, placed like the code is laid out.
package final class ChangeMapView: Surface {
    /// A changed run with its stretch of the code view's document.
    struct Span: Equatable {
        var change: LineChange
        var top: CGFloat
        var bottom: CGFloat
    }

    var changes: [LineChange] = [] {
        didSet {
            guard changes != oldValue else { return }
            rebuildMarks()
        }
    }
    /// The runs in document coordinates, same order as `changes`.
    var spans: [Span] = [] {
        didSet { if spans != oldValue { needsLayout = true } }
    }
    var documentHeight: CGFloat = 0 {
        didSet { if documentHeight != oldValue { needsLayout = true } }
    }
    /// Called with the document y a click points at, and the run when the click is on its mark.
    var onClick: ((CGFloat, LineChange?) -> Void)?
    private var marks: [(change: LineChange, view: Surface)] = []

    init() {
        // No fill or line of its own: only the marks show, and the caret line runs on under them.
        super.init()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private func rebuildMarks() {
        marks.forEach { $0.view.removeFromSuperview() }
        marks = changes.map { change in
            let color: RGBA =
                switch change.kind {
                case .added: Theme.Color.statusDone
                case .changed: Theme.Color.statusWorking
                case .removed: Theme.Color.statusError
                }
            let mark = Surface(background: color, cornerRadius: FilesMetrics.markRadius)
            addSubview(mark)
            return (change, mark)
        }
        needsLayout = true
    }

    override package func layout() {
        super.layout()
        let inset = FilesMetrics.changeMapInset
        for (index, (change, mark)) in marks.enumerated() {
            guard index < spans.count, spans[index].change == change else {
                mark.isHidden = true
                continue
            }
            mark.isHidden = false
            let range = ChangeMapScale.range(
                top: spans[index].top,
                bottom: spans[index].bottom,
                documentHeight: documentHeight,
                mapHeight: bounds.height,
                minimumHeight: DesignTokens.Space.Base.s2
            )
            mark.frame = NSRect(
                x: inset,
                y: range.lowerBound,
                width: bounds.width - inset * 2,
                height: range.upperBound - range.lowerBound
            )
        }
        window?.invalidateCursorRects(for: self)
    }

    override package func resetCursorRects() {
        for (_, mark) in marks where !mark.isHidden { addPointingHand(over: mark.frame) }
    }

    override package func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let hit = marks.first { !$0.view.isHidden && $0.view.frame.insetBy(dx: 0, dy: -2).contains(point) }
        let y = ChangeMapScale.documentY(forMapY: point.y, documentHeight: documentHeight, mapHeight: bounds.height)
        onClick?(y, hit?.change)
    }
}

/// Syntax colours and styles of the editor, applied only where the tokens changed after an edit.
///
/// The buffer's parse lives on between edits, so each edit re-parses only what it touched. The
/// language server's semantic colours, when it has any, lie over the parse's. Bold and italic come
/// from the fonts already in the text, so a field in another font keeps its face and size.
struct SyntaxColoring {
    private var tokens: [SyntaxToken] = []
    private var highlighter: IncrementalHighlighter?
    /// The semantic colours last laid over the parse's.
    private(set) var semantic: [SyntaxToken] = []

    /// Colours `storage` by `language` and `semantic`, the server's colours of the same text;
    /// `edited` is the range the last edit touched, in the new text.
    mutating func apply(
        to storage: NSTextStorage,
        language: SyntaxLanguage?,
        semantic: [SyntaxToken],
        edited: NSRange?
    ) {
        let text = storage.string
        let length = (text as NSString).length
        if highlighter?.language != language { highlighter = language.map(IncrementalHighlighter.init) }
        highlighter?.update(text)
        self.semantic = semantic
        let new = SemanticTokens.overlay(semantic, on: highlighter?.tokens ?? [])
        let old = tokens
        tokens = new
        let delta = length - previousLength
        previousLength = length
        var prefix = 0
        while prefix < min(new.count, old.count), new[prefix] == old[prefix] { prefix += 1 }
        var suffix = 0
        while suffix < min(new.count, old.count) - prefix {
            let lhs = new[new.count - 1 - suffix]
            let rhs = old[old.count - 1 - suffix]
            guard lhs.role == rhs.role, lhs.style == rhs.style,
                lhs.range.lowerBound == rhs.range.lowerBound + delta,
                lhs.range.upperBound == rhs.range.upperBound + delta
            else { break }
            suffix += 1
        }
        var lower = length
        var upper = 0
        if prefix < new.count - suffix {
            lower = min(lower, new[prefix].range.lowerBound)
            upper = max(upper, new[new.count - 1 - suffix].range.upperBound)
        }
        if prefix < old.count - suffix {
            lower = min(lower, old[prefix].range.lowerBound)
            upper = max(upper, old[old.count - 1 - suffix].range.upperBound + delta)
        }
        if let edited {
            lower = min(lower, edited.location)
            upper = max(upper, edited.location + edited.length)
        }
        lower = max(0, lower)
        upper = min(length, upper)
        guard upper > lower else { return }
        let span = NSRange(location: lower, length: upper - lower)
        storage.beginEditing()
        // Plain first: text typed after a styled token takes its font and underline with it.
        storage.addAttribute(.foregroundColor, value: Theme.Color.textTerminal.nsColor, range: span)
        SyntaxAttributes.restyleFonts(of: storage, in: span, style: [])
        storage.removeAttribute(.underlineStyle, range: span)
        // Every token the span covers, not only the changed ones: the edited range can reach past them,
        // and the span's plain colour would stay on the unchanged tokens it covers.
        for token in Self.tokens(in: lower..<upper, of: new) {
            let range = NSRange(location: token.range.lowerBound, length: token.range.count)
            guard NSMaxRange(range) <= length else { continue }
            SyntaxAttributes.add(token, to: storage, range: range)
        }
        storage.endEditing()
    }

    /// The tokens of `tokens`, in order and apart, that overlap `range`.
    static func tokens(in range: Range<Int>, of tokens: [SyntaxToken]) -> ArraySlice<SyntaxToken> {
        var low = 0
        var high = tokens.count
        while low < high {
            let middle = (low + high) / 2
            if tokens[middle].range.upperBound <= range.lowerBound { low = middle + 1 } else { high = middle }
        }
        var end = low
        while end < tokens.count, tokens[end].range.lowerBound < range.upperBound { end += 1 }
        return tokens[low..<end]
    }

    /// Colours the whole text again, as after loading.
    mutating func reset(_ storage: NSTextStorage, language: SyntaxLanguage?, semantic: [SyntaxToken]) {
        tokens = []
        previousLength = (storage.string as NSString).length
        apply(
            to: storage,
            language: language,
            semantic: semantic,
            edited: NSRange(location: 0, length: previousLength)
        )
    }

    private var previousLength = 0
}
