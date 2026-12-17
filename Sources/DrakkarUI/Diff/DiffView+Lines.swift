import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// What the line cursor stands on, kept across modes, folds and files.
enum DiffCursorPlace: Equatable {
    case line(DiffLineID)
    /// A fold, by its gap, and the first new-file line it hides.
    case fold(gap: Int, line: Int)
}

/// Rows picked with Shift, a drag or ⌘A: from where the pick started to where it is now.
struct DiffSelection: Equatable {
    var anchor: DiffLineID
    var head: DiffLineID
}

/// Text picked inside one row: a drag within the row or a double-clicked word.
struct DiffTextPick: Equatable {
    var line: DiffLineID
    /// UTF-16 offsets in the line.
    var range: Range<Int>
}

/// A mouse press in the rows, until it is released.
struct DiffDrag {
    var row: Int
    var inGutter: Bool
    /// Where in the code the press was, for picking text within the row.
    var character: Int?
    /// True once the drag left its row: it picks whole rows from then on.
    var picksRows = false
    /// The word picked by a double-click: dragging in the row extends it by whole words.
    var wordRange: Range<Int>?
}

/// The rows the selection or the line cursor picks, and what they go out as.
package struct DiffPick: Sendable, Hashable {
    package var excerpt: DiffExcerpt
    /// The picked rows top to bottom.
    package var rows: [DiffRowLine]
    /// The rows as a fenced block: a `diff` block when they have changes and the view shows them.
    package var block: String
}

private enum LineKey {
    static let escape: UInt16 = 53
}

// MARK: - Line cursor, selection and copying

extension DiffView {
    /// True while the diff has the keyboard; the cursor shows only then.
    package var hasKeyboard: Bool {
        // Set when the view takes and gives up the keyboard: while it resigns, the window still
        // names it the first responder.
        content.showsCursor
    }

    /// The rows the selection picks, or the cursor's line; `nil` without a document or with the
    /// cursor on a fold.
    package var pick: DiffPick? {
        guard let document, options.lines != .none else { return nil }
        let indices: [Int]
        if let range = selectedRange() {
            indices = DiffNavigation.picked(from: range.lowerBound, to: range.upperBound, in: stops)
        } else if let index = textPick.flatMap({ rowIndexByID[$0.line] }) ?? cursorIndex() {
            indices = [index]
        } else {
            return nil
        }
        let picked = indices.compactMap { index in rows[index].line.map { (index, $0) } }
        guard !picked.isEmpty else { return nil }
        let excerpt = DiffExcerpt(
            path: document.diff.change.path,
            rows: picked.map { index, line in
                DiffExcerpt.Row(kind: line.kind, text: line.text, line: newLine(atRow: index))
            }
        )
        let block = excerpt.block(asDiff: mode != .final && excerpt.hasChanges, newFileLines: document.newFileLines)
        return DiffPick(excerpt: excerpt, rows: picked.map(\.1), block: block)
    }

    /// The code the selection or picked text covers, as Ask takes it: new-file lines and the code they read; `nil`
    /// for the cursor's line alone and outside Review.
    package var selectedCode: AskCode? {
        guard options.lines == .review, selection != nil || textPick != nil, let pick else { return nil }
        return pick.excerpt.askCode(newFileLines: document?.newFileLines)
    }

    /// Gives the diff the keyboard, the cursor where it was in this file or on the first change.
    package func takeKeyboard() {
        window?.makeFirstResponder(self)
        revealCursor(margin: DiffNavigation.jumpMargin)
    }

    /// Puts the cursor on `line` and drops the selection.
    package func placeCursor(on line: DiffLineID) {
        cursor = .line(line)
        selection = nil
        textPick = nil
        showPicks()
        revealCursor(margin: DiffNavigation.jumpMargin)
    }

    /// Picks the rows from one line to another, the cursor on the second.
    package func selectLines(from anchor: DiffLineID, to head: DiffLineID) {
        selection = DiffSelection(anchor: anchor, head: head)
        cursor = .line(head)
        textPick = nil
        showPicks()
    }

    /// Asks the delegate for a note on the pick: one line or a range (Return).
    package func askNote() {
        guard options.lines == .review, let pick else { return }
        if pick.rows.count > 1 {
            delegate?.diffView(self, didAskNoteOn: pick)
        } else if let line = pick.rows.first {
            delegate?.diffView(self, didClickLineNumberOf: line)
        }
    }

    // MARK: Focus and file changes

    /// Keeps the cursor of the file left, and brings back the one of the file shown; each is its path and revision.
    func switchCursor(from left: String?, to shown: String?) {
        guard left != shown else { return }
        if let left { cursorByPath[left] = cursor }
        cursor = shown.flatMap { cursorByPath[$0] }
        selection = nil
        textPick = nil
        drag = nil
    }

    /// A file shown while the diff has the keyboard gets its cursor at once: back where it was, or on
    /// the first change.
    func placeCursorOnFocus() {
        guard options.lines != .none, hasKeyboard else { return }
        if cursor == nil { cursor = firstChange() }
        showPicks()
        revealCursor(margin: DiffNavigation.jumpMargin)
    }

    /// Called when the diff takes or loses the keyboard.
    func keyboardDidChange(_ focused: Bool) {
        guard options.lines != .none else { return }
        if focused, cursor == nil { cursor = firstChange() }
        content.showsCursor = focused
        showPicks()
    }

    private func firstChange() -> DiffCursorPlace? {
        let index = blockStarts.first ?? DiffNavigation.stop(from: 0, in: stops, forward: true)
        return index.flatMap(place(at:))
    }

    // MARK: Rows of the cursor and selection

    /// Hands the cursor, selection and picked text to the rows.
    func showPicks() {
        guard options.lines != .none else { return }
        content.cursorRow = cursorIndex()
        content.selectedRows = selectedRange()
        content.textSelection = textPick.flatMap { pick in
            rowIndexByID[pick.line].map { DiffTextSelection(row: $0, range: pick.range) }
        }
        let code = selectedCode
        if code != toldCode {
            toldCode = code
            delegate?.diffViewDidChangeSelection(self)
        }
    }

    func cursorIndex() -> Int? {
        guard let cursor else { return nil }
        switch cursor {
        case .line(let id):
            return nearestRow(id)
        case .fold(let gap, let line):
            let fold = rows.firstIndex { row in
                if case .fold(let fold) = row { return fold.gap == gap }
                return false
            }
            return fold ?? nearestRow(.new(line))
        }
    }

    private func selectedRange() -> ClosedRange<Int>? {
        guard let selection, let anchor = nearestRow(selection.anchor), let head = nearestRow(selection.head) else {
            return nil
        }
        return min(anchor, head)...max(anchor, head)
    }

    /// The row of `id`, or where it would be: in Final a removed line is the line it was cut before;
    /// a folded line is the fold.
    private func nearestRow(_ id: DiffLineID) -> Int? {
        if let index = rowIndexByID[id] { return index }
        let number =
            switch id {
            case .new(let value): value
            case .old(let value): cutAnchors[value] ?? value
            }
        if let index = rowIndexByID[.new(number)] { return index }
        return stops.indices.first { stops[$0] != .pass && newLine(atRow: $0) >= number }
            ?? DiffNavigation.stop(from: stops.count - 1, in: stops, forward: false)
    }

    /// The new-file line row `index` stands for: its own number, the line after a cut, the first line of a fold.
    private func newLine(atRow index: Int) -> Int {
        rows[index].line?.newNumber ?? anchors[index]?.number ?? 1
    }

    private func place(at index: Int) -> DiffCursorPlace? {
        guard rows.indices.contains(index) else { return nil }
        switch rows[index] {
        case .line(let line): return .line(line.id)
        case .fold(let fold): return .fold(gap: fold.gap, line: anchors[index]?.number ?? 1)
        case .hunkHeader: return nil
        }
    }

    /// Puts the cursor on row `index`; `extend` grows the selection from where it started instead of
    /// dropping it.
    private func setCursor(_ index: Int, extend: Bool) {
        guard let place = place(at: index) else { return }
        if extend {
            if case .line(let id) = place {
                let start: DiffLineID? =
                    if case .line(let current) = cursor { current } else { nil }
                selection = DiffSelection(anchor: selection?.anchor ?? start ?? id, head: id)
            }
        } else {
            selection = nil
        }
        textPick = nil
        cursor = place
        showPicks()
    }

    /// Scrolls the cursor into view; with a margin, keeps that many rows above it when it was near an edge.
    private func revealCursor(margin: Int) {
        guard let index = cursorIndex() else { return }
        let rowHeight = metrics.rowHeight
        let top = content.layout.top(of: index)
        let clip = scrollView.contentView.bounds
        let header: CGFloat = options.showsStickyHeader ? rowHeight : 0
        let fits = max(0, Int(clip.height / rowHeight) - 1) / 2
        let pad = CGFloat(min(margin, fits)) * rowHeight
        if top - pad >= clip.minY + header, top + rowHeight + pad <= clip.maxY { return }
        if margin == 0 {
            scrollToY(top < clip.minY + header ? top - header : top + rowHeight - clip.height)
        } else {
            scrollToY(top - pad - header)
        }
    }

    // MARK: Keys

    /// Runs a key of the diff with the line cursor; false for keys it leaves to others.
    func handleLineKey(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if let handled = handleSpecialKey(event, flags: flags) { return handled }
        if event.keyCode == LineKey.escape {
            escape()
            return true
        }
        if let command = Keymap.diffCommand(pressedBy: event, in: keymap()) {
            perform(command)
            return true
        }
        let key = event.shortcutCharacters?.lowercased() ?? ""
        if flags.contains(.command) { return handleCommandShortcut(key, flags: flags) }
        guard flags.isSubset(of: [.shift]) else { return false }
        switch key {
        case " ": page(forward: true)
        case "}": jumpToNote(forward: true)
        case "{": jumpToNote(forward: false)
        case "i" where options.lines == .review && flags.isEmpty: openInEditor()
        default: return handleCommandKey(event)
        }
        return true
    }

    /// ⌘C, ⌘A, ⌥⌘Z, and ⌘G and ⇧⌘G while find is open.
    private func handleCommandShortcut(_ key: String, flags: NSEvent.ModifierFlags) -> Bool {
        switch (flags, key) {
        case ([.command], "g"), ([.command, .shift], "g"):
            return delegate?.diffView(self, findNextBackwards: flags.contains(.shift)) == true
        case ([.command], "c"): copy(nil)
        case ([.command], "a"): selectAllRows()
        case ([.command, .option], "z") where options.lines == .review: rollBackPicked()
        default: return false
        }
        return true
    }

    /// Arrows, paging, Return, Tab and ⇧F10; `nil` for any other key.
    private func handleSpecialKey(_ event: NSEvent, flags: NSEvent.ModifierFlags) -> Bool? {
        switch event.specialKey {
        case .upArrow?, .downArrow?:
            return handleArrow(down: event.specialKey == .downArrow, flags: flags)
        case .home?, .end?:
            guard flags.isSubset(of: [.shift]) else { return false }
            move(event.specialKey == .end ? .last : .first, extend: flags == [.shift])
        case .pageUp?, .pageDown?:
            guard flags.isEmpty else { return false }
            page(forward: event.specialKey == .pageDown)
        case .leftArrow? where flags.isEmpty, .tab?, .backTab?:
            return delegate?.diffViewWantsToLeave(self) == true
        case .carriageReturn?, .enter?:
            guard flags.isSubset(of: [.shift]) else { return false }
            return returnKey(side: flags.isEmpty ? .below : .above)
        case .f10? where flags == [.shift]:
            showLineMenu()
        default:
            return nil
        }
        return true
    }

    /// ↑ ↓ move the cursor, with ⇧ grow the selection, with ⌘ go to the ends, with ⌥ to another file.
    private func handleArrow(down: Bool, flags: NSEvent.ModifierFlags) -> Bool {
        switch flags {
        case [], [.shift]: move(down ? .down : .up, extend: flags == [.shift])
        case [.command], [.command, .shift]: move(down ? .last : .first, extend: flags.contains(.shift))
        case [.option]: delegate?.diffView(self, stepFileBy: down ? 1 : -1)
        default: return false
        }
        return true
    }

    private func move(_ key: DiffCursorKey, extend: Bool) {
        guard let target = DiffNavigation.step(key, from: cursorIndex(), in: stops) else { return }
        setCursor(target, extend: extend)
        revealCursor(margin: 0)
    }

    /// A page down or up; the cursor lands on the first line on screen.
    private func page(forward: Bool) {
        let clip = scrollView.contentView.bounds
        let height = clip.height - metrics.rowHeight
        scrollToY(clip.minY + (forward ? height : -height))
        let top = scrollView.contentView.bounds.minY
        guard var row = content.layout.row(at: top) else { return }
        if content.layout.top(of: row) < top - 1 { row += 1 }
        guard let target = DiffNavigation.stop(from: row, in: stops, forward: true) else { return }
        setCursor(target, extend: false)
    }

    /// `]` and `[`: the cursor on the next or previous change with three lines above it; from the
    /// file list it also takes the keyboard into the diff.
    func moveCursorToChange(forward: Bool) {
        let base: Int
        if let index = cursorIndex() {
            base = index
        } else {
            let lead = scrollView.contentView.bounds.minY + metrics.rowHeight * CGFloat(DiffNavigation.jumpMargin)
            base = (content.layout.row(at: lead) ?? 0) - (forward ? 1 : 0)
        }
        if let target = DiffNavigation.change(from: base, starts: blockStarts, forward: forward) {
            setCursor(target, extend: false)
        }
        if !hasKeyboard { window?.makeFirstResponder(self) }
        revealCursor(margin: DiffNavigation.jumpMargin)
    }

    private func jumpToNote(forward: Bool) {
        let noted = noteLines.compactMap { rowIndexByID[$0] }
        guard let target = DiffNavigation.note(from: cursorIndex(), notes: noted, forward: forward) else { return }
        setCursor(target, extend: false)
        revealCursor(margin: DiffNavigation.jumpMargin)
    }

    /// Return: on a fold shows more on `side`, on a line or a selection starts a note.
    ///
    /// - Returns: False for Shift-Return off a fold, which the diff leaves to others.
    private func returnKey(side: DiffFoldSide) -> Bool {
        if let index = cursorIndex(), case .fold(let fold) = rows[index] {
            if fold.canExpand {
                expandFold(gap: fold.gap, opening: .step(side))
                revealCursor(margin: 0)
            }
            return true
        }
        guard side == .below else { return false }
        askNote()
        return true
    }

    /// Esc drops the selection first; without one it closes find, or hands the keyboard back to the file list.
    private func escape() {
        if selection != nil || textPick != nil {
            clearSelection()
        } else if delegate?.diffViewCancelled(self) != true {
            _ = delegate?.diffViewWantsToLeave(self)
        }
    }

    private func clearSelection() {
        selection = nil
        textPick = nil
        showPicks()
    }

    private func openInEditor() {
        guard options.lines == .review, let line = pick?.excerpt.lines?.lowerBound else { return }
        delegate?.diffView(self, openInEditorAt: line)
    }

    // MARK: Copying

    /// The text picked inside one row, with its line; `nil` when no text is picked.
    package var pickedText: (text: String, line: DiffLineID)? {
        guard let textPick, let index = rowIndexByID[textPick.line], let line = rows[index].line else { return nil }
        let text = line.text as NSString
        let lower = min(textPick.range.lowerBound, text.length)
        let upper = min(textPick.range.upperBound, text.length)
        return (text.substring(with: NSRange(location: lower, length: upper - lower)), line.id)
    }

    /// Copies the picked code: text picked in a row, else the lines (⌘C).
    @objc package func copy(_ sender: Any?) {
        guard options.lines != .none else { return }
        if let (picked, line) = pickedText {
            put(picked, title: "Copied “\(Self.shortened(picked))”", detail: "paste with ⌘V")
            endPick(on: line)
            return
        }
        guard let pick, let document else { return }
        put(
            pick.excerpt.code(newFileLines: document.newFileLines),
            title: "Copied the code of \(pick.excerpt.label)",
            detail: CopyNotice.detail(for: pick.excerpt.reference)
        )
        endPick(on: pick.rows.last?.id)
    }

    /// Runs a diff command of Settings › Keymap.
    private func perform(_ command: DiffCommand) {
        switch command {
        case .copyReference: copyReference()
        case .copyReferenceWithCode: copyReferenceWithCode()
        }
    }

    /// Copies the reference, `@path#L47-49`; `@path#L47-49 (a41c9e2)` for the rows of a commit.
    package func copyReference() {
        guard let pick else { return }
        let reference = pick.excerpt.reference(revision: revision)
        put(reference, title: "Copied \(reference)", detail: "paste with ⌘V")
        endPick(on: pick.rows.last?.id)
    }

    /// Copies the reference and the rows under it.
    package func copyReferenceWithCode() {
        guard let pick, let document else { return }
        put(
            pick.excerpt.referenceWithCode(
                showsChanges: mode != .final,
                newFileLines: document.newFileLines,
                revision: revision
            ),
            title: "Copied \(pick.excerpt.reference(revision: revision))",
            detail: (mode != .final && pick.excerpt.hasChanges ? "with the diff" : "with the code") + " · paste with ⌘V"
        )
        endPick(on: pick.rows.last?.id)
    }

    /// Picks every row of the file in this view (⌘A).
    func selectAllRows() {
        guard options.lines != .none, let first = stops.firstIndex(of: .line), let last = stops.lastIndex(of: .line),
            let anchor = rows[first].line?.id, let head = rows[last].line?.id
        else { return }
        selection = DiffSelection(anchor: anchor, head: head)
        textPick = nil
        showPicks()
    }

    private func put(_ text: String, title: String, detail: String) {
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        delegate?.diffView(self, didCopy: title, detail: detail)
        NoticeStack.of(window)?.post(.copied(title: title, detail: detail), category: nil)
    }

    /// Drops the selection after a copy: the cursor stays on the last copied row, the keyboard in the diff.
    private func endPick(on line: DiffLineID?) {
        if let line { cursor = .line(line) }
        clearSelection()
        if !hasKeyboard { window?.makeFirstResponder(self) }
        revealCursor(margin: 0)
    }

    private static func shortened(_ text: String) -> String {
        let limit = 30
        let line = text.replacingOccurrences(of: "\n", with: " ")
        return line.count > limit ? String(line.prefix(limit - 1)) + "…" : line
    }

    // MARK: Menu

    /// Shows the menu of the pick: copy, note, editor, rollback; at a window point, or under the last picked row.
    package func showLineMenu(at windowPoint: NSPoint? = nil) {
        guard let window, let entries = lineMenuEntries(at: windowPoint) else { return }
        let menu = PopupMenu(entries, width: DiffMetrics.lineMenuWidth)
        menu.show(in: window, anchor: nil, placement: .at(windowPoint ?? menuPointBelowPick()))
    }

    /// Rows of the pick's menu, opened at a window point or from the keyboard; `nil` without a pick.
    func lineMenuEntries(at windowPoint: NSPoint?) -> [MenuEntry]? {
        guard let pick else { return nil }
        let reference = pick.excerpt.reference(revision: revision)
        var entries: [MenuEntry] = [
            menuItem("Copy", .copy, key: "⌘C") { $0.copy(nil) },
            menuItem(
                DiffCommand.copyReference.command.name,
                .link,
                key: Keymap.keys(ofDiff: .copyReference, in: keymap()),
                hint: reference
            ) { $0.copyReference() },
            menuItem(
                DiffCommand.copyReferenceWithCode.command.name,
                .code,
                key: Keymap.keys(ofDiff: .copyReferenceWithCode, in: keymap())
            ) { $0.copyReferenceWithCode() },
        ]
        if options.lines == .review, let lines = pick.excerpt.lines {
            let range = lines.count == 1 ? "line \(lines.lowerBound)" : "lines \(lines.lowerBound)–\(lines.upperBound)"
            entries.append(.divider)
            entries.append(menuItem("Add note to \(range)…", .note, key: "↵") { $0.askNote() })
            if revision == nil {
                let code = pick.excerpt.askCode(newFileLines: document?.newFileLines)
                entries.append(
                    menuItem(AskPanelText.askAbout(lines), .ask, key: askKeys) {
                        $0.delegate?.diffView($0, askAbout: code)
                    }
                )
            }
            // A commit's line numbers are not the working copy's: the editor opens the file as it is now.
            if revision == nil {
                entries.append(
                    menuItem("Open in editor at line \(lines.lowerBound)", .pencil, key: "i") { $0.openInEditor() }
                )
            }
            if let position = definitionPosition(atWindowPoint: windowPoint) {
                entries.append(
                    menuItem("Go to definition", .locate, key: nil) {
                        $0.definitions?.diffView($0, goToDefinitionAt: position, quietly: false)
                    }
                )
            }
        }
        if !pickedBlocks().isEmpty {
            entries.append(.divider)
            entries.append(
                menuItem(
                    "Rollback this change",
                    .rollback,
                    key: "⌥⌘Z",
                    hint: rollbackRefusal,
                    isEnabled: rollbackRefusal == nil
                ) {
                    $0.rollBackPicked()
                }
            )
        }
        entries.append(.divider)
        entries.append(menuItem("Clear selection", .close, key: "Esc") { $0.clearSelection() })
        return entries
    }

    /// A menu row that runs `action` on this view, if it is still there.
    private func menuItem(
        _ title: String,
        _ icon: Icon?,
        key: String?,
        hint: String? = nil,
        isEnabled: Bool = true,
        action: @escaping (DiffView) -> Void
    ) -> MenuEntry {
        var item = MenuItem(title, icon: icon, key: key, hint: hint) { [weak self] in self.map(action) }
        item.isEnabled = isEnabled
        return .item(item)
    }

    /// Under the last picked row, a little into the code on screen.
    private func menuPointBelowPick() -> NSPoint {
        let index = selectedRange()?.upperBound ?? cursorIndex() ?? 0
        let point = NSPoint(
            x: content.gutterX + content.columns.codeX + DiffMetrics.lineMenuIndent,
            y: content.layout.top(of: index) + metrics.rowHeight + DesignTokens.Space.s4
        )
        return content.convert(point, to: nil)
    }

    // MARK: Mouse

    func handleMouse(_ kind: DiffContentView.Mouse, _ event: NSEvent) {
        let point = content.convert(event.locationInWindow, from: nil)
        guard options.lines != .none else {
            if kind == .down { handleClick(content.hit(at: point)) }
            return
        }
        switch kind {
        case .down: mouseDown(at: point, event: event)
        case .dragged: mouseDragged(to: point, event: event)
        case .up: mouseUp(at: point)
        case .right: rightClick(at: point, event: event)
        case .moved:
            updateRollbackHover(at: point)
            hoverDefinition(at: point, flags: event.modifierFlags)
        case .exited:
            updateRollbackHover(at: nil)
            hoverDefinition(at: nil, flags: event.modifierFlags)
        }
    }

    /// The code row under `point`, `nil` on a fold, a header or a view below a line.
    func lineRow(at point: NSPoint) -> Int? {
        guard let index = content.layout.row(at: point.y), rows[index].line != nil,
            point.y - content.layout.top(of: index) < metrics.rowHeight
        else { return nil }
        return index
    }

    private func mouseDown(at point: NSPoint, event: NSEvent) {
        if event.modifierFlags.contains(.command), event.clickCount == 1, clickDefinition(at: point) { return }
        window?.makeFirstResponder(self)
        drag = nil
        if let index = content.layout.row(at: point.y), case .fold(let fold) = rows[index] {
            setCursor(index, extend: false)
            if case .fold(_, let opening) = content.hit(at: point) { expandFold(gap: fold.gap, opening: opening) }
            return
        }
        guard let index = lineRow(at: point) else { return }
        let inGutter = content.isInGutter(point.x)
        if event.clickCount == 2, !inGutter {
            if let word = pickWord(row: index, x: point.x) {
                drag = DiffDrag(row: index, inGutter: false, character: nil, wordRange: word)
            }
            return
        }
        if event.clickCount >= 3, !inGutter, let line = rows[index].line {
            // A triple-click picks the row; dragging goes on by whole rows.
            setCursor(index, extend: false)
            selection = DiffSelection(anchor: line.id, head: line.id)
            textPick = nil
            showPicks()
            drag = DiffDrag(row: index, inGutter: false, character: nil, picksRows: true)
            return
        }
        if event.modifierFlags.contains(.shift) {
            setCursor(index, extend: true)
            return
        }
        setCursor(index, extend: false)
        drag = DiffDrag(row: index, inGutter: inGutter, character: content.characterIndex(row: index, x: point.x))
    }

    private func mouseDragged(to point: NSPoint, event: NSEvent) {
        // Rows rebuilt during the drag (a fold opened, a mode key) may no longer have the pressed row.
        guard var current = drag, rows.indices.contains(current.row), let line = rows[current.row].line else {
            return
        }
        content.autoscroll(with: event)
        let row = content.layout.row(at: point.y) ?? (point.y < 0 ? 0 : rows.count - 1)
        if row != current.row || current.picksRows {
            guard rows.indices.contains(row), let head = rows[row].line else { return }
            current.picksRows = true
            drag = current
            selection = DiffSelection(anchor: line.id, head: head.id)
            textPick = nil
            cursor = .line(head.id)
            showPicks()
        } else if let word = current.wordRange {
            guard let offset = content.characterIndex(row: row, x: point.x) else { return }
            let text = Array(line.text.utf16)
            let hit = TextWord.range(in: text, at: offset) ?? offset..<offset
            let range = min(word.lowerBound, hit.lowerBound)..<max(word.upperBound, hit.upperBound)
            textPick = DiffTextPick(line: line.id, range: range)
            showPicks()
        } else if !current.inGutter, let start = current.character,
            let end = content.characterIndex(row: row, x: point.x)
        {
            textPick = start == end ? nil : DiffTextPick(line: line.id, range: min(start, end)..<max(start, end))
            showPicks()
        }
    }

    private func mouseUp(at point: NSPoint) {
        guard let current = drag else { return }
        drag = nil
        // A plain click on a line number starts a note.
        guard current.inGutter, !current.picksRows, options.lines == .review, lineRow(at: point) == current.row,
            let line = rows[current.row].line
        else { return }
        delegate?.diffView(self, didClickLineNumberOf: line)
    }

    private func rightClick(at point: NSPoint, event: NSEvent) {
        guard let index = lineRow(at: point), let line = rows[index].line else { return }
        window?.makeFirstResponder(self)
        let onPickedText = textPick?.line == line.id
        if !onPickedText, selectedRange()?.contains(index) != true {
            selection = DiffSelection(anchor: line.id, head: line.id)
            textPick = nil
            cursor = .line(line.id)
            showPicks()
        }
        showLineMenu(at: event.locationInWindow)
    }

    /// Picks the word under `x` in row `index` (double-click); returns its range.
    @discardableResult
    private func pickWord(row index: Int, x: CGFloat) -> Range<Int>? {
        guard let line = rows[index].line, let offset = content.characterIndex(row: index, x: x),
            let word = TextWord.range(in: Array(line.text.utf16), at: offset)
        else { return nil }
        setCursor(index, extend: false)
        textPick = DiffTextPick(line: line.id, range: word)
        showPicks()
        return word
    }
}
