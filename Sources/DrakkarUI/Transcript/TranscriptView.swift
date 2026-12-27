import AppKit
import DrakkarModel

/// Receives what the reader changed in a ``TranscriptView``.
package protocol TranscriptViewDelegate: AnyObject {
    /// The prompt at the top of the view changed, by scrolling or by a jump.
    func transcriptView(_ view: TranscriptView, didChangeCurrentPrompt index: Int?)
    /// A block was folded or unfolded, so ``TranscriptView/isAllExpanded`` may have changed.
    func transcriptViewDidChangeFolding(_ view: TranscriptView)
    /// The matches of the search arrived, found off the main actor.
    func transcriptViewDidUpdateMatches(_ view: TranscriptView)
}

/// A read-only session transcript drawn as the agent's terminal prints it.
///
/// Prompts are cards with `>`, long ones folded; answers are markdown. The calls between them fold into one line
/// that opens to a row a call, a row to the command and its output; an edit is a row that opens to its diff.
/// Rows are laid out per block and drawn only when visible, so long sessions stay smooth.
/// Keys are left to the screen that hosts the view: it calls the methods below.
package final class TranscriptView: NSView {
    package weak var delegate: TranscriptViewDelegate?

    /// Where copies go; tests give a private one so they leave the user's clipboard alone.
    package var pasteboard = NSPasteboard.general

    private let style = TranscriptStyle()
    private let document: TranscriptDocument
    private let scrollView = ChromeScrollView()
    private let canvas: TranscriptCanvas
    private var lastWidth: CGFloat = 0
    /// Set by a jump to a prompt; holds until the reader scrolls, so a short last prompt that
    /// cannot reach the top still counts as current.
    private var pinnedPrompt: Int?
    private var isScrollingByCode = false
    private var reportedPrompt: Int?
    private var findTask: Task<Void, Never>?
    /// The text searched for; its matches may still be on their way.
    private var searchedQuery = ""

    /// Creates an empty transcript.
    ///
    /// - Parameters:
    ///   - projectRoot: Paths inside it are shown relative to it, as the agent shows them.
    ///   - home: The home folder of the machine the agent ran on: paths inside it are shown with `~`.
    package init(projectRoot: URL? = nil, home: URL? = nil) {
        self.projectRoot = projectRoot
        let builder = TranscriptBlockBuilder(
            root: projectRoot.map(PathKey.standard),
            home: home.map(PathKey.plain)
        )
        document = TranscriptDocument(builder: builder)
        canvas = TranscriptCanvas(document: document, style: style)
        super.init(frame: .zero)
        scrollView.drawsBackground = true
        scrollView.backgroundColor = Theme.Color.surfaceTerminal.nsColor
        scrollView.hasVerticalScroller = true
        scrollView.documentView = canvas
        scrollView.contentView.postsBoundsChangedNotifications = true
        addSubview(scrollView)
        canvas.onToggle = { [weak self] block in self?.toggle(block: block) }
        canvas.onPress = { [weak self] in
            guard let self, window?.firstResponder !== self else { return }
            window?.makeFirstResponder(self)
        }
        canvas.onSelectionMenu = { [weak self] point in self?.showSelectionMenu(at: point) }
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(didScroll),
            name: NSView.boundsDidChangeNotification,
            object: scrollView.contentView
        )
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Paths inside it are shown relative to it, as the agent shows them.
    package var projectRoot: URL? {
        didSet {
            guard projectRoot != oldValue else { return }
            document.builder.root = projectRoot.map(PathKey.standard)
            canvas.invalidateAllRows()
            resizeCanvas()
            // Rebuilt lines drop their matches.
            if !searchedQuery.isEmpty { search(searchedQuery) }
        }
    }

    // MARK: - Items

    /// Shows `items`; call again with the whole new list as a live session grows.
    ///
    /// Blocks before the first changed item keep their layout and folds. A reader at the end of
    /// the transcript stays at the end; anyone else stays where they were.
    package func setItems(_ items: [TranscriptItem]) {
        let followsEnd = isAtEnd
        let anchor = scrollAnchor()
        guard let first = document.update(items) else { return }
        canvas.invalidateRows(from: first)
        clampCurrentMatch()
        resizeCanvas()
        if followsEnd, first > 0 {
            scrollToEnd()
        } else {
            restore(anchor)
        }
        updateCurrentPrompt()
        // The new lines may hold matches too; searching before the delegate hears of them keeps
        // it from counting the matches the new lines dropped.
        if !searchedQuery.isEmpty { search(searchedQuery) }
        delegate?.transcriptViewDidChangeFolding(self)
    }

    // MARK: - Prompts

    /// Number of prompts in the transcript.
    package var promptCount: Int { document.prompts.count }

    /// The prompt at the top of the view: the last one that starts above it, or the one jumped to.
    package private(set) var currentPrompt: Int?

    /// Scrolls so that prompt `index` is at the top of the view.
    package func scrollToPrompt(_ index: Int) {
        guard document.prompts.indices.contains(index) else { return }
        let block = document.prompts[index]
        let card = document.blocks[block].layout.card?.lowerBound ?? 0
        scroll(to: document.tops[block] + card)
        pinnedPrompt = index
        updateCurrentPrompt()
    }

    /// Scrolls to the first line.
    package func scrollToTop() {
        scroll(to: 0)
    }

    /// Scrolls to the last line.
    package func scrollToEnd() {
        scroll(to: .greatestFiniteMagnitude)
    }

    // MARK: - Folding

    /// True when every line that folds something is unfolded.
    package var isAllExpanded: Bool { document.isAllExpanded }

    /// Unfolds or folds every block, keeping the line at the top of the view in place.
    package func setAllExpanded(_ expanded: Bool) {
        let anchor = scrollAnchor()
        document.setAllExpanded(expanded)
        canvas.invalidateAllRows()
        resizeCanvas()
        restore(anchor)
        delegate?.transcriptViewDidChangeFolding(self)
    }

    /// Unfolds everything when something is folded, folds everything otherwise.
    package func toggleAllExpanded() {
        setAllExpanded(!isAllExpanded)
    }

    private func toggle(block: Int) {
        document.setExpanded(!document.blocks[block].isExpanded, block: block)
        canvas.invalidateRows(from: block)
        resizeCanvas()
        delegate?.transcriptViewDidChangeFolding(self)
    }

    // MARK: - Search

    /// Highlights every case-insensitive occurrence of `query`; an empty query clears the search.
    ///
    /// The matches are found off the main actor, a newer query cancelling an older one; the
    /// delegate hears when they arrive. The current match becomes the first one at or below the
    /// top of the view, without scrolling.
    package func search(_ query: String) {
        searchedQuery = query
        isSearching = !query.isEmpty
        findTask?.cancel()
        let lines = query.isEmpty ? [] : document.searchLines
        let generation = document.linesGeneration
        findTask = Task { [weak self] in
            let found = await TranscriptDocument.find(query, in: lines)
            // Re-check after await: a newer query or new lines may have come meanwhile.
            guard let self, !Task.isCancelled else { return }
            self.showMatches(found, for: query, generation: generation)
        }
    }

    private func showMatches(_ found: [TranscriptDocument.Match], for query: String, generation: Int) {
        document.setMatches(found, for: query, generation: generation)
        isSearching = false
        let topBlock = document.block(at: scrollView.contentView.bounds.minY) ?? 0
        let matches = document.matches
        canvas.currentMatch = matches.isEmpty ? nil : matches.firstIndex { $0.block >= topBlock } ?? 0
        canvas.needsDisplay = true
        delegate?.transcriptViewDidUpdateMatches(self)
    }

    /// Number of matches of the current search.
    package var matchCount: Int { document.matches.count }

    /// True from ``search(_:)`` until its matches arrive, including the search new items start.
    package private(set) var isSearching = false

    /// Index of the current match, drawn solid; `nil` without matches.
    package var currentMatch: Int? { canvas.currentMatch }

    /// Matches in each prompt, for the badges of the prompts column.
    package var matchesPerPrompt: [Int] { document.matchesPerPrompt }

    /// The prompt that holds match `index`.
    package func prompt(ofMatch index: Int) -> Int? {
        guard document.matches.indices.contains(index) else { return nil }
        return document.prompt(containing: document.matches[index].block)
    }

    /// Makes match `index` current, unfolds its block if it is folded away, and scrolls to it.
    package func showMatch(_ index: Int) {
        guard document.matches.indices.contains(index) else { return }
        let match = document.matches[index]
        let anchor = scrollAnchor()
        if let first = document.reveal(match) {
            canvas.invalidateRows(from: first)
            resizeCanvas()
            restore(anchor)
            delegate?.transcriptViewDidChangeFolding(self)
        }
        canvas.currentMatch = index
        revealSideways(match)
        guard let y = document.y(of: match) else { return }
        let visible = scrollView.contentView.bounds
        let geometry = document.geometry
        let rowTop = y + (geometry?.paddingTop ?? 0)
        let rowBottom = rowTop + style.lineHeight
        if rowTop < visible.minY || rowBottom > visible.maxY {
            // A third from the top leaves the lines before the match in view.
            scroll(to: rowTop - (geometry?.paddingTop ?? 0) - visible.height / 3)
            pinnedPrompt = nil
            updateCurrentPrompt()
        }
    }

    /// Scrolls the table, code block or edit that holds `match` sideways when the match is out of its view,
    /// bringing it out right of an edit's line numbers and sign, which stay put.
    private func revealSideways(_ match: TranscriptDocument.Match) {
        guard let (strip, offset) = document.offset(revealing: match) else { return }
        document.setOffset(offset, of: strip, block: match.block)
        canvas.needsDisplay = true
    }

    /// Scrolls every table, code block and edit wider than the view sideways to `x`, as far as each goes.
    package func scrollStripsSideways(to x: CGFloat) {
        document.setAllOffsets(x)
        canvas.needsDisplay = true
    }

    /// Moves to the next match, wrapping to the first.
    package func showNextMatch() {
        let count = matchCount
        guard count > 0 else { return }
        showMatch(((currentMatch ?? -1) + 1) % count)
    }

    /// Moves to the previous match, wrapping to the last.
    package func showPreviousMatch() {
        let count = matchCount
        guard count > 0 else { return }
        showMatch(((currentMatch ?? 0) - 1 + count) % count)
    }

    private func clampCurrentMatch() {
        let count = document.matches.count
        if count == 0 {
            canvas.currentMatch = nil
        } else if let current = canvas.currentMatch, current >= count {
            canvas.currentMatch = count - 1
        }
    }

    /// Where match `index` is drawn, in the view's coordinates; `nil` when it is folded away.
    package func rect(ofMatch index: Int) -> NSRect? {
        guard document.matches.indices.contains(index) else { return nil }
        return rect(of: document.matches[index])
    }

    package func rect(ofFirst text: String) -> NSRect? {
        for line in document.searchLines {
            let found = (line.text as NSString).range(of: text)
            guard let range = Range(found) else { continue }
            return rect(of: TranscriptDocument.Match(block: line.block, line: line.line, range: range))
        }
        return nil
    }

    private func rect(of match: TranscriptDocument.Match) -> NSRect? {
        guard let geometry = document.geometry else { return nil }
        let block = document.blocks[match.block]
        let line = block.content.lines[match.line]
        guard let rowIndex = block.layout.rowIndex(line: match.line, offset: match.range.lowerBound),
            let y = document.y(of: match)
        else { return nil }
        let row = block.layout.rows[rowIndex]
        var x = geometry.textX(of: line, row: row, inCard: block.layout.card != nil)
        if let (strip, span) = document.span(of: match) {
            x = strip.x + span.lowerBound - document.offset(of: strip, block: match.block)
            let rect = NSRect(
                x: x,
                y: geometry.paddingTop + y,
                width: span.upperBound - span.lowerBound,
                height: style.lineHeight
            )
            return convert(rect, from: canvas)
        }
        let before = TranscriptWrap.width(line.text.slice(utf16: row.range.lowerBound..<match.range.lowerBound))
        let width = TranscriptWrap.width(line.text.slice(utf16: match.range.clamped(to: row.range)))
        let rect = NSRect(
            x: x + CGFloat(before) * geometry.charWidth,
            y: geometry.paddingTop + y,
            width: CGFloat(width) * geometry.charWidth,
            height: style.lineHeight
        )
        return convert(rect, from: canvas)
    }

    // MARK: - Selection

    /// The selected text as a copy puts it out; empty without a selection.
    package var selectedText: String { document.selectedText }

    /// Copies the selected text (⌘C, Edit › Copy, the selection's menu).
    @objc package func copy(_ sender: Any?) {
        let text = selectedText
        guard !text.isEmpty else { return }
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    /// Selects the whole transcript (⌘A, Edit › Select All).
    override package func selectAll(_ sender: Any?) {
        canvas.setSelection(document.wholeSelection)
    }

    /// Drops the selection.
    package func clearSelection() {
        canvas.setSelection(nil)
    }

    private func showSelectionMenu(at windowPoint: NSPoint) {
        guard let window else { return }
        let copy = MenuItem("Copy", key: "⌘C") { [weak self] in self?.copy(nil) }
        PopupMenu([.item(copy)], width: Metrics.rowMenuWidth).show(in: window, anchor: nil, placement: .at(windowPoint))
    }

    /// Takes focus so the hosting screen can route its keys here.
    override package var acceptsFirstResponder: Bool { true }

    /// Esc drops the selection first; without one it goes on to the screen that hosts the view.
    override package func keyDown(with event: NSEvent) {
        if event.keyCode == SessionKey.escape, document.selection != nil {
            clearSelection()
            return
        }
        super.keyDown(with: event)
    }

    // MARK: - Layout

    override package func layout() {
        super.layout()
        scrollView.frame = bounds
        let width = scrollView.contentSize.width
        guard width != lastWidth else { return }
        lastWidth = width
        let anchor = scrollAnchor()
        document.geometry = style.geometry(width: width)
        canvas.invalidateAllRows()
        resizeCanvas()
        restore(anchor)
    }

    private func resizeCanvas() {
        guard let geometry = document.geometry else { return }
        let height = geometry.paddingTop + document.contentHeight + geometry.paddingBottom
        let size = NSSize(width: geometry.width, height: max(height, scrollView.contentSize.height))
        if canvas.frame.size != size {
            canvas.setFrameSize(size)
        }
    }

    // MARK: - Scrolling

    /// A block and how far into it the top of the view is, as a fraction of its height.
    private struct ScrollAnchor {
        var block: Int
        var fraction: CGFloat
    }

    private func scrollAnchor() -> ScrollAnchor? {
        guard let geometry = document.geometry else { return nil }
        let top = scrollView.contentView.bounds.minY - geometry.paddingTop
        guard top > 0, let block = document.block(at: top) else { return nil }
        let height = document.blocks[block].layout.height
        let fraction = height > 0 ? (top - document.tops[block]) / height : 0
        return ScrollAnchor(block: block, fraction: min(1, fraction))
    }

    private func restore(_ anchor: ScrollAnchor?) {
        guard let anchor, let geometry = document.geometry, anchor.block < document.blocks.count else { return }
        let height = document.blocks[anchor.block].layout.height
        scroll(to: geometry.paddingTop + document.tops[anchor.block] + anchor.fraction * height, keepsPin: true)
    }

    private var isAtEnd: Bool {
        let visible = scrollView.contentView.bounds
        return visible.maxY >= canvas.frame.height - 1
    }

    private func scroll(to y: CGFloat, keepsPin: Bool = false) {
        let limit = max(0, canvas.frame.height - scrollView.contentView.bounds.height)
        let clamped = min(max(0, y), limit)
        isScrollingByCode = true
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: clamped))
        scrollView.reflectScrolledClipView(scrollView.contentView)
        isScrollingByCode = false
        if !keepsPin {
            pinnedPrompt = nil
        }
        updateCurrentPrompt()
    }

    @objc private func didScroll() {
        if !isScrollingByCode {
            pinnedPrompt = nil
        }
        updateCurrentPrompt()
    }

    private func updateCurrentPrompt() {
        var prompt = pinnedPrompt
        if prompt == nil, let geometry = document.geometry {
            // A card whose top reached the first row of the view is current.
            let y = scrollView.contentView.bounds.minY + style.lineHeight
            prompt = document.block(at: y - geometry.paddingTop).flatMap(document.prompt(containing:))
        }
        if let prompt, !document.prompts.indices.contains(prompt) {
            pinnedPrompt = nil
            return updateCurrentPrompt()
        }
        currentPrompt = prompt
        canvas.currentPromptBlock = prompt.map { document.prompts[$0] }
        if prompt != reportedPrompt {
            reportedPrompt = prompt
            delegate?.transcriptView(self, didChangeCurrentPrompt: prompt)
        }
    }
}

extension TranscriptView: NSMenuItemValidation {
    package func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(copy(_:)): document.selection != nil
        case #selector(selectAll(_:)): !document.blocks.isEmpty
        default: true
        }
    }
}
