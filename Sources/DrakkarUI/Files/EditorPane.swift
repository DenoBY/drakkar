import AppKit
import DrakkarCore
import DrakkarState

/// The work area's hooks into an editor: what the pane cannot do alone.
@MainActor
protocol EditorPaneOwner: AnyObject {
    /// Opens the find bar, with the replace row for ⌘R.
    func paneWantsFind(replace: Bool)
    /// Moves to the next or previous match of the find bar.
    func paneWantsFindNext(backwards: Bool)
    /// Esc in the code: closes the find bar; false when it was not open.
    func paneCancelled() -> Bool
    /// The text changed: matches of the find bar move.
    func paneTextChanged()
    /// Open in Review from the editor's menu: Review on the copy the file belongs to.
    func paneWantsReview(of copy: URL, file: String)
}

/// One editor tab's view: the code with its gutter, and the change map.
final class EditorPane: FlippedView, NSTextViewDelegate {
    let document: EditorDocument
    let store: FilesStore
    private(set) weak var project: ProjectStore?
    weak var owner: (any EditorPaneOwner)?
    let codeView = CodeTextView.make()
    let scroll = ChromeScrollView()
    private let gutter: CodeGutter
    let changeMap = ChangeMapView()
    private var coloring = SyntaxColoring()
    private var lines = LineIndex()
    private var editedRange: NSRange?
    private(set) var loaded = false
    private var applyingReplacement = false
    /// True while a save's cleanup reports its change, which is not typing.
    private var applyingCleanup = false
    /// The pane's own undo history, so a reload clears it without touching other panes and fields.
    private let undo = EditorUndoManager()
    private var loop: ObservationLoop?
    /// Language features: completion, definition, signature help; set by the work area.
    var language: EditorLanguageController?

    // The preview of Markdown, SVG, CSV and TSV files only.
    var modeSwitch: MarkdownModeSwitch?
    var preview: MarkdownPreviewView?
    /// An SVG's picture in Split and Preview.
    var svgViewer: PictureViewer?
    /// A CSV or TSV file's table in Split and Preview.
    var tableView: CSVTableView?
    /// The delimiter picked in the status bar that the table was last read with; `nil` for the one found.
    var tableDelimiter: CSVDelimiter?
    /// True from another delimiter until the table read with it is shown: a render for typing keeps the reset.
    var tableNeedsReset = false
    let previewDivider = Surface(background: Theme.Color.borderDivider)
    let previewHandle = DividerHandle(.horizontal)
    /// The mode laid out now.
    var markdownMode: MarkdownViewMode = .editor
    /// Share of the width the source takes in Split.
    var splitFraction: CGFloat = 0.5
    var splitDragStart: CGFloat = 0
    var previewRender: Task<Void, Never>?
    /// True while the code scrolls to follow the preview, so it does not drive the preview back.
    var followingPreview = false
    /// The side ⌘F was last pressed in, in Split.
    var findsInPreview = false
    /// True once the code was laid out on screen; a file opened in Preview has it hidden until then.
    var codeLaidOut = false
    /// True while an SVG broken by typing keeps its last picture, until a further pause says why.
    var svgProblemWaits = false

    init(document: EditorDocument, store: FilesStore, project: ProjectStore?) {
        self.document = document
        self.store = store
        self.project = project
        scroll.drawsBackground = true
        scroll.backgroundColor = Theme.Color.surfaceTerminal.nsColor
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.borderType = .noBorder
        scroll.documentView = codeView
        gutter = CodeGutter(scrollView: scroll, codeView: codeView)
        scroll.verticalRulerView = gutter
        scroll.hasVerticalRuler = true
        scroll.rulersVisible = true
        super.init(frame: .zero)
        codeView.delegate = self
        codeView.commands = self
        codeView.drawsGuides = true
        codeView.indentUnit = document.format.indentUnit
        addSubview(scroll)
        // Under the scrollers, left of the vertical one, over the code.
        scroll.addSubview(changeMap, positioned: .below, relativeTo: scroll.verticalScroller)
        codeView.controlsOnTop = [changeMap]
        changeMap.onClick = { [weak self] y, change in self?.mapClicked(y: y, change: change) }
        codeView.postsFrameChangedNotifications = true
        scroll.contentView.postsFrameChangedNotifications = true
        // The clip view too: a taller pane shows more lines of a text view that is taller still.
        for resized in [codeView, scroll.contentView] as [NSView] {
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(codeViewResized),
                name: NSView.frameDidChangeNotification,
                object: resized
            )
        }
        loop = ObservationLoop { [weak self] in self?.render() }
        for change in [Notification.Name.NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange] {
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(undoneOrRedone),
                name: change,
                object: undo
            )
        }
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
        let changes = document.gitChanges.summary?.lines ?? []
        if gutter.changes != changes { gutter.changes = changes }
        if changeMap.changes != changes { changeMap.changes = changes }
        updateChangeMap()
        codeView.indentUnit = document.format.indentUnit
        let semantic = document.languageServer.semanticTokens
        if loaded, semantic != coloring.semantic, let storage = codeView.textStorage {
            coloring.apply(to: storage, language: document.language, semantic: semantic, edited: nil)
        }
        updateMarks()
        updateMarkdown()
        // After the mode: a reveal from a table's Preview brings the code back first.
        if let reveal = document.reveal, loaded {
            show(reveal)
        }
    }

    private func load(_ replacement: TextReplacement) {
        guard let storage = codeView.textStorage else { return }
        if loaded, let cleanup = replacement.cleanup {
            apply(cleanup, to: storage)
            document.replacementLoaded(replacement)
            return
        }
        applyingReplacement = true
        defer { applyingReplacement = false }
        let selection = codeView.selectedRange()
        if loaded, storage.string != replacement.text {
            let whole = NSRange(location: 0, length: storage.length)
            // The store's text goes in while the place's server is offline too: a read-only view refuses
            // every change, and the tab would show text the store no longer holds.
            let wasEditable = codeView.isEditable
            codeView.isEditable = true
            let accepted = codeView.shouldChangeText(in: whole, replacementString: replacement.text)
            if accepted {
                storage.replaceCharacters(in: whole, with: replacement.text)
                codeView.didChangeText()
            }
            codeView.isEditable = wasEditable
            // Kept for the next render: the editor and the store must not disagree on the text.
            guard accepted else { return }
            // Take and Apply are one undo step. A reload of a clean buffer is none:
            // undoing it would put the old text back and the next autosave would write it over the
            // agent's edit. The steps before it point into the old text, so they go too.
            if !replacement.isUndoable {
                codeView.breakUndoCoalescing()
                undo.removeAllActions()
            }
        } else if !loaded {
            storage.setAttributedString(
                NSAttributedString(string: replacement.text, attributes: CodeTextView.baseAttributes)
            )
            undo.removeAllActions()
            codeView.setSelectedRange(NSRange(location: 0, length: 0))
        }
        lines.rebuild(replacement.text)
        gutter.lines = lines
        needsLayout = true
        updateChangeMap()
        coloring.reset(storage, language: document.language, semantic: document.languageServer.semanticTokens)
        if loaded {
            let length = storage.length
            codeView.setSelectedRange(NSRange(location: min(selection.location, length), length: 0))
        }
        loaded = true
        document.replacementLoaded(replacement)
        renderPreview(after: nil)
        reportVisibleLines()
    }

    /// Applies what a save cleaned up in place, undone with the step before it: the caret and the scroll stay.
    private func apply(_ cleanup: TextCleanup, to storage: NSTextStorage) {
        guard !codeView.hasMarkedText(), document.diskMerge == nil, storage.string == cleanup.base else { return }
        let selections = codeView.selectedRanges.map(\.rangeValue)
        // The typing after it does not join the typing before.
        codeView.breakUndoCoalescing()
        let edits = cleanup.editsToApply
        let ranges = edits.map { NSValue(range: $0.range) }
        undo.recordJoinedToPrevious {
            guard codeView.shouldChangeText(inRanges: ranges, replacementStrings: edits.map(\.text)) else { return }
            storage.beginEditing()
            for edit in edits.reversed() { storage.replaceCharacters(in: edit.range, with: edit.text) }
            storage.endEditing()
            applyingCleanup = true
            codeView.didChangeText()
            applyingCleanup = false
        }
        codeView.breakUndoCoalescing()
        codeView.selectedRanges = selections.map { NSValue(range: cleanup.moved($0)) }
        // The range noted for the colours covers one edit, in the old text.
        coloring.reset(storage, language: document.language, semantic: document.languageServer.semanticTokens)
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
        if !codeLaidOut { layoutSubtreeIfNeeded() }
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

    /// Marks the server's diagnostics, then the members nothing in the project uses: one place with
    /// both lists the server's messages first.
    private func updateMarks() {
        let diagnostics = document.languageServer.diagnostics + document.members.unused
        guard loaded else { return }
        codeView.marks = diagnostics.map { CodeMark($0, in: lines) }
    }

    /// Tells the store which lines are on screen: only their declarations are asked about.
    private func reportVisibleLines() {
        guard loaded, codeView.textLayoutManager != nil else { return }
        let visible = codeView.visibleRect
        guard visible.height > 0 else { return }
        let first = lines.line(of: codeView.characterIndexForInsertion(at: NSPoint(x: 0, y: visible.minY)))
        let last = lines.line(of: codeView.characterIndexForInsertion(at: NSPoint(x: 0, y: visible.maxY)))
        store.languages.editorShows(document, lines: min(first, last)...max(first, last))
    }

    /// The text a diagnostic's squiggle goes under.
    ///
    /// An empty range, such as a missing `;` at the end of a line, gets the one character after
    /// it, which at the end of a line is the newline: its box sits right after the last glyph of
    /// that line.
    static func squiggleRange(from start: BufferPosition, to end: BufferPosition, in lines: LineIndex) -> NSRange {
        let start = lines.offset(line: start.line, column: start.column)
        var end = lines.offset(line: end.line, column: end.column)
        if end <= start { end = min(lines.length, start + 1) }
        return NSRange(location: start, length: end - start)
    }

    @objc private func codeViewResized() {
        updateChangeMap()
        reportVisibleLines()
    }

    /// Places the change marks by the layout of the changed lines, so they follow the code.
    private func updateChangeMap() {
        guard loaded else { return }
        changeMap.documentHeight = codeView.frame.height
        changeMap.spans = changeMap.changes.map { change in
            let first = codeView.lineBand(at: lines.offset(line: change.lines.lowerBound - 1, column: 0))
            // Lines removed below the last one, such as a dropped final line break, mark its bottom.
            let isPastEnd = change.lines.lowerBound > lines.lineCount
            let top = (isPastEnd ? first?.maxY : first?.minY) ?? 0
            guard change.kind != .removed else { return ChangeMapView.Span(change: change, top: top, bottom: top) }
            let last = codeView.lineBand(at: lines.offset(line: change.lines.upperBound - 1, column: 0))
            return ChangeMapView.Span(change: change, top: top, bottom: last?.maxY ?? top)
        }
    }

    /// Scrolls the code to the line a click on the map points at; a click on a mark also puts the caret there.
    private func mapClicked(y: CGFloat, change: LineChange?) {
        let visible = scroll.contentView.bounds
        let limit = max(0, codeView.frame.height - visible.height)
        let target = min(max(0, y - visible.height / 2), limit)
        scroll.contentView.scroll(to: NSPoint(x: visible.minX, y: target))
        scroll.reflectScrolledClipView(scroll.contentView)
        if let change {
            let start = lines.offset(line: change.lines.lowerBound - 1, column: 0)
            codeView.setSelectedRange(NSRange(location: start, length: 0))
        }
    }

    @objc private func scrolled() {
        language?.closePopups()
        if codeWidth > codeView.frame.width { needsLayout = true }
        codeScrolled()
        reportVisibleLines()
    }

    override func layout() {
        super.layout()
        let mapWidth = FilesMetrics.changeMapWidth
        let source = layoutMarkdown()
        scroll.frame = NSRect(x: 0, y: 0, width: source, height: bounds.height)
        if !scroll.isHidden, scroll.frame.width > 0 { codeLaidOut = true }
        let mapX = max(0, source - ScrollerMetrics.strip - mapWidth)
        let map = NSRect(x: mapX, y: 0, width: mapWidth, height: bounds.height)
        if changeMap.frame != map {
            changeMap.frame = map
            window?.invalidateCursorRects(for: codeView)
        }
        fitCodeView()
        updateChangeMap()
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
        codeView.widestLineWidth = codeWidth
        let size = NSSize(width: max(visible.width, codeWidth), height: max(codeView.frame.height, visible.height))
        if codeView.frame.size != size { codeView.setFrameSize(size) }
    }

    /// Width of the longest line with the padding on both sides, the change map and the scroller's strip: the
    /// caret line and the margin run under them to the edge, but the end of a line scrolls clear of them.
    ///
    /// TextKit 2 lays out only the lines near the visible ones, so the longest line is counted in
    /// columns; a laid-out line wider than its columns, such as one with CJK or emoji, widens it.
    private var codeWidth: CGFloat {
        let counted = CGFloat(lines.widestColumns) * CodeTextView.columnWidth
        let laidOut = codeView.textLayoutManager?.usageBoundsForTextContainer.maxX ?? 0
        let overlays = ScrollerMetrics.strip + FilesMetrics.changeMapWidth
        return ceil(max(counted, laidOut) + codeView.textContainerInset.width * 2 + overlays)
    }

    // MARK: - Text delegate

    func undoManager(for view: NSTextView) -> UndoManager? {
        undo
    }

    func textDidChange(_ notification: Notification) {
        textChanged(fromHistory: undo.isUndoing || undo.isRedoing)
    }

    /// Takes the text after Undo or Redo: `NSTextView` changes it without sending `textDidChange`.
    @objc private func undoneOrRedone() {
        textChanged(fromHistory: true)
    }

    private func textChanged(fromHistory: Bool) {
        guard let storage = codeView.textStorage else { return }
        let text = storage.string
        lines.rebuild(text)
        reportCaret()
        gutter.lines = lines
        needsLayout = true
        updateChangeMap()
        let edited = editedRange.map { NSIntersectionRange($0, NSRange(location: 0, length: storage.length)) }
        editedRange = nil
        if !applyingReplacement || loaded {
            store.edited(document, text: text, fromHistory: fromHistory)
        }
        // After the store: it moves the server's colours onto the new text.
        coloring.apply(
            to: storage,
            language: document.language,
            semantic: document.languageServer.semanticTokens,
            edited: edited
        )
        // Marks are text offsets: an edit above one moves its text even when the diagnostic's
        // line and column stay, so they are placed again on every edit, not only when the
        // diagnostics change.
        updateMarks()
        owner?.paneTextChanged()
        // Only typing asks the server for completions: the character before the caret says nothing after Undo or a cleanup.
        if fromHistory || applyingCleanup {
            language?.definitionLink.textChanged()
        } else {
            language?.textChanged()
        }
        renderPreview(after: FilesMetrics.markdownRenderDelay)
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        gutter.needsDisplay = true
        language?.selectionChanged()
        reportCaret()
    }

    /// Tells the store where the caret is; an edit reports it again, as the selection moves before the lines are counted.
    private func reportCaret() {
        let selection = codeView.selectedRange()
        store.caretMoved(
            document,
            to: lines.position(of: selection.location),
            selection: selection.length,
            end: lines.position(of: NSMaxRange(selection))
        )
    }

    func textView(
        _ textView: NSTextView,
        shouldChangeTextIn affectedCharRange: NSRange,
        replacementString: String?
    ) -> Bool {
        guard document.diskMerge == nil else { return false }
        // The text storage's delegate is TextKit 2's content storage, so edits are noted here:
        // the range in the new text is where the replacement lands.
        let inserted = NSRange(
            location: affectedCharRange.location,
            length: (replacementString as NSString?)?.length ?? 0
        )
        editedRange = editedRange.map { NSUnionRange($0, inserted) } ?? inserted
        return true
    }

    /// Lights the find bar's match in focus.
    ///
    /// Only the view's pill changes: the text keeps its syntax colours, so nothing has to be put back
    /// when the match moves or find closes.
    func markCurrentMatch(_ range: NSRange?) {
        codeView.currentMatch = range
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
        findsInPreview = false
        owner?.paneWantsFind(replace: replace)
    }

    func codeViewFindNext(backwards: Bool) {
        owner?.paneWantsFindNext(backwards: backwards)
    }

    func codeViewCancel() -> Bool {
        if language?.closePopups() == true { return true }
        return owner?.paneCancelled() ?? false
    }

    func codeViewGoToDefinition(at offset: Int) {
        language?.goToDefinition(at: lines.position(of: offset))
    }

    func codeViewHover(at offset: Int?, isCommandDown: Bool) {
        language?.definitionLink.hover(at: offset, isCommandDown: isCommandDown)
    }

    func codeViewCommandClick(at offset: Int) -> Bool {
        language?.definitionLink.click(at: offset) ?? false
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

    func codeViewMenuWillOpen() -> CodeMenuContext {
        language?.closePopups()
        let review: CodeMenuContext.Review
        if !store.isInRepository(document.path, in: document.copy) {
            review = .unavailable
        } else if let changes = document.gitChanges.summary, changes.isNew || changes.additions + changes.deletions > 0
        {
            review = .changed
        } else {
            review = .unchanged
        }
        let keymap = project?.windowApp?.settings.keymap ?? [:]
        return CodeMenuContext(
            hasDefinition: store.languages.languageFeatures(of: document)?.hasDefinition == true,
            review: review,
            path: store.absolutePath(document.path, in: document.copy),
            replaceKeys: Keymap.keys(ofCommand: "replaceInFile", in: keymap),
            askLines: document.selectedCode?.lines,
            askKeys: Keymap.keys(ofCommand: "ask", in: keymap)
        )
    }

    func codeViewOpenInReview() {
        owner?.paneWantsReview(of: document.copy, file: document.path)
    }

    func codeViewAsk() {
        project?.askInPanel(about: document.selectedCode ?? AskCode(path: document.path), in: document.copy)
    }

    func codeViewFocusLost() {
        language?.closeHint()
    }
}
