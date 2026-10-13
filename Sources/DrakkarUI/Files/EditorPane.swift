import AppKit
import DrakkarCore
import DrakkarState

/// The work area's hooks into an editor: what the pane cannot do alone.
@MainActor
protocol EditorPaneOwner: AnyObject {
    /// Opens the find bar, with the replace row for ⌥⌘F.
    func paneWantsFind(replace: Bool)
    /// Moves to the next or previous match of the find bar.
    func paneWantsFindNext(backwards: Bool)
    /// Esc in the code: closes the find bar.
    func paneCancelled()
    /// The text changed: matches of the find bar move.
    func paneTextChanged()
}

/// One editor tab's view: the scope row, the code with its gutter, and the change map.
final class EditorPane: FlippedView, NSTextViewDelegate {
    let document: EditorDocument
    let store: FilesStore
    weak var owner: (any EditorPaneOwner)?
    let codeView = CodeTextView.make()
    private let scroll = NSScrollView()
    private let gutter: CodeGutter
    private let crumb = ScopeRow()
    private let changeMap = ChangeMapView()
    private var coloring = SyntaxColoring()
    private var lines = LineIndex()
    private var editedRange: NSRange?
    private var loaded = false
    private var applyingReplacement = false
    private var loop: ObservationLoop?
    /// Language features: completion, definition, signature help; set by the work area.
    var language: EditorLanguageController?

    init(document: EditorDocument, store: FilesStore) {
        self.document = document
        self.store = store
        scroll.drawsBackground = true
        scroll.backgroundColor = Theme.Color.surfaceTerminal.nsColor
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.borderType = .noBorder
        scroll.documentView = codeView
        gutter = CodeGutter(scrollView: scroll, codeView: codeView)
        scroll.verticalRulerView = gutter
        scroll.hasVerticalRuler = true
        scroll.rulersVisible = true
        super.init(frame: .zero)
        codeView.delegate = self
        codeView.commands = self
        codeView.indentUnit = document.format.indentUnit
        [crumb, scroll, changeMap].forEach(addSubview)
        loop = ObservationLoop { [weak self] in self?.render() }
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(scrolled),
            name: NSView.boundsDidChangeNotification,
            object: scroll.contentView
        )
        scroll.contentView.postsBoundsChangedNotifications = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    isolated deinit {
        NotificationCenter.default.removeObserver(self)
    }

    // MARK: - Render

    private func render() {
        if let replacement = document.replacement {
            load(replacement)
        }
        if let reveal = document.reveal, loaded {
            show(reveal)
        }
        let changes = document.changes?.lines ?? []
        if gutter.changes != changes { gutter.changes = changes }
        if changeMap.changes != changes { changeMap.changes = changes }
        codeView.indentUnit = document.format.indentUnit
        updateSquiggles()
    }

    private func load(_ replacement: TextReplacement) {
        guard let storage = codeView.textStorage else { return }
        applyingReplacement = true
        defer { applyingReplacement = false }
        let selection = codeView.selectedRange()
        if loaded, storage.string != replacement.text {
            // A reload after a change on disk is one undo step.
            let whole = NSRange(location: 0, length: storage.length)
            if codeView.shouldChangeText(in: whole, replacementString: replacement.text) {
                storage.replaceCharacters(in: whole, with: replacement.text)
                codeView.didChangeText()
            }
        } else if !loaded {
            storage.setAttributedString(
                NSAttributedString(string: replacement.text, attributes: CodeTextView.baseAttributes)
            )
            codeView.undoManager?.removeAllActions(withTarget: storage)
            codeView.setSelectedRange(NSRange(location: 0, length: 0))
        }
        lines.rebuild(replacement.text)
        gutter.lines = lines
        changeMap.lineCount = lines.lineCount
        coloring.reset(storage, language: document.language)
        if loaded {
            let length = storage.length
            codeView.setSelectedRange(NSRange(location: min(selection.location, length), length: 0))
        }
        loaded = true
        document.replacementLoaded(replacement)
        updateCrumb()
    }

    private func show(_ reveal: TextReveal) {
        let range: NSRange
        switch reveal.place {
        case .line(let line, let column, let length):
            let start = lines.offset(line: line - 1, column: column)
            range = NSRange(location: start, length: min(length, max(0, lines.length - start)))
        case .range(let value):
            range = NSRange(location: min(value.location, lines.length), length: 0)
        }
        document.revealDone(reveal)
        window?.makeFirstResponder(codeView)
        codeView.setSelectedRange(range)
        scrollToCenter(range)
    }

    /// Scrolls so that `range` sits in the middle third of the view.
    func scrollToCenter(_ range: NSRange) {
        codeView.layoutSubtreeIfNeeded()
        guard let rect = codeView.rects(for: NSRange(location: range.location, length: 0)).first else {
            codeView.scrollRangeToVisible(range)
            return
        }
        let visible = scroll.contentView.bounds
        if visible.insetBy(dx: 0, dy: visible.height / 3).contains(NSPoint(x: visible.midX, y: rect.midY)) { return }
        let y = max(0, rect.midY - visible.height / 2)
        // The clip view starts left of zero under the gutter; the horizontal position stays.
        scroll.contentView.scroll(to: NSPoint(x: visible.minX, y: y))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    private func updateSquiggles() {
        let diagnostics = document.diagnostics
        guard loaded else { return }
        let squiggles = diagnostics.compactMap { diagnostic -> (NSRange, NSColor)? in
            let start = lines.offset(line: diagnostic.start.line, column: diagnostic.start.column)
            var end = lines.offset(line: diagnostic.end.line, column: diagnostic.end.column)
            if end <= start { end = min(lines.length, start + 1) }
            let color: RGBA =
                switch diagnostic.severity {
                case .error: Theme.Color.statusError
                case .warning: Theme.Color.statusWaiting
                case .information: Theme.Color.statusWorking
                }
            return (NSRange(location: start, length: end - start), color.nsColor)
        }
        codeView.squiggles = squiggles.map { (range: $0.0, color: $0.1) }
        codeView.toolTip = nil
    }

    // MARK: - Scope row

    private func updateCrumb() {
        let caret = codeView.selectedRange().location
        let text = codeView.string as NSString
        let line = lines.line(of: caret)
        let lineRange = text.lineRange(for: NSRange(location: min(caret, text.length), length: 0))
        let current = text.substring(with: lineRange).trimmingCharacters(in: .newlines)
        let chain = ScopeRow.chain(in: text, lines: lines, line: line, text: current)
        crumb.show(chain, language: document.language)
        if crumb.isHidden != chain.isEmpty {
            crumb.isHidden = chain.isEmpty
            needsLayout = true
        }
    }

    @objc private func scrolled() {
        language?.closePopups()
    }

    override func layout() {
        super.layout()
        let crumbHeight = crumb.isHidden ? 0 : FilesMetrics.crumbHeight
        let mapWidth = FilesMetrics.changeMapWidth
        crumb.frame = NSRect(x: 0, y: 0, width: bounds.width - mapWidth, height: crumbHeight)
        scroll.frame = NSRect(x: 0, y: crumbHeight, width: bounds.width - mapWidth, height: bounds.height - crumbHeight)
        changeMap.frame = NSRect(x: bounds.width - mapWidth, y: 0, width: mapWidth, height: bounds.height)
        fitCodeView()
    }

    /// Sizes the text view to the visible text area: never narrower or shorter, and no wider than
    /// its longest line, so the view scrolls sideways only when a line does not fit.
    ///
    /// The gutter is a ruler that the clip view runs under, inset by the gutter's width; the text
    /// sees the clip view's width less that inset.
    private func fitCodeView() {
        scroll.tile()
        let content = scroll.contentSize
        let visible = NSSize(
            width: max(0, content.width - scroll.contentView.contentInsets.left),
            height: content.height
        )
        codeView.minSize = visible
        let lineWidth = codeView.textLayoutManager.map { ceil($0.usageBoundsForTextContainer.maxX) } ?? 0
        let size = NSSize(width: max(visible.width, lineWidth), height: max(codeView.frame.height, visible.height))
        if codeView.frame.size != size { codeView.setFrameSize(size) }
    }

    // MARK: - Text delegate

    func textDidChange(_ notification: Notification) {
        guard let storage = codeView.textStorage else { return }
        let text = storage.string
        lines.rebuild(text)
        gutter.lines = lines
        changeMap.lineCount = lines.lineCount
        let edited = editedRange.map { NSIntersectionRange($0, NSRange(location: 0, length: storage.length)) }
        editedRange = nil
        coloring.apply(to: storage, language: document.language, edited: edited)
        if !applyingReplacement || loaded {
            store.edited(document, text: text)
        }
        owner?.paneTextChanged()
        language?.textChanged()
        updateCrumb()
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        updateCrumb()
        gutter.needsDisplay = true
        language?.selectionChanged()
        let selection = codeView.selectedRange()
        store.caretMoved(document, to: lines.position(of: selection.location), selection: selection.length)
    }

    func textView(
        _ textView: NSTextView,
        shouldChangeTextIn affectedCharRange: NSRange,
        replacementString: String?
    ) -> Bool {
        guard document.merge == nil else { return false }
        // The text storage's delegate is TextKit 2's content storage, so edits are noted here:
        // the range in the new text is where the replacement lands.
        let inserted = NSRange(
            location: affectedCharRange.location,
            length: (replacementString as NSString?)?.length ?? 0
        )
        editedRange = editedRange.map { NSUnionRange($0, inserted) } ?? inserted
        return true
    }

    /// Lights the find bar's match in focus: dark text on the bright fill, as the board draws it.
    func markCurrentMatch(_ range: NSRange?) {
        let old = codeView.currentMatch
        codeView.currentMatch = range
        guard old != range, let storage = codeView.textStorage else { return }
        if let old, NSMaxRange(old) <= storage.length {
            coloring.apply(to: storage, language: document.language, edited: old)
        }
        if let range, NSMaxRange(range) <= storage.length {
            storage.addAttribute(.foregroundColor, value: Theme.Color.backdrop.nsColor, range: range)
        }
    }

    /// Position of the caret: line and column, both zero-based.
    var caret: BufferPosition {
        lines.position(of: codeView.selectedRange().location)
    }

    /// The line index of the text shown.
    var lineIndex: LineIndex { lines }
}

extension EditorPane: CodeTextViewCommands {
    func codeViewSave() {
        Task { await store.save(document) }
    }

    func codeViewFind(replace: Bool) {
        owner?.paneWantsFind(replace: replace)
    }

    func codeViewFindNext(backwards: Bool) {
        owner?.paneWantsFindNext(backwards: backwards)
    }

    func codeViewCancel() {
        if language?.closePopups() == true { return }
        owner?.paneCancelled()
    }

    func codeViewGoToDefinition(at offset: Int) {
        language?.goToDefinition(at: lines.position(of: offset))
    }

    func codeViewNavigate(back: Bool) {
        store.navigate(back: back)
    }

    func codeViewCompletionKey(_ key: CodeTextView.CompletionKey) -> Bool {
        language?.handle(key) ?? false
    }

    func codeViewRequestCompletion() {
        language?.requestCompletion()
    }

    func codeViewNextPlaceholder() -> Bool {
        language?.nextPlaceholder() ?? false
    }
}

/// The row above the code that names the definitions around the caret: `class Connection › def attach(self)`.
private final class ScopeRow: Surface {
    private let label = TextLabel("", font: FilesFonts.monoSmall, color: Theme.Color.textMuted)

    init() {
        super.init(background: Theme.Color.surfaceSidebar)
        dividers = [.bottom]
        label.font = FilesFonts.codeCaption
        addSubview(label)
        isHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Definition lines that enclose `line`, outermost first.
    static func chain(in text: NSString, lines: LineIndex, line: Int, text current: String) -> [String] {
        // Only the lines above the caret matter, and only a window of them keeps long files fast.
        let first = max(0, line - 400)
        var numbered: [(number: Int, text: String)] = []
        for index in first..<line {
            let start = lines.offset(line: index, column: 0)
            let end = lines.offset(line: index, column: .max)
            numbered.append((index + 1, text.substring(with: NSRange(location: start, length: end - start))))
        }
        let scopes = DiffScopes(lines: numbered)
        var chain: [String] = []
        var probe = (line: line + 1, text: current)
        while let definition = scopes.enclosing(line: probe.line, text: probe.text) {
            chain.insert(definition.text.trimmingCharacters(in: .whitespaces), at: 0)
            probe = (definition.line, definition.text)
        }
        return chain
    }

    func show(_ chain: [String], language: SyntaxLanguage?) {
        let font = label.font ?? FilesFonts.monoSmall
        let text = NSMutableAttributedString()
        for (index, definition) in chain.enumerated() {
            if index > 0 {
                text.append(
                    NSAttributedString(
                        string: " › ",
                        attributes: [.font: font, .foregroundColor: Theme.Color.textMuted.nsColor]
                    )
                )
            }
            text.append(Self.colored(Self.signature(definition), language: language, font: font))
        }
        label.attributedStringValue = text
        needsLayout = true
    }

    /// The definition without its body opener: `def attach(self, session_id)`.
    private static func signature(_ line: String) -> String {
        var text = line
        for opener in [" {", ":", "{"] where text.hasSuffix(opener) {
            text = String(text.dropLast(opener.count))
        }
        if let arrow = text.range(of: " ->") { text = String(text[..<arrow.lowerBound]) }
        return text.trimmingCharacters(in: .whitespaces)
    }

    private static func colored(_ line: String, language: SyntaxLanguage?, font: NSFont) -> NSAttributedString {
        let result = NSMutableAttributedString(
            string: line,
            attributes: [.font: font, .foregroundColor: Theme.Color.textMuted.nsColor]
        )
        guard let language else { return result }
        var named = false
        for token in SyntaxHighlighter.tokens(in: line, language: language) {
            let range = NSRange(location: token.range.lowerBound, length: token.range.count)
            result.addAttribute(.foregroundColor, value: token.role.color.nsColor, range: range)
            if token.role == .function || token.role == .magic { named = true }
        }
        // A class name has no role of its own; the word after the keyword is the name.
        if !named, let keyword = line.range(of: #"^\S+\s+"#, options: .regularExpression) {
            let rest = line[keyword.upperBound...]
            let name = rest.prefix { $0.isLetter || $0.isNumber || $0 == "_" }
            let start = line.utf16.distance(from: line.startIndex, to: keyword.upperBound)
            result.addAttribute(
                .foregroundColor,
                value: Theme.Color.textPrimary.nsColor,
                range: NSRange(location: start, length: name.utf16.count)
            )
        }
        return result
    }

    override func layout() {
        super.layout()
        place(label, x: FilesMetrics.crumbInset, height: bounds.height, width: bounds.width - FilesMetrics.crumbInset)
    }
}
