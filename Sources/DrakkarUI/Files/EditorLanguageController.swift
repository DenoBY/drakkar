import AppKit
import DrakkarCore
import DrakkarState

/// Language features of one editor: the completion list, signature help, go to definition and
/// snippet placeholders.
final class EditorLanguageController {
    private weak var pane: EditorPane?
    private let popup = CompletionPopup()
    private let hint = SignatureHintView()
    private var items: [CompletionItem] = []
    private var ranked: [RankedCompletion] = []
    private var selected = 0
    /// The caret line and column when the list was asked for, and where its word starts.
    private var asked: CaretLine?
    private var askedLine = 0
    private var wordStart = 0
    private var requestTask: Task<Void, Never>?
    private var signatureTask: Task<Void, Never>?
    /// The `(` of the argument list the signature hint belongs to, while it is asked for or shown.
    private var hintParen: Int?
    private var placeholders: [NSRange] = []
    private var ranker = CompletionRanker()
    private lazy var rowResolver = CompletionRowResolver(
        ask: { [weak self] item in
            guard let store = self?.store, let document = self?.document else { return item }
            return await store.languages.resolve(item, for: document)
        },
        onAnswer: { [weak self] row, item in self?.showAnswer(row: row, item: item) }
    )
    /// Set while the controller edits the text itself, so its own edits do not ask again.
    private var applying = false
    /// The ⌘-hover link and ⌘-click.
    let definitionLink: DefinitionLinkController

    init(pane: EditorPane) {
        self.pane = pane
        definitionLink = DefinitionLinkController(pane: pane)
        popup.onPick = { [weak self] index in
            self?.selected = index
            self?.accept()
        }
        popup.onHover = { [weak self] index in
            guard let self, index != self.selected else { return }
            self.selected = index
            self.showList()
        }
    }

    private var store: FilesStore? { pane?.store }
    private var document: EditorDocument? { pane?.document }

    // MARK: - Popups

    /// Closes the completion list and signature hint; true when one was open.
    @discardableResult
    func closePopups() -> Bool {
        let wasOpen = popup.superview != nil || hint.superview != nil
        closeCompletion()
        closeHint()
        return wasOpen
    }

    /// Closes the signature hint and drops its pending request.
    func closeHint() {
        signatureTask?.cancel()
        hint.removeFromSuperview()
        hintParen = nil
    }

    private func closeCompletion() {
        requestTask?.cancel()
        rowResolver.reset()
        popup.removeFromSuperview()
        items = []
        ranked = []
        asked = nil
    }

    private var isCompletionOpen: Bool { popup.superview != nil }

    // MARK: - Keys

    func handle(_ key: CodeTextView.CompletionKey) -> Bool {
        guard isCompletionOpen, !ranked.isEmpty else {
            if key == .cancel, hint.superview != nil {
                closeHint()
                return true
            }
            return false
        }
        switch key {
        case .up:
            selected = (selected - 1 + ranked.count) % ranked.count
            showList()
        case .down:
            selected = (selected + 1) % ranked.count
            showList()
        case .accept, .tab:
            accept()
        case .cancel:
            closeCompletion()
        }
        return true
    }

    func requestCompletion() {
        request(trigger: .invoked, character: nil)
    }

    func nextPlaceholder() -> Bool {
        guard let pane, !placeholders.isEmpty else { return false }
        let next = placeholders.removeFirst()
        pane.codeView.setSelectedRange(next)
        return true
    }

    // MARK: - Typing

    func textChanged() {
        definitionLink.textChanged()
        guard !applying, let pane, let store, let document,
            let features = store.languages.languageFeatures(of: document)
        else { return }
        let caret = pane.codeView.selectedRange().location
        let text = pane.codeView.string as NSString
        guard caret > 0, caret <= text.length else {
            closeCompletion()
            return
        }
        let typed = text.substring(with: NSRange(location: caret - 1, length: 1))
        placeholders = placeholders.filter { NSMaxRange($0) <= text.length }
        if features.hasSignatureHelp {
            if features.signatureTriggers.contains(typed) {
                requestSignature(character: typed, retrigger: hint.superview != nil)
            } else if !isCaretInHintScope() {
                closeHint()
            } else if hint.superview != nil, features.signatureRetriggers.contains(typed) {
                requestSignature(character: typed, retrigger: true)
            }
        }
        guard features.hasCompletion else { return }
        if features.completionTriggers.contains(typed) {
            request(trigger: .triggerCharacter, character: typed)
        } else if Self.isWordCharacter(typed) {
            if isCompletionOpen, pane.caret.line == askedLine {
                refilter()
            } else {
                request(trigger: .invoked, character: nil)
            }
        } else {
            closeCompletion()
        }
    }

    func selectionChanged() {
        if hintParen != nil, !isCaretInHintScope() { closeHint() }
        guard isCompletionOpen else { return }
        if !isCaretInWord(line: askedLine, start: wordStart) { closeCompletion() }
    }

    private func isCaretInWord(line: Int, start: Int) -> Bool {
        guard let caret = pane?.caret else { return false }
        return caret.line == line && caret.column >= start
    }

    private static func isWordCharacter(_ text: String) -> Bool {
        text.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) || $0 == "_" || $0 == "$" }
    }

    // MARK: - Completion

    private func request(trigger: CompletionTriggerKind, character: String?) {
        guard let pane, let store, let document else { return }
        requestTask?.cancel()
        let position = pane.caret
        let line = currentLine()
        requestTask = Task { [weak self] in
            // A short pause: fast typing asks once for the word, not per letter.
            if trigger == .invoked, character == nil { try? await Task.sleep(for: .milliseconds(60)) }
            guard !Task.isCancelled else { return }
            let list = await store.languages.completions(
                for: document,
                at: position,
                trigger: trigger,
                character: character
            )
            guard !Task.isCancelled, let self, let list, let pane = self.pane else { return }
            // Re-check after await: the caret may have left the line.
            guard pane.caret.line == position.line else { return }
            self.rowResolver.reset()
            self.items = list.items
            self.asked = line
            self.askedLine = position.line
            let encoding = store.languages.languageFeatures(of: document)?.encoding ?? .utf16
            self.wordStart =
                list.items.first?.startColumn(in: line.text, caret: line.caret, encoding: encoding)
                ?? BufferWords.wordStart(in: line.text, caret: line.caret)
            self.ranker.fileWords = Set(
                BufferWords.collect(lines: pane.codeView.string.components(separatedBy: "\n"), caretLine: position.line)
            )
            self.selected = 0
            self.refilter()
        }
    }

    private func currentLine() -> CaretLine {
        guard let pane else { return CaretLine(text: "", caret: 0) }
        let text = pane.codeView.string as NSString
        let caret = pane.codeView.selectedRange().location
        let range = text.lineRange(for: NSRange(location: min(caret, text.length), length: 0))
        var line = text.substring(with: range)
        if line.hasSuffix("\n") { line.removeLast() }
        return CaretLine(text: line, caret: caret - range.location)
    }

    private func refilter() {
        guard let pane else { return }
        let line = currentLine()
        let start = min(wordStart, line.caret)
        let query = (line.text as NSString).substring(with: NSRange(location: start, length: line.caret - start))
        ranked = ranker.rank(items, query: query)
        guard !ranked.isEmpty else {
            rowResolver.reset()
            popup.removeFromSuperview()
            return
        }
        selected = min(selected, ranked.count - 1)
        if popup.superview == nil { pane.addSubview(popup) }
        showList()
    }

    private func showList() {
        guard let pane, let store, let document else { return }
        if ranked.indices.contains(selected), store.languages.languageFeatures(of: document)?.resolvesCompletion == true
        {
            rowResolver.select(row: ranked[selected].index, item: ranked[selected].item)
        }
        popup.show(ranked, selected: selected, server: store.languages.languageFeatures(of: document)?.name ?? "")
        let size = popup.fittingSize
        // Sized before the caret's place is looked up: a popup left at an older list's height
        // shows a gap where rows used to be.
        popup.setFrameSize(size)
        let wordOffset = pane.lineIndex.offset(line: askedLine, column: wordStart)
        guard let caret = pane.codeView.rects(for: NSRange(location: wordOffset, length: 0)).first else { return }
        let origin = pane.convert(caret.origin, from: pane.codeView)
        var y = origin.y + FilesMetrics.codeLineHeight
        if y + size.height > pane.bounds.height { y = origin.y - size.height }
        let x = min(max(0, origin.x - DesignTokens.Space.s8 * 3), pane.bounds.width - size.width)
        popup.frame = NSRect(x: x, y: y, width: size.width, height: size.height)
    }

    /// Lays a row's resolved item over the list, in the same order: the row must not move under the selection.
    private func showAnswer(row: Int, item: CompletionItem) {
        guard items.indices.contains(row) else { return }
        items[row] = item
        for position in ranked.indices where ranked[position].index == row {
            ranked[position].item = item
        }
        showList()
    }

    private func accept() {
        guard ranked.indices.contains(selected) else { return }
        let entry = ranked[selected]
        let answer = rowResolver.itemForInsertion(row: entry.index, item: entry.item)
        // Read before closing, which forgets them; a list that answers later may change them too.
        let asked = asked ?? currentLine()
        let line = askedLine
        let start = wordStart
        closeCompletion()
        ranker.recordPick(entry.item.label)
        Task { [weak self] in
            let item = await answer.value
            // Re-check after await: the caret may have left the word while the server answered.
            guard let self, self.isCaretInWord(line: line, start: start) else { return }
            self.insert(item, asked: asked)
        }
    }

    /// Puts an item into the text: its edit on the caret line and its auto-imports, one undo step.
    private func insert(_ item: CompletionItem, asked: CaretLine) {
        guard let pane, let store, let document, let storage = pane.codeView.textStorage else { return }
        let features = store.languages.languageFeatures(of: document)
        let encoding = features?.encoding ?? .utf16
        let current = currentLine()
        let caret = pane.caret
        let insertion = item.insertion(
            current: current,
            asked: asked,
            encoding: encoding,
            indentUnit: document.format.indentUnit
        )
        let lines = pane.codeView.string.components(separatedBy: "\n")
        let extra = item.additionalBufferEdits(
            lines: lines,
            encoding: encoding,
            mainLine: caret.line,
            mainColumns: insertion.start..<insertion.end
        )
        applying = true
        defer { applying = false }
        let index = pane.lineIndex
        pane.codeView.undoManager?.beginUndoGrouping()
        // Edits below the main one first, so earlier offsets stay valid.
        let mainStart = BufferPosition(line: caret.line, column: insertion.start)
        let edits =
            (extra.map { ($0, false) } + [
                (
                    BufferEdit(
                        start: mainStart,
                        end: BufferPosition(line: caret.line, column: insertion.end),
                        text: insertion.text
                    ), true
                )
            ])
            .sorted { $0.0.start > $1.0.start }
        for (edit, _) in edits {
            let start = index.offset(line: edit.start.line, column: edit.start.column)
            let end = index.offset(line: edit.end.line, column: edit.end.column)
            let range = NSRange(location: start, length: max(0, end - start))
            guard NSMaxRange(range) <= storage.length,
                pane.codeView.shouldChangeText(in: range, replacementString: edit.text)
            else { continue }
            storage.replaceCharacters(in: range, with: edit.text)
            pane.codeView.didChangeText()
        }
        pane.codeView.undoManager?.endUndoGrouping()
        // Where the inserted text landed after the auto-imports above it.
        let base = BufferEdit.shift(mainStart, through: extra)
        let newIndex = pane.lineIndex
        let stops = insertion.tabStopPlaces(insertedAt: base)
        placeholders = stops.map { span in
            NSRange(
                location: newIndex.offset(line: span.line, column: span.columns.lowerBound),
                length: span.columns.count
            )
        }
        if placeholders.isEmpty {
            let end = insertion.caretAfterInsertion(at: base)
            pane.codeView.setSelectedRange(
                NSRange(location: newIndex.offset(line: end.line, column: end.column), length: 0)
            )
        } else {
            _ = nextPlaceholder()
        }
        if insertion.text.hasSuffix("(") || insertion.text.contains("(") {
            requestSignature(character: "(", retrigger: false)
        }
    }

    // MARK: - Signature help

    private func requestSignature(character: String, retrigger: Bool) {
        guard let pane, let store, let document else { return }
        signatureTask?.cancel()
        let position = pane.caret
        // The innermost open `(` is the call asked about. Outside any, as with the caret after
        // the `)` of an inserted `after()`, there is no call to show and nothing to keep it.
        guard
            let paren = SignatureScope.openParen(
                at: pane.codeView.selectedRange().location,
                in: pane.codeView.string as NSString
            )
        else {
            closeHint()
            return
        }
        hintParen = paren
        signatureTask = Task { [weak self] in
            let signature = await store.languages.signature(
                for: document,
                at: position,
                trigger: .triggerCharacter,
                character: character,
                isRetrigger: retrigger
            )
            guard !Task.isCancelled, let self, let pane = self.pane else { return }
            // Re-check after await: the caret may have left the call while the server answered.
            guard let signature, self.isCaretInHintScope() else {
                self.closeHint()
                return
            }
            self.hint.show(signature)
            if self.hint.superview == nil { pane.addSubview(self.hint) }
            let size = self.hint.fittingSize
            guard let caret = pane.codeView.caretRect else { return }
            let origin = pane.convert(caret.origin, from: pane.codeView)
            let y = max(0, origin.y - size.height - DesignTokens.Space.s4)
            let x = min(max(0, origin.x - DesignTokens.Space.s16), pane.bounds.width - size.width)
            self.hint.frame = NSRect(x: x, y: y, width: size.width, height: size.height)
        }
    }

    /// Whether the caret is still inside the argument list of the signature hint.
    private func isCaretInHintScope() -> Bool {
        guard let pane, let hintParen else { return false }
        // The selection start: a snippet placeholder selected inside the parentheses counts as inside.
        return SignatureScope.contains(
            caret: pane.codeView.selectedRange().location,
            paren: hintParen,
            in: pane.codeView.string as NSString
        )
    }

    // MARK: - Definition

    /// Goes to the definition; `quietly`, no notice when nothing is found (a ⌘-click before
    /// the link showed).
    func goToDefinition(at position: BufferPosition, quietly: Bool = false) {
        guard let store, let document else { return }
        closePopups()
        Task { await store.languages.goToDefinition(in: document, at: position, quietly: quietly) }
    }
}

// MARK: - Views

/// The completion list: kind glyph, the label with the typed letters lit, the type on the right.
private final class CompletionPopup: Surface {
    var onPick: ((Int) -> Void)?
    /// A move of the pointer over a row: unlike a click, it only selects.
    var onHover: ((Int) -> Void)?
    private var pointer = CompletionPointerMotion(at: .zero)
    private var ranked: [RankedCompletion] = []
    private var selected = 0
    private var list = CompletionListLayout(count: 0, selected: 0, previousFirst: 0)
    private let footer = KeyHintLine([KeyHint("↵", "insert"), KeyHint("⇥", "next"), KeyHint("Esc", "close")])
    private let server = TextLabel("", style: DesignTokens.Text.caption, color: Theme.Color.textMuted)
    private let line = Surface(background: Theme.Color.borderDivider)
    private lazy var rows = DrawingView { [weak self] rect in self?.drawRows(rect) }

    init() {
        super.init(
            background: Theme.Color.surfaceChrome,
            border: Theme.Color.borderControl,
            cornerRadius: DesignTokens.Radius.md
        )
        server.alignment = .right
        // Pinned to the top: a frame change never leaves the old rows drawn lower down.
        rows.layerContentsRedrawPolicy = .duringViewResize
        rows.layerContentsPlacement = .topLeft
        [rows, footer, server, line].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show(_ ranked: [RankedCompletion], selected: Int, server name: String) {
        self.ranked = ranked
        self.selected = selected
        list = CompletionListLayout(count: ranked.count, selected: selected, previousFirst: list.first)
        server.stringValue = name
        rows.needsDisplay = true
        needsLayout = true
        window?.invalidateCursorRects(for: self)
    }

    override var fittingSize: NSSize {
        NSSize(width: FilesMetrics.completionWidth, height: list.height)
    }

    override func layout() {
        super.layout()
        let pad = CompletionListLayout.inset
        let rowsFrame = NSRect(x: 0, y: 0, width: bounds.width, height: list.listBottom)
        if rows.frame != rowsFrame {
            rows.frame = rowsFrame
            rows.needsDisplay = true
        }
        // The footer keeps to the bottom edge, the rows to the top.
        let footerTop = bounds.height - FilesMetrics.completionFooter + 1
        line.frame = NSRect(x: pad, y: footerTop - 1, width: bounds.width - pad * 2, height: 1)
        let height = bounds.height - footerTop - pad
        place(footer, x: DesignTokens.Space.s12, top: footerTop, height: height, width: bounds.width / 2)
        place(
            server,
            x: bounds.width / 2,
            top: footerTop,
            height: height,
            width: bounds.width / 2 - DesignTokens.Space.s12
        )
    }

    private func drawRows(_ dirtyRect: NSRect) {
        let pad = DesignTokens.Space.s4
        let row = FilesMetrics.completionRow
        let font = FilesFonts.codeSmall
        for (offset, index) in list.visibleItems.enumerated() {
            guard ranked.indices.contains(index) else { break }
            let entry = ranked[index]
            let rect = NSRect(x: pad, y: pad + CGFloat(offset) * row, width: bounds.width - pad * 2, height: row)
            let isSelected = index == selected
            if isSelected {
                Theme.Color.surfaceSelected.nsColor.setFill()
                NSBezierPath(roundedRect: rect, xRadius: DesignTokens.Radius.sm, yRadius: DesignTokens.Radius.sm).fill()
            }
            let (glyph, color) = Self.kind(entry.item.kind)
            let glyphText = NSAttributedString(
                string: glyph,
                attributes: [.font: font, .foregroundColor: color.nsColor]
            )
            let glyphSize = glyphText.size()
            glyphText.draw(
                at: NSPoint(
                    x: rect.minX + DesignTokens.Space.s8 + (FilesMetrics.completionKindColumn - glyphSize.width) / 2,
                    y: rect.minY + (row - glyphSize.height) / 2
                )
            )
            let detail = NSAttributedString(
                string: entry.item.rowDetail,
                attributes: [
                    .font: FilesFonts.monoSmall,
                    .foregroundColor: (isSelected ? Theme.Color.textBody : Theme.Color.textMuted).nsColor,
                ]
            )
            let detailWidth = min(detail.size().width, rect.width / 3)
            let detailX = rect.maxX - DesignTokens.Space.s8 - detailWidth
            detail.draw(
                with: NSRect(
                    x: detailX,
                    y: rect.minY + (row - detail.size().height) / 2,
                    width: detailWidth,
                    height: detail.size().height
                ),
                options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine]
            )
            let label = NSMutableAttributedString(
                string: entry.item.label,
                attributes: [.font: font, .foregroundColor: Theme.Color.textPrimary.nsColor]
            )
            for position in entry.match.positions where position < label.length {
                label.addAttribute(
                    .foregroundColor,
                    value: Theme.Color.syntaxFunction.nsColor,
                    range: NSRange(location: position, length: 1)
                )
            }
            let labelX = rect.minX + DesignTokens.Space.s8 + FilesMetrics.completionKindColumn + DesignTokens.Space.s8
            let labelSize = label.size()
            label.draw(
                with: NSRect(
                    x: labelX,
                    y: rect.minY + (row - labelSize.height) / 2,
                    width: max(0, detailX - labelX - DesignTokens.Space.s8),
                    height: labelSize.height
                ),
                options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine]
            )
        }
    }

    private static func kind(_ kind: CompletionItemKind?) -> (String, RGBA) {
        switch kind {
        case .method, .function, .constructor: ("ƒ", Theme.Color.syntaxFunction)
        case .class, .interface, .struct, .enum, .typeParameter: ("C", Theme.Color.syntaxKeyword)
        case .module, .file, .folder, .reference: ("▤", Theme.Color.textMuted)
        case .keyword, .snippet: ("k", Theme.Color.syntaxKeyword)
        case .constant, .enumMember, .value: ("c", Theme.Color.syntaxNumber)
        default: ("◇", Theme.Color.statusWorking)
        }
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .list }
    override func accessibilityLabel() -> String? { "Completions" }

    /// A ``DrawnRowElement`` for each row in view, then the footer.
    override func accessibilityChildren() -> [Any]? {
        let pad = CompletionListLayout.inset
        let height = FilesMetrics.completionRow
        let rows = list.visibleItems.enumerated().compactMap { offset, index -> DrawnRowElement? in
            guard ranked.indices.contains(index) else { return nil }
            let item = ranked[index].item
            let row = ranked[index].index
            return DrawnRowElement(
                label: item.label,
                frame: NSRect(x: pad, y: pad + CGFloat(offset) * height, width: bounds.width - pad * 2, height: height),
                parent: self,
                isSelected: index == selected,
                value: item.rowDetail
            ) { [weak self] in
                // Typing may have filtered the list since VoiceOver took this element.
                guard let self, self.superview != nil, self.ranked.indices.contains(index),
                    self.ranked[index].index == row
                else { return false }
                self.onPick?(index)
                return true
            }
        }
        return rows + (super.accessibilityChildren() ?? [])
    }

    override func resetCursorRects() {
        let top = CompletionListLayout.inset
        addPointingHand(over: NSRect(x: 0, y: top, width: bounds.width, height: list.listBottom - top))
    }

    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(
            NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self)
        )
        super.updateTrackingAreas()
    }

    // A list opening under a still pointer stays on its first row.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let window { pointer = CompletionPointerMotion(at: window.mouseLocationOutsideOfEventStream) }
    }

    override func mouseMoved(with event: NSEvent) {
        guard pointer.moved(to: event.locationInWindow) else { return }
        let point = convert(event.locationInWindow, from: nil)
        guard let index = list.item(atY: point.y), ranked.indices.contains(index) else { return }
        onHover?(index)
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let index = list.item(atY: point.y), ranked.indices.contains(index) else { return }
        onPick?(index)
    }
}

/// The signature of the call around the caret, the current parameter lit.
private final class SignatureHintView: Surface {
    private let label = TextLabel("", font: FilesFonts.codeSmall, color: Theme.Color.textBody)

    init() {
        super.init(
            background: Theme.Color.surfaceChrome,
            border: Theme.Color.borderControl,
            cornerRadius: DesignTokens.Radius.md
        )
        addSubview(label)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show(_ signature: SignatureHint) {
        let text = NSMutableAttributedString(
            string: signature.label,
            attributes: [.font: FilesFonts.codeSmall, .foregroundColor: Theme.Color.textBody.nsColor]
        )
        if let active = signature.activeParameter, active.upperBound <= text.length {
            text.addAttribute(
                .foregroundColor,
                value: Theme.Color.syntaxFunction.nsColor,
                range: NSRange(location: active.lowerBound, length: active.count)
            )
        }
        label.attributedStringValue = text
        needsLayout = true
    }

    override var fittingSize: NSSize {
        NSSize(
            width: label.fittingWidth + DesignTokens.Space.s10 * 2,
            height: FilesMetrics.completionRow + DesignTokens.Space.s4
        )
    }

    override func layout() {
        super.layout()
        place(label, x: DesignTokens.Space.s10, height: bounds.height, width: bounds.width - DesignTokens.Space.s10 * 2)
    }
}
