import AppKit
import DrakkarCore
import DrakkarState

/// Answers the ⌘-hover link and Go to definition of a ``DiffView``, over the lines of the new file.
package protocol DiffDefinitionProvider: AnyObject {
    /// Whether a language server can be asked now; while it cannot, ⌘ makes no link and a ⌘-click stays a click
    /// unless ``diffViewDefinitionRefusal(_:)`` tells why.
    func diffViewCanAskDefinitions(_ diffView: DiffView) -> Bool
    /// Why a language server cannot be asked now, which a ⌘-click on a name tells, such as `intelephense is still
    /// indexing`; `nil` when there is nothing to say.
    func diffViewDefinitionRefusal(_ diffView: DiffView) -> DefinitionRefusal?
    /// Whether the language server knows a definition of the symbol at a position of the new file.
    ///
    /// - Parameters:
    ///   - diffView: The diff that asks.
    ///   - position: Zero-based line and UTF-16 column in the new file.
    /// - Returns: True when the server has a target for the symbol.
    func diffView(_ diffView: DiffView, hasDefinitionAt position: BufferPosition) async -> Bool
    /// Goes to the definition of the symbol at a position of the new file: a ⌘-click, or Go to definition.
    ///
    /// - Parameters:
    ///   - diffView: The diff that asks.
    ///   - position: Zero-based line and UTF-16 column in the new file.
    ///   - quietly: True for a ⌘-click on a word not asked about yet: nothing found says nothing.
    func diffView(_ diffView: DiffView, goToDefinitionAt position: BufferPosition, quietly: Bool)
}

/// The state of a diff's ⌘-hover link, as the editor's ``DefinitionLinkController`` keeps it.
final class DiffDefinitionHover {
    var link = DefinitionLink()
    var request: Task<Void, Never>?
    /// Where each line of the new file starts in its whole text, in UTF-16 offsets: ``DefinitionLink`` keeps
    /// its answers by ranges of one text.
    var lineStarts: [Int] = []
    var isMouseOverRows = false
    var flagsMonitor: Any?
}

/// An identifier of a line of the new file.
struct DiffDefinitionWord {
    /// One-based line of the new file.
    var line: Int
    /// UTF-16 offsets in the line.
    var range: Range<Int>
    /// UTF-16 offsets in the whole new file.
    var offsets: Range<Int>

    /// Zero-based line and UTF-16 column of the identifier's start.
    var position: BufferPosition {
        BufferPosition(line: line - 1, column: range.lowerBound)
    }
}

extension DefinitionRefusal {
    fileprivate var tone: NoticeMessage.Tone {
        if case .stopped = self { .error } else { .waiting }
    }
}

// MARK: - ⌘-hover link and Go to definition

extension DiffView {
    /// True when the lines of the shown file can link to definitions: a provider, the working copy's file (a
    /// commit's lines are not the files the server reads) and its text known.
    private var linksDefinitions: Bool {
        definitions != nil && revision == nil && document?.newFileLines != nil
    }

    /// The identifier under `point` on an added or unchanged line; removed lines are not in the file.
    func definitionWord(at point: NSPoint) -> DiffDefinitionWord? {
        guard linksDefinitions, !content.isInGutter(point.x), let index = lineRow(at: point),
            let line = rows[index].line, let number = line.newNumber,
            definitionHover.lineStarts.indices.contains(number - 1),
            let offset = content.character(row: index, x: point.x),
            let range = DefinitionLink.identifier(at: offset, in: line.text as NSString)
        else { return nil }
        let start = definitionHover.lineStarts[number - 1]
        return DiffDefinitionWord(
            line: number,
            range: range,
            offsets: (start + range.lowerBound)..<(start + range.upperBound)
        )
    }

    /// The mouse moved over the rows or left them, or ⌘ changed; ⌘ over a name while the server cannot be asked yet
    /// tells why in the tooltip.
    func hoverDefinition(at point: NSPoint?, flags: NSEvent.ModifierFlags) {
        definitionHover.isMouseOverRows = point != nil
        let canAsk = linksDefinitions && definitions?.diffViewCanAskDefinitions(self) == true
        let isCommandDown = flags.contains(.command)
        let word = linksDefinitions && (canAsk || isCommandDown) ? point.flatMap(definitionWord(at:)) : nil
        perform(definitionHover.link.hover(canAsk ? word?.offsets : nil, isCommandDown: isCommandDown))
        let refusal = !canAsk && isCommandDown && word != nil ? definitions?.diffViewDefinitionRefusal(self) : nil
        let wait = refusal.flatMap { $0.passes ? $0.title : nil }
        if content.toolTip != wait { content.toolTip = wait }
    }

    /// A ⌘-click at `point`; true when it goes to a definition, or tells why it cannot yet.
    ///
    /// A word the server answered "nothing" for stays a plain click; one not asked about yet (a quick click) goes
    /// quietly: no notice if nothing is found.
    func clickDefinition(at point: NSPoint) -> Bool {
        guard linksDefinitions, let definitions, let word = definitionWord(at: point) else { return false }
        guard definitions.diffViewCanAskDefinitions(self) else {
            guard let refusal = definitions.diffViewDefinitionRefusal(self) else { return false }
            content.toolTip = nil
            NoticeStack.of(window)?.post(
                .message(NoticeMessage(refusal.tone, title: refusal.title, detail: refusal.detail)),
                category: nil,
                lifetime: .reply
            )
            return true
        }
        let answer = definitionHover.link.answer(for: word.offsets)
        guard answer != false else { return false }
        perform(definitionHover.link.hover(nil, isCommandDown: false))
        definitions.diffView(self, goToDefinitionAt: word.position, quietly: answer == nil)
        return true
    }

    /// Where Go to definition of the line menu goes from: the identifier under the right-click, or the text picked
    /// in a row from the keyboard; `nil` when the menu has no such row.
    func definitionPosition(atWindowPoint windowPoint: NSPoint?) -> BufferPosition? {
        guard linksDefinitions else { return nil }
        if let windowPoint {
            return definitionWord(at: content.convert(windowPoint, from: nil))?.position
        }
        guard let pick = picks.text, let index = table.index(of: pick.line), let number = rows[index].line?.newNumber
        else {
            return nil
        }
        return BufferPosition(line: number - 1, column: pick.range.lowerBound)
    }

    /// Another file, or the same file read again: ranges and answers no longer hold.
    func definitionTextChanged() {
        var starts: [Int] = []
        var offset = 0
        // Only a diff that links counts its lines: the Git log's and the others' never ask.
        let lines = definitions != nil && revision == nil ? document?.newFileLines ?? [] : []
        for line in lines {
            starts.append(offset)
            offset += line.utf16.count + 1
        }
        definitionHover.lineStarts = starts
        perform(definitionHover.link.textChanged())
    }

    /// Shows the link on its row, where the rows now put it.
    func showDefinitionLink() {
        let starts = definitionHover.lineStarts
        let shown = definitionHover.link.link.flatMap { range -> DiffTextSelection? in
            guard let line = Self.line(containing: range.lowerBound, in: starts),
                let row = table.index(of: .new(line + 1))
            else { return nil }
            let start = starts[line]
            return DiffTextSelection(row: row, range: (range.lowerBound - start)..<(range.upperBound - start))
        }
        guard shown != content.definitionLink else { return }
        content.definitionLink = shown
        updateDefinitionCursor()
    }

    /// The ⌘-hover link drawn: its line and UTF-16 range in the line; `nil` while none is.
    package var shownDefinitionLink: DiffTextMatch? {
        guard let link = content.definitionLink, rows.indices.contains(link.row), let line = rows[link.row].line else {
            return nil
        }
        return DiffTextMatch(line: line.id, range: link.range)
    }

    /// Where a piece of a line's code is drawn, a row high, in window points; `nil` while its line is not a row.
    package func windowRect(of piece: DiffTextMatch) -> NSRect? {
        guard let row = table.index(of: piece.line), let span = content.codeSpan(row: row, range: piece.range) else {
            return nil
        }
        let rect = NSRect(
            x: span.lowerBound,
            y: content.layout.top(of: row),
            width: span.upperBound - span.lowerBound,
            height: metrics.rowHeight
        )
        return content.convert(rect, to: nil)
    }

    /// The zero-based line of the new file an offset of its whole text is on.
    private static func line(containing offset: Int, in starts: [Int]) -> Int? {
        var low = 0
        var high = starts.count
        while low < high {
            let middle = (low + high) / 2
            if starts[middle] <= offset { low = middle + 1 } else { high = middle }
        }
        return low > 0 ? low - 1 : nil
    }

    /// The hand over the link, the I-beam over the rest of the code, at once: cursor rects change only as the
    /// mouse moves, and ⌘ goes down with the mouse at rest.
    private func updateDefinitionCursor() {
        guard definitionHover.isMouseOverRows, options.lines != .none, let window else { return }
        let point = content.convert(window.mouseLocationOutsideOfEventStream, from: nil)
        if let link = content.linkRect, link.contains(point) {
            NSCursor.pointingHand.set()
        } else if lineRow(at: point) != nil, !content.isInGutter(point.x) {
            NSCursor.iBeam.set()
        }
    }

    private func perform(_ action: DefinitionLink.Action) {
        switch action {
        case .none:
            break
        case .cancel:
            definitionHover.request?.cancel()
            definitionHover.request = nil
        case .request(let asked):
            definitionHover.request?.cancel()
            let starts = definitionHover.lineStarts
            definitionHover.request = Task { [weak self] in
                try? await Task.sleep(for: DefinitionLinkController.delay)
                guard !Task.isCancelled, let self, let definitions = self.definitions else { return }
                guard let line = Self.line(containing: asked.word.lowerBound, in: starts) else { return }
                let position = BufferPosition(line: line, column: asked.word.lowerBound - starts[line])
                let hasTarget = await definitions.diffView(self, hasDefinitionAt: position)
                // Re-check after await: ⌘ may be up, the mouse elsewhere or the file changed.
                guard !Task.isCancelled else { return }
                if self.definitionHover.link.answered(asked, hasTarget: hasTarget) { self.showDefinitionLink() }
            }
        }
        showDefinitionLink()
    }

    /// Listens for ⌘ while the view with a provider is in a window: it goes down and up with the mouse at rest and
    /// the focus anywhere, and only a monitor hears it.
    func definitionWindowChanged() {
        NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
        guard let window, definitions != nil else {
            if let monitor = definitionHover.flagsMonitor { NSEvent.removeMonitor(monitor) }
            definitionHover.flagsMonitor = nil
            return
        }
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(windowResignedKeyForDefinitions),
            name: NSWindow.didResignKeyNotification,
            object: window
        )
        guard definitionHover.flagsMonitor == nil else { return }
        definitionHover.flagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            if let self, self.definitionHover.isMouseOverRows, let window = self.window, event.window === window {
                let point = self.content.convert(window.mouseLocationOutsideOfEventStream, from: nil)
                self.hoverDefinition(at: point, flags: event.modifierFlags)
            }
            return event
        }
    }

    // ⌘-Tab away releases ⌘ in another app, where no event reaches this view.
    @objc private func windowResignedKeyForDefinitions(_ notification: Notification) {
        hoverDefinition(at: nil, flags: [])
    }
}
