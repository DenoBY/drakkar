import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// Receives what the user does in a ``DiffView``.
package protocol DiffViewDelegate: AnyObject {
    /// Called when the user clicks a line number, or presses Return on one line: the place to
    /// start a note.
    func diffView(_ diffView: DiffView, didClickLineNumberOf line: DiffRowLine)
    /// Called when a mode key switched the mode, so a header control can follow.
    func diffView(_ diffView: DiffView, didChangeModeTo mode: DiffMode)
    /// Called when Return asks for one note on several picked rows.
    func diffView(_ diffView: DiffView, didAskNoteOn pick: DiffPick)
    /// Called when `i` asks to edit the file at a new-file line.
    func diffView(_ diffView: DiffView, openInEditorAt line: Int)
    /// Called when ⌥↓ or ⌥↑ asks for the next or previous file.
    func diffView(_ diffView: DiffView, stepFileBy offset: Int)
    /// Called when ←, Esc without a selection, Tab or ⇧Tab asks to leave the diff.
    ///
    /// - Returns: True when the keyboard went elsewhere; false lets the key go on as usual.
    func diffViewWantsToLeave(_ diffView: DiffView) -> Bool
    /// Called after a copy, with the notice the view shows in the window to confirm it.
    func diffView(_ diffView: DiffView, didCopy title: String, detail: String)
    /// Called when ↶, Rollback this change or ⌥⌘Z asks to roll blocks of changes back.
    func diffView(_ diffView: DiffView, rollBack blocks: [ChangeBlock])
    /// Called when the rows on screen changed: another file or mode, a fold opened, the file read again.
    func diffViewDidReloadRows(_ diffView: DiffView)
    /// Called when ⌘G, or ⇧⌘G when `backwards`, asks for the next find match.
    ///
    /// - Returns: True when find was open and moved; false lets the key go on as usual.
    func diffView(_ diffView: DiffView, findNextBackwards backwards: Bool) -> Bool
    /// Called when Esc has no selection of the diff's to drop, before it asks to leave the diff.
    ///
    /// - Returns: True when it closed something, such as find; the diff keeps the keyboard then.
    func diffViewCancelled(_ diffView: DiffView) -> Bool
    /// Called when the code the selection picks changed: ``DiffView/selectedCode``.
    func diffViewDidChangeSelection(_ diffView: DiffView)
    /// Called when Ask about lines asks Ask about the pick's code.
    func diffView(_ diffView: DiffView, askAbout code: AskCode)
}

extension DiffViewDelegate {
    package func diffView(_ diffView: DiffView, didClickLineNumberOf line: DiffRowLine) {}
    package func diffView(_ diffView: DiffView, didChangeModeTo mode: DiffMode) {}
    package func diffView(_ diffView: DiffView, didAskNoteOn pick: DiffPick) {}
    package func diffView(_ diffView: DiffView, openInEditorAt line: Int) {}
    package func diffView(_ diffView: DiffView, stepFileBy offset: Int) {}
    package func diffViewWantsToLeave(_ diffView: DiffView) -> Bool { false }
    package func diffView(_ diffView: DiffView, didCopy title: String, detail: String) {}
    package func diffView(_ diffView: DiffView, rollBack blocks: [ChangeBlock]) {}
    package func diffViewDidReloadRows(_ diffView: DiffView) {}
    package func diffView(_ diffView: DiffView, findNextBackwards backwards: Bool) -> Bool { false }
    package func diffViewCancelled(_ diffView: DiffView) -> Bool { false }
    package func diffViewDidChangeSelection(_ diffView: DiffView) {}
    package func diffView(_ diffView: DiffView, askAbout code: AskCode) {}
}

/// A read-only view of one file diff: Whole file, Changes and Final.
///
/// Keys while focused: `w` Whole file, `c` Changes, `f` Final and back (`a` toggles Whole file and Changes), `[` and `]`
/// go to the previous and next change, Return opens the first fold on screen. Clicking a
/// line number calls the delegate; views placed below lines (notes) scroll with the rows.
///
/// With ``Options/lines`` on, the view also has a line cursor, picks rows and text and copies
/// them (see `DiffView+Lines.swift`).
package final class DiffView: NSView {
    /// What the line cursor and selection can do.
    package enum Lines: Sendable {
        /// No cursor: the keys scroll (the Commit dialog).
        case none
        /// Cursor, selection, copy keys, notes on lines and ranges, and opening the editor (Review).
        case review
        /// Cursor, selection and copy keys, without notes or the editor (a commit's file in a tab of its own).
        case read
    }

    /// What the view shows around the rows.
    package struct Options: Sendable {
        package var numberColumns: DiffMetrics.NumberColumns
        package var showsChangeMap: Bool
        package var showsStickyHeader: Bool
        package var lines: Lines
        /// Space left of the note column: ``DiffMetrics/noteInset``.
        package var noteInset: CGFloat
        /// True when a file without text is named with the reason (`dump.sql is too large to show
        /// (3.1 MB)`), as in Review; otherwise it reads `Binary file`, as in the Commit window and
        /// the Git log, where a new file's lines do not say why they are missing.
        package var namesUnreadable: Bool

        package init(
            numberColumns: DiffMetrics.NumberColumns = .oldAndNew,
            showsChangeMap: Bool = true,
            showsStickyHeader: Bool = false,
            lines: Lines = .none,
            noteInset: CGFloat = 0,
            namesUnreadable: Bool = false
        ) {
            self.numberColumns = numberColumns
            self.showsChangeMap = showsChangeMap
            self.showsStickyHeader = showsStickyHeader
            self.lines = lines
            self.noteInset = noteInset
            self.namesUnreadable = namesUnreadable
        }
    }

    package weak var delegate: (any DiffViewDelegate)?
    /// Answers the ⌘-hover link and Go to definition; without one the diff has neither.
    package weak var definitions: (any DiffDefinitionProvider)? {
        didSet {
            definitionWindowChanged()
            definitionTextChanged()
        }
    }

    /// Where copies go; tests give a private one so they leave the user's clipboard alone.
    package var pasteboard = NSPasteboard.general

    /// The diff shown.
    ///
    /// Another file closes the folds, drops views below lines and scrolls to the top. The same file
    /// read again (a rollback, an agent's write) keeps its place, its open folds, its views below lines
    /// and the colours until the new ones are ready. Search hits always go; ``noteLines`` stay as the
    /// caller set them.
    package var document: DiffDocument? {
        didSet {
            let left = oldValue.map { Self.place($0.diff.change.path, revision: documentRevision) }
            let shown = document.map { Self.place($0.diff.change.path, revision: revision) }
            documentRevision = revision
            let isSameFile = left != nil && left == shown
            let top = isSameFile ? topLine() : nil
            // Gaps are numbered by the hunks around them: with as many hunks they are the same gaps.
            if !isSameFile || oldValue?.diff.hunks.count != document?.diff.hunks.count {
                revealed = [:]
            }
            // A press in the old rows would go on in rows that are not there any more.
            drag = nil
            findMatches = []
            currentFindMatch = nil
            content.findHighlights = [:]
            if !isSameFile {
                accessories.values.forEach { $0.removeFromSuperview() }
                accessories = [:]
            }
            // Every line of the file goes through a regex on main: only the sticky header needs it.
            scopes = options.showsStickyHeader ? Self.scopes(of: document) : DiffScopes(lines: [])
            cutAnchors = document?.diff.cutAnchors ?? [:]
            changeBlocks = document?.diff.changeBlocks ?? []
            startColouring(keepingCurrent: isSameFile)
            definitionTextChanged()
            switchCursor(from: left, to: shown)
            reloadRows()
            restoreTopLine(top)
            // The cursor stays where it is in the same file: a write must not scroll the view to it.
            if !isSameFile { placeCursorOnFocus() }
        }
    }

    /// The commit the next ``document`` is from, `nil` for the working copy: a copied reference names it,
    /// `@a.py#L17 (a41c9e2)`, and the same path from another revision is another file, with a cursor of its own.
    package var revision: String?
    /// The ``revision`` of the document shown.
    private var documentRevision: String?

    /// What tells files apart for the cursor and for a file read again: the path, and the commit it is from.
    private static func place(_ path: String, revision: String?) -> String {
        revision.map { "\($0)\u{0}\(path)" } ?? path
    }

    /// The layout; keeps the line at the top in place when it changes.
    package var mode = DiffMode.changes {
        didSet {
            guard mode != oldValue else { return }
            let top = topLine()
            // Changes has no change map: its width goes to the code before the rows are laid out.
            placeScrollAndMap()
            needsLayout = true
            reloadRows()
            restoreTopLine(top)
        }
    }

    /// Lines with a note, marked with a dot in the gutter.
    package var noteLines: Set<DiffLineID> = [] {
        didSet {
            content.noteLines = noteLines
            content.gutter.needsDisplay = true
        }
    }

    /// Lines of ``noteLines`` whose note is outdated, marked with a ring instead of the dot.
    package var outdatedNoteLines: Set<DiffLineID> = [] {
        didSet {
            guard outdatedNoteLines != oldValue else { return }
            content.outdatedNoteLines = outdatedNoteLines
            content.gutter.needsDisplay = true
        }
    }

    /// True when blocks of changes roll back one at a time; never in Final.
    ///
    /// ↶ over a hovered block, Rollback this change in the menu and ⌥⌘Z.
    package var rollsBackBlocks = false {
        didSet { if rollsBackBlocks != oldValue { updateRollbackHover() } }
    }

    /// Why the blocks do not roll back now although ``rollsBackBlocks``, such as a file still in conflict:
    /// no ↶, and Rollback this change stays in the menu, off, with this as its tooltip.
    package var rollbackRefusal: String? {
        didSet { if rollbackRefusal != oldValue { updateRollbackHover() } }
    }

    /// Counts documents shown, so colours highlighted for an earlier one are dropped.
    package private(set) var documentGeneration = 0

    /// Syntax colours of the current document; empty until highlighting off the main actor finishes.
    package private(set) var syntaxColors = DiffSyntaxColors.none

    /// The rows on screen in the current mode, top to bottom.
    package private(set) var rows: [DiffRow] = []

    let options: Options
    let metrics: DiffMetrics
    let scrollView = ChromeScrollView()
    let content: DiffContentView
    private let changeMap: DiffChangeMapView
    private let sticky: DiffStickyHeaderView

    private var revealed: [Int: DiffGapReveal] = [:]
    private var scopes = DiffScopes(lines: [])
    /// For each row, the new-file line whose scope the sticky header shows; for a removed row and a
    /// fold, the line after the cut or the first hidden line.
    var anchors: [(number: Int, text: String)?] = []
    var rowIndexByID: [DiffLineID: Int] = [:]
    var blockStarts: [Int] = []
    /// How the line cursor sees each row.
    var stops: [DiffStop] = []
    /// For each removed line of the document, by old number, the new-file line it was cut before.
    var cutAnchors: [Int: Int] = [:]

    // State of the line cursor; see `DiffView+Lines.swift`.
    var cursor: DiffCursorPlace?
    var selection: DiffSelection?
    var textPick: DiffTextPick?
    /// ``selectedCode`` as the delegate was last told it.
    var toldCode: AskCode?
    /// The shortcut Settings › Keymap gives Ask, shown by Ask about lines.
    package var askKeys: String?
    /// The user's keymap, for Copy reference and its menu rows.
    package var keymap: () -> [String: String] = { [:] }
    var drag: DiffDrag?
    /// Where the cursor was in files shown before, by path, so it comes back to its place.
    var cursorByPath: [String: DiffCursorPlace] = [:]
    /// The ⌘-hover link; see `DiffView+Definition.swift`.
    let definitionHover = DiffDefinitionHover()
    /// ↶ of the block under the mouse; see `DiffView+Rollback.swift`.
    let rollbackButton = DiffRollbackButton()
    /// The block ↶ rolls back.
    var hoveredBlock: ChangeBlock?
    /// The document's blocks of changes, found once per document: every mouse move looks one up.
    var changeBlocks: [ChangeBlock] = []
    private var accessories: [DiffLineID: NSView] = [:]
    private var findMatches: [DiffTextMatch] = []
    private var currentFindMatch: Int?
    /// ``findText`` of the rows on screen; `nil` until asked for after they change.
    private var cachedFindText: DiffFindText?
    private var maxColumns = 0
    private var colouring: Task<Void, Never>?

    /// Creates an empty diff view.
    package init(options: Options = Options()) {
        self.options = options
        metrics = DiffMetrics(numberColumns: options.numberColumns, noteInset: options.noteInset)
        content = DiffContentView(metrics: metrics)
        changeMap = DiffChangeMapView(metrics: metrics)
        sticky = DiffStickyHeaderView(metrics: metrics, renderer: content.renderer, columns: content.columns)
        super.init(frame: .zero)
        setUpViews()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override package var isFlipped: Bool { true }
    override package var acceptsFirstResponder: Bool { true }

    override package func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { keyboardDidChange(true) }
        return accepted
    }

    /// ⌘A from the Edit menu: every row of the file in this view.
    override package func selectAll(_ sender: Any?) {
        selectAllRows()
    }

    override package func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        definitionWindowChanged()
    }

    override package func resignFirstResponder() -> Bool {
        let accepted = super.resignFirstResponder()
        if accepted { keyboardDidChange(false) }
        return accepted
    }

    private func setUpViews() {
        scrollView.drawsBackground = true
        scrollView.backgroundColor = Theme.Color.surfaceTerminal.nsColor
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.borderType = .noBorder
        scrollView.documentView = content
        scrollView.contentView.postsBoundsChangedNotifications = true
        scrollView.contentView.postsFrameChangedNotifications = true
        // Selector-based observers are dropped automatically when the view goes away.
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(clipViewDidScroll),
            name: NSView.boundsDidChangeNotification,
            object: scrollView.contentView
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(clipViewDidResize),
            name: NSView.frameDidChangeNotification,
            object: scrollView.contentView
        )
        addSubview(scrollView)
        // Under the scrollers, the knob whole over the header, the map left of it over the code.
        if options.showsStickyHeader {
            scrollView.addSubview(sticky, positioned: .below, relativeTo: scrollView.verticalScroller)
        }
        if options.showsChangeMap {
            scrollView.addSubview(changeMap, positioned: .below, relativeTo: scrollView.verticalScroller)
        }
        content.onMouse = { [weak self] kind, event in self?.handleMouse(kind, event) }
        rollbackButton.isHidden = true
        rollbackButton.onPress = { [weak self] in self?.rollBackHoveredBlock() }
        content.addSubview(rollbackButton)
        content.selectsText = options.lines != .none
        changeMap.onClick = { [weak self] y in self?.centre(onY: y) }
        sticky.onClick = { [weak self] definition in self?.scroll(to: .new(definition.line)) }
    }

    /// The width of the change map at the right edge: 0 in Changes, which shows only the changes, and
    /// without ``Options/showsChangeMap``.
    package var changeMapWidth: CGFloat {
        options.showsChangeMap && mode != .changes ? metrics.changeMapWidth : 0
    }

    override package func layout() {
        super.layout()
        placeScrollAndMap()
        sticky.frame = NSRect(x: 0, y: 0, width: scrollView.frame.width, height: metrics.rowHeight)
        updateContentSize()
        updateStickyHeader()
    }

    /// What lies over the right end of the code: the scroller's strip and, left of it, the change map.
    ///
    /// A view below a line keeps its content clear of it.
    package var rightOverlays: CGFloat {
        ScrollerMetrics.strip + changeMapWidth
    }

    /// Width of a view below a line: the visible part, under the map and the scroller to the edge like the bands.
    package var accessoryWidth: CGFloat {
        scrollView.contentView.bounds.width
    }

    private func placeScrollAndMap() {
        let mapWidth = changeMapWidth
        scrollView.frame = bounds
        changeMap.frame = NSRect(
            x: bounds.width - ScrollerMetrics.strip - mapWidth,
            y: 0,
            width: mapWidth,
            height: bounds.height
        )
        changeMap.isHidden = mapWidth == 0
        let textEnd = mapWidth > 0 ? mapWidth + ScrollerMetrics.strip : 0
        if content.textEndInset != textEnd {
            content.textEndInset = textEnd
            window?.invalidateCursorRects(for: content)
        }
    }

    // MARK: - Folds, changes, scrolling

    /// Opens lines of a fold; lines opened below the strip leave the code under it where it is on screen.
    ///
    /// - Parameters:
    ///   - gap: ``DiffFold/gap`` of the fold.
    ///   - opening: What to open; a step on a side the fold has no lines for goes to the side it has.
    package func expandFold(gap: Int, opening: DiffFoldOpening = .step(.below)) {
        let fold = rows.lazy.compactMap { row -> DiffFold? in
            if case .fold(let fold) = row, fold.gap == gap { fold } else { nil }
        }.first
        guard let fold, fold.canExpand else { return }
        var reveal = revealed[gap] ?? DiffGapReveal()
        var keepsCodeBelow = false
        switch opening {
        case .whole:
            reveal.above += fold.hiddenCount
        case .step(let side):
            switch fold.side(preferring: side) {
            case .above:
                reveal.above += DiffRowBuilder.expansionStep
            case .below:
                reveal.below += DiffRowBuilder.expansionStep
                keepsCodeBelow = true
            }
        }
        revealed[gap] = reveal
        let top = scrollView.contentView.bounds.minY
        let height = content.layout.totalHeight
        reloadRows()
        if keepsCodeBelow { scrollToY(top + content.layout.totalHeight - height) }
    }

    /// Makes a line one of the rows, opening the fold it is folded away in down to it.
    ///
    /// - Parameter line: The line to show.
    /// - Returns: False when the current mode cannot show it: a removed line in Final, or a folded line
    ///   whose text is not known.
    @discardableResult
    package func reveal(_ line: DiffLineID) -> Bool {
        if rowIndexByID[line] != nil { return true }
        guard let document, case .new(let number) = line else { return false }
        let gaps = DiffGaps(document: document)
        let folded = (0...document.diff.hunks.count).first { index in
            let gap = gaps.gap(index)
            return gap.isKnown && (gap.newStart..<gap.newStart + gap.length).contains(number)
        }
        guard let folded else { return false }
        var opened = revealed[folded] ?? DiffGapReveal()
        opened.above = max(opened.above, number - gaps.gap(folded).newStart + 1)
        revealed[folded] = opened
        reloadRows()
        return rowIndexByID[line] != nil
    }

    /// Scrolls to the next change below the top of the view, or the previous one above it.
    ///
    /// - Parameter forward: True for the next change (`]`), false for the previous one (`[`).
    package func goToChange(forward: Bool) {
        if options.lines != .none {
            moveCursorToChange(forward: forward)
            return
        }
        let lead = metrics.rowHeight * 3
        let current = scrollView.contentView.bounds.minY + lead
        let target =
            forward
            ? blockStarts.first { content.layout.top(of: $0) > current + 1 }
            : blockStarts.last { content.layout.top(of: $0) < current - 1 }
        guard let target else { return }
        scrollToY(content.layout.top(of: target) - lead)
    }

    /// Scrolls a line into view near the top.
    ///
    /// - Parameter line: The line to show.
    /// - Returns: False when the line is not among the rows, for example folded away.
    @discardableResult
    package func scroll(to line: DiffLineID) -> Bool {
        guard let index = rowIndexByID[line] else { return false }
        scrollToY(content.layout.top(of: index) - (options.showsStickyHeader ? metrics.rowHeight : 0))
        return true
    }

    // MARK: - Syntax colours

    /// Waits until the colours of the current document are ready.
    package func syntaxColorsReady() async {
        await colouring?.value
    }

    /// Shows colours highlighted for document `generation`; colours of an earlier document are ignored.
    ///
    /// - Parameters:
    ///   - colors: Colours from ``DiffSyntaxColors/make(for:)``.
    ///   - generation: ``documentGeneration`` when highlighting started.
    package func applySyntaxColors(_ colors: DiffSyntaxColors, generation: Int) {
        guard generation == documentGeneration else { return }
        syntaxColors = colors
        content.syntaxColors = colors
        sticky.syntaxColors = colors
        content.invalidateLines()
        sticky.invalidate()
    }

    /// Highlights the new document off the main actor; rows draw plain until the colours arrive, or with the
    /// colours of the same file read before when `keepingCurrent`.
    private func startColouring(keepingCurrent: Bool) {
        documentGeneration += 1
        colouring?.cancel()
        colouring = nil
        // Tokens are clamped to each line when drawn, so stale ones on a changed line are harmless.
        if !keepingCurrent { applySyntaxColors(.none, generation: documentGeneration) }
        guard let document else { return }
        let generation = documentGeneration
        colouring = Task { [weak self] in
            let colors = await DiffSyntaxColors.make(for: document)
            // Re-checked inside: another document may have been set while highlighting.
            self?.applySyntaxColors(colors, generation: generation)
        }
    }

    // MARK: - Accessories

    /// Shows `view` below a line, full width, scrolling with the rows; `nil` removes it.
    ///
    /// The view keeps its frame height; call ``accessoryLayoutDidChange()`` after changing it.
    /// A view whose line is not on screen in the current mode is hidden.
    ///
    /// - Parameters:
    ///   - view: A note, a note editor or any other view; `nil` removes the current one.
    ///   - line: The line the view belongs to.
    package func setAccessory(_ view: NSView?, below line: DiffLineID) {
        accessories[line]?.removeFromSuperview()
        accessories[line] = view
        if let view {
            content.addSubview(view)
        }
        relayout()
    }

    /// Re-measures the views below lines after their heights changed.
    package func accessoryLayoutDidChange() {
        relayout()
    }

    // MARK: - Find

    /// The text find searches: the rows on screen, top to bottom.
    ///
    /// Folded lines are not on screen and not searched; Changes has the removed lines too, Whole file every line with
    /// the removed ones, Final the new text only. Views below lines (notes) are not rows.
    package var findText: DiffFindText {
        if let cachedFindText { return cachedFindText }
        let text = DiffFindText(rows.compactMap(\.line))
        cachedFindText = text
        return text
    }

    /// Returns the hits of `query` in the rows on screen, top to bottom.
    ///
    /// - Parameter query: What to find, with the editor's options.
    /// - Returns: Hits with UTF-16 ranges in their lines; none for a broken or too slow expression.
    package func matches(of query: TextQuery) -> [DiffTextMatch] {
        let text = findText
        return text.matches(query.matches(in: text.text))
    }

    /// Highlights search hits and scrolls to the current one, sideways too when its line is cut off.
    ///
    /// - Parameters:
    ///   - matches: Hits, usually from ``matches(of:)``.
    ///   - current: Index of the hit shown as current, `nil` for none.
    ///   - reveals: False to leave the scroll as it is, as when the same rows are searched again.
    package func showFindMatches(_ matches: [DiffTextMatch], current: Int?, reveals: Bool = true) {
        findMatches = matches
        currentFindMatch = current
        applyFindHighlights()
        guard reveals, let current, matches.indices.contains(current),
            let index = rowIndexByID[matches[current].line]
        else { return }
        let top = content.layout.top(of: index)
        let visible = scrollView.contentView.bounds
        if top < visible.minY + metrics.rowHeight || top + metrics.rowHeight > visible.maxY {
            centre(onY: top)
        }
        guard let span = content.codeSpan(row: index, range: matches[current].range) else { return }
        let x = content.columns.scrollX(
            revealing: span,
            from: visible.minX,
            visibleWidth: visible.width,
            margin: metrics.revealMargin
        )
        if x != visible.minX { scrollToX(x) }
    }

    private func applyFindHighlights() {
        var highlights: [DiffLineID: [LineHighlight]] = [:]
        for (index, match) in findMatches.enumerated() {
            let style: LineHighlight.Style = index == currentFindMatch ? .currentSearchMatch : .searchMatch
            highlights[match.line, default: []].append(LineHighlight(range: match.range, style: style))
        }
        content.findHighlights = highlights
        content.invalidateLines()
    }

    // MARK: - Keyboard and mouse

    override package func keyDown(with event: NSEvent) {
        if options.lines != .none {
            if !handleLineKey(event) { super.keyDown(with: event) }
            return
        }
        let modifiers = event.modifierFlags.intersection([.command, .control, .option])
        guard modifiers.isEmpty else {
            super.keyDown(with: event)
            return
        }
        if !handleMovementKey(event), !handleCommandKey(event) {
            super.keyDown(with: event)
        }
    }

    /// Runs a key of the diff's own (a, v, ], [, Return) pressed while a view beside it has the keyboard.
    ///
    /// - Returns: False for any other key, arrows and paging among them: those stay with the view that has the keyboard.
    package func performCommandKey(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.isDisjoint(with: [.command, .control, .option]) else { return false }
        return handleCommandKey(event)
    }

    private func handleMovementKey(_ event: NSEvent) -> Bool {
        let clip = scrollView.contentView.bounds
        let page = clip.height - metrics.rowHeight
        let target: CGFloat? =
            switch event.specialKey {
            case .upArrow: clip.minY - metrics.rowHeight
            case .downArrow: clip.minY + metrics.rowHeight
            case .pageUp: clip.minY - page
            case .pageDown: clip.minY + page
            case .home: 0
            case .end: content.frame.height
            default: event.charactersIgnoringModifiers == " " ? clip.minY + page : nil
            }
        guard let target else { return false }
        scrollToY(target)
        return true
    }

    func handleCommandKey(_ event: NSEvent) -> Bool {
        if options.lines == .none, event.specialKey == .carriageReturn || event.specialKey == .enter {
            expandFirstVisibleFold(side: event.modifierFlags.contains(.shift) ? .above : .below)
            return true
        }
        switch event.shortcutCharacters {
        case "w": switchMode(to: .wholeFile)
        case "c": switchMode(to: .changes)
        case "f": switchMode(to: mode == .final ? .changes : .final)
        case "a": switchMode(to: mode == .changes ? .wholeFile : .changes)
        case "]": goToChange(forward: true)
        case "[": goToChange(forward: false)
        default: return false
        }
        return true
    }

    func switchMode(to newMode: DiffMode) {
        mode = newMode
        delegate?.diffView(self, didChangeModeTo: newMode)
    }

    private func expandFirstVisibleFold(side: DiffFoldSide) {
        let visible = scrollView.contentView.bounds
        for index in content.layout.rows(from: visible.minY, to: visible.maxY) {
            if case .fold(let fold) = rows[index], fold.canExpand {
                expandFold(gap: fold.gap, opening: .step(side))
                return
            }
        }
    }

    func handleClick(_ hit: DiffContentView.Hit?) {
        window?.makeFirstResponder(self)
        switch hit {
        case .fold(let fold, let opening): expandFold(gap: fold.gap, opening: opening)
        case .lineNumber(let line): delegate?.diffView(self, didClickLineNumberOf: line)
        case nil: break
        }
    }

    // MARK: - Rows and layout

    private static func scopes(of document: DiffDocument?) -> DiffScopes {
        guard let document else { return DiffScopes(lines: []) }
        if let lines = document.newFileLines {
            return DiffScopes(lines: lines.enumerated().map { (number: $0.offset + 1, text: $0.element) })
        }
        let known = document.diff.hunks.flatMap(\.lines).compactMap { line in
            line.newNumber.map { (number: $0, text: line.text) }
        }
        return DiffScopes(lines: known)
    }

    func reloadRows() {
        rows = document.map { DiffRowBuilder.rows(for: $0, mode: mode, revealed: revealed) } ?? []
        cachedFindText = nil
        rowIndexByID = [:]
        anchors = []
        anchors.reserveCapacity(rows.count)
        stops = rows.map { row in
            switch row {
            case .line: .line
            case .fold: .fold
            case .hunkHeader: .pass
            }
        }
        maxColumns = 0
        var maxNumber = 1
        var lastNew = 0
        for (index, row) in rows.enumerated() {
            switch row {
            case .line(let line):
                rowIndexByID[line.id] = index
                maxNumber = max(maxNumber, line.oldNumber ?? 0, line.newNumber ?? 0)
                var columns = DiffColumns.columns(of: line.text)
                // The note after the line scrolls with the code, so it counts towards the longest line.
                if line.endsWithoutLineBreak {
                    columns += Int((content.lineBreakNoteWidth / metrics.advance).rounded(.up))
                }
                maxColumns = max(maxColumns, columns)
                if let number = line.newNumber {
                    lastNew = number
                    anchors.append((number, line.text))
                } else {
                    anchors.append((line.oldNumber.flatMap { cutAnchors[$0] } ?? lastNew + 1, line.text))
                }
            case .fold, .hunkHeader:
                anchors.append(lastNew > 0 ? (lastNew + 1, "") : nil)
            }
        }
        blockStarts = DiffRowBuilder.blockStarts(rows)
        let columns = DiffColumns(
            metrics: metrics,
            mode: mode,
            maxNumber: maxNumber,
            hasOldNumbers: document?.hasOldNumbers ?? true,
            hasNewNumbers: document?.hasNewNumbers ?? true
        )
        content.rows = rows
        content.mode = mode
        content.columns = columns
        content.placeholder = placeholder()
        sticky.columns = columns
        sticky.invalidate()
        content.invalidateLines()
        relayout()
        showPicks()
        updateRollbackHover()
        showDefinitionLink()
        delegate?.diffViewDidReloadRows(self)
    }

    private func placeholder() -> String {
        guard let document, rows.isEmpty else { return "" }
        if let unreadable = document.diff.unreadable {
            guard options.namesUnreadable else { return "Binary file" }
            let name = (document.diff.change.path as NSString).lastPathComponent
            return unreadable.sentence(name: name, use: "show")
        }
        if mode == .final, document.diff.change.kind == .deleted {
            return "The file is deleted"
        }
        // Final shows the file as it is: all of its lines removed leave nothing to show, not no change.
        if mode == .final, document.newFileLines?.isEmpty == true {
            return "The file is empty"
        }
        // Git lists an untracked folder with its own repository as one entry with a trailing slash.
        if document.diff.change.kind == .untracked, document.diff.change.path.hasSuffix("/") {
            return "Folder with its own git repository"
        }
        return "No changes in the text"
    }

    private func relayout() {
        let rowHeight = metrics.rowHeight
        let heights = accessories.mapValues { $0.frame.height }
        let layout = DiffLayout(
            rows: rows,
            rowHeight: rowHeight,
            foldHeight: metrics.foldHeight,
            topPadding: metrics.topPadding,
            bottomPadding: metrics.bottomPadding
        ) { heights[$0] ?? 0 }
        content.layout = layout
        changeMap.spans = DiffChangeSpan.spans(rows: rows, layout: layout)
        updateContentSize()
        content.redrawAll()
        window?.invalidateCursorRects(for: content)
        updateStickyHeader()
    }

    private func updateContentSize() {
        let clip = scrollView.contentView.bounds.size
        // The bands run under the map and the scroller to the edge; the end of a line scrolls clear of them.
        let room = clip.width - rightOverlays
        let natural = content.columns.documentWidth(longestLine: maxColumns, metrics: metrics, visibleWidth: room)
        let width = natural > room ? natural + rightOverlays : clip.width
        let height = max(clip.height, content.layout.totalHeight)
        if content.frame.size != NSSize(width: width, height: height) {
            content.setFrameSize(NSSize(width: width, height: height))
        }
        changeMap.documentHeight = content.layout.totalHeight
        placeAccessories()
    }

    /// Puts the views below lines under their lines, across the visible part: like the gutter, they
    /// stay in view while a long line scrolls the code sideways.
    private func placeAccessories() {
        let visibleWidth = accessoryWidth
        for (id, view) in accessories {
            guard let index = rowIndexByID[id] else {
                view.isHidden = true
                continue
            }
            view.isHidden = false
            view.frame = NSRect(
                x: content.gutterX,
                y: content.layout.top(of: index) + metrics.rowHeight,
                width: visibleWidth,
                height: view.frame.height
            )
        }
    }

    // The clip view may change after the document was sized for it.
    @objc private func clipViewDidResize(_ notification: Notification) {
        updateContentSize()
    }

    @objc private func clipViewDidScroll(_ notification: Notification) {
        placeAccessories()
        updateStickyHeader()
        window?.invalidateCursorRects(for: content)
        updateRollbackHover()
    }

    private func updateStickyHeader() {
        guard options.showsStickyHeader else { return }
        let visible = scrollView.contentView.bounds
        sticky.scrollX = visible.minX
        guard visible.minY > metrics.topPadding,
            let index = content.layout.row(at: visible.minY + metrics.rowHeight),
            let anchor = anchors[index],
            let definition = scopes.enclosing(line: anchor.number, text: anchor.text)
        else {
            sticky.definition = nil
            return
        }
        // A definition still on screen needs no copy above it.
        if let row = rowIndexByID[.new(definition.line)], content.layout.top(of: row) >= visible.minY {
            sticky.definition = nil
            return
        }
        sticky.definition = definition
    }

    func scrollToY(_ y: CGFloat) {
        let clip = scrollView.contentView
        let maxY = max(0, content.frame.height - clip.bounds.height)
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: min(max(0, y), maxY)))
        scrollView.reflectScrolledClipView(clip)
    }

    private func scrollToX(_ x: CGFloat) {
        let clip = scrollView.contentView
        let maxX = max(0, content.frame.width - clip.bounds.width)
        clip.scroll(to: NSPoint(x: min(max(0, x), maxX), y: clip.bounds.minY))
        scrollView.reflectScrolledClipView(clip)
    }

    private func centre(onY y: CGFloat) {
        scrollToY(y - scrollView.contentView.bounds.height / 2)
    }

    // MARK: - Keeping the place across modes

    private struct TopLine {
        var id: DiffLineID
        var newNumber: Int?
        var offset: CGFloat
    }

    private func topLine() -> TopLine? {
        let top = scrollView.contentView.bounds.minY
        let range = content.layout.rows(from: top, to: top + scrollView.contentView.bounds.height)
        guard let index = range.first(where: { rows[$0].line != nil }), let line = rows[index].line else { return nil }
        return TopLine(
            id: line.id,
            newNumber: line.newNumber ?? anchors[index]?.number,
            offset: content.layout.top(of: index) - top
        )
    }

    private func restoreTopLine(_ top: TopLine?) {
        guard let top else { return scrollToY(0) }
        let index =
            rowIndexByID[top.id]
            ?? top.newNumber.flatMap { number in rows.firstIndex { ($0.line?.newNumber ?? 0) >= number } }
        guard let index else { return }
        scrollToY(content.layout.top(of: index) - top.offset)
    }
}
