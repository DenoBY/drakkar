import AppKit
import DrakkarCore
import DrakkarState

/// What the Merge… editor joins, and how it names the file and the sides.
///
/// Texts break lines with line feeds; the result comes back the same way, so line endings, a byte order mark
/// and the executable bit are the caller's to keep.
package struct MergeEditorInput {
    /// One version beside the result: its branch, and what it is to the user.
    package struct Side {
        /// The branch or commit, over the column: `fix-reattach`.
        package var name: String
        /// What the version is, muted after the name: `workspace`, `target`.
        package var role: String

        package init(name: String, role: String) {
            self.name = name
            self.role = role
        }
    }

    /// The file's path in its folder: the title names the file and its folder, the code is coloured by its type.
    package var path: String
    /// Whether the file is one of the synced files (`CLAUDE.md`, `.claude`): a tag after the folder says so.
    package var isSynced: Bool
    /// The version both sides grew from; the result starts as it.
    package var base: String
    /// The version on the left: the workspace's, or HEAD's.
    package var left: String
    /// The version on the right: the target's, or the incoming one.
    package var right: String
    package var leftSide: Side
    package var rightSide: Side
    /// What the result is, muted after `Result`: `fix-reattach after the merge`.
    package var resultRole: String

    /// Creates the input; the result's role defaults to `<left> after the merge`.
    ///
    /// - Parameters:
    ///   - path: The file's path in its folder.
    ///   - isSynced: Whether the file is a synced file.
    ///   - base: The version both sides grew from.
    ///   - left: The left version.
    ///   - right: The right version.
    ///   - leftSide: The name and role of the left version.
    ///   - rightSide: The name and role of the right version.
    ///   - resultRole: What the result is; `nil` for `<left> after the merge`.
    package init(
        path: String,
        isSynced: Bool = false,
        base: String,
        left: String,
        right: String,
        leftSide: Side,
        rightSide: Side,
        resultRole: String? = nil
    ) {
        self.path = path
        self.isSynced = isSynced
        self.base = base
        self.left = left
        self.right = right
        self.leftSide = leftSide
        self.rightSide = rightSide
        self.resultRole = resultRole ?? "\(leftSide.name) after the merge"
    }
}

extension MergeEditorInput {
    /// Creates the input for `file`, its sides named `left` and `right`.
    ///
    /// - Parameters:
    ///   - file: The versions in lines.
    ///   - left: The name and role of the left version.
    ///   - right: The name and role of the right version.
    ///   - resultRole: What the result is; `nil` for `<left> after the merge`.
    init(_ file: MergeFileInput, left: Side, right: Side, resultRole: String? = nil) {
        self.init(
            path: file.path,
            isSynced: file.isSynced,
            base: file.base.joined(separator: "\n"),
            left: file.left.joined(separator: "\n"),
            right: file.right.joined(separator: "\n"),
            leftSide: left,
            rightSide: right,
            resultRole: resultRole
        )
    }

    /// Creates the input for a file of a merge or rebase stopped in a copy, its sides named after the branch
    /// and what comes in.
    init(_ merge: ConflictMerge) {
        self.init(
            merge.input,
            left: Side(name: merge.left.name, role: merge.left.role),
            right: Side(name: merge.right.name, role: merge.right.role),
            resultRole: merge.result
        )
    }
}

/// The Merge… editor: the left and right versions of a conflicted file read-only, the result between them to
/// take changes into and edit by hand; Apply hands the result back.
///
/// It knows neither git nor where the versions came from: the caller reads them, writes the result and
/// marks the file resolved.
@MainActor
package enum MergeEditor {
    /// Shows the editor over `window`; it closes itself before calling back.
    ///
    /// - Parameters:
    ///   - input: The versions and their names.
    ///   - window: The window to show it over.
    ///   - onApply: Gets the result's text on Apply, after the question when changes were left unaccepted.
    ///   - onCancel: Runs on Cancel, and on Esc outside the result; nothing is asked.
    /// - Returns: The dialog, to close it from outside.
    @discardableResult
    package static func show(
        _ input: MergeEditorInput,
        in window: NSWindow,
        onApply: @escaping (String) -> Void,
        onCancel: @escaping () -> Void
    ) -> DialogView {
        let body = MergeEditorBody(input)
        let acceptLeft = ChromeButton("Accept Left", style: .secondary)
        let acceptRight = ChromeButton("Accept Right", style: .secondary)
        let cancel = ChromeButton("Cancel", style: .plain)
        let apply = ChromeButton("Apply", style: .primary)
        let name = (input.path as NSString).lastPathComponent
        let dialog = DialogView(
            title: "Merge \(name)",
            accessory: MergeEditorAccessory(path: input.path, isSynced: input.isSynced),
            width: MergeEditorMetrics.width,
            body: body,
            hint: "",
            buttons: [cancel, apply],
            leadingButtons: [acceptLeft, acceptRight],
            sizeKey: .mergeEditor
        )
        // Return breaks a line of the result; ⌘Return applies.
        dialog.requiresCommandForDefault = true
        var finished = false
        let finish: (String?) -> Void = { [weak dialog] text in
            guard !finished else { return }
            finished = true
            dialog?.close()
            if let text { onApply(text) } else { onCancel() }
        }
        let applyResult: () -> Void = { [weak body, weak dialog] in
            guard let body, let window = dialog?.window else { return }
            guard let question = body.model.applyQuestion else { return finish(body.model.resultText) }
            MergeApplyQuestion.ask(question, file: name, in: window) { finish(body.model.resultText) }
        }
        acceptLeft.onPress = { [weak body] in body?.acceptWhole(.left) }
        acceptRight.onPress = { [weak body] in body?.acceptWhole(.right) }
        cancel.onPress = { finish(nil) }
        dialog.onCancel = { finish(nil) }
        apply.onPress = applyResult
        dialog.onDefault = applyResult
        dialog.show(in: window, focus: body.textView)
        return dialog
    }
}

/// The question Apply asks while a change is left unaccepted: what the result keeps there.
@MainActor
private enum MergeApplyQuestion {
    static func ask(_ title: String, file: String, in window: NSWindow, onApply: @escaping () -> Void) {
        let text = TextLabel(
            "Where nothing was picked, the Result keeps the lines from before either branch changed them, and "
                + "\(file) counts as resolved.",
            style: DesignTokens.Text.body,
            color: Theme.Color.textBody
        )
        .wraps()
        let cancel = ChromeButton("Cancel", style: .plain)
        let apply = ChromeButton("Apply anyway", style: .primary)
        let dialog = DialogView(
            title: title,
            width: MergeEditorMetrics.questionWidth,
            body: TextDialogBody([text]),
            hint: "⌘↵ apply · Esc back",
            buttons: [cancel, apply]
        )
        dialog.requiresCommandForDefault = true
        let close: () -> Void = { [weak dialog] in dialog?.close() }
        let confirm: () -> Void = { [weak dialog] in
            dialog?.close()
            onApply()
        }
        cancel.onPress = close
        dialog.onCancel = close
        apply.onPress = confirm
        dialog.onDefault = confirm
        dialog.show(in: window)
    }
}

extension MergeEditorMetrics {
    /// The question Apply asks: 440 wide.
    static let questionWidth = Scale.length(440)
}

// MARK: - Body

/// The editor between the title and the footer: the toolbar, the column titles and the rows.
private final class MergeEditorBody: FlippedView, DialogBody, NSTextViewDelegate {
    private(set) var model: MergeEditorModel
    private let language: SyntaxLanguage?
    private let toolbar: MergeEditorToolbar
    private let header: MergeEditorHeader
    private let scroll = ChromeScrollView()
    private let canvas: MergeEditorCanvas
    private let footerLine = Surface()
    private var coloring = SyntaxColoring()
    private let undo = UndoManager()
    /// True while the text follows the model, so the edit is not taken for one by hand.
    private var isFollowingModel = false
    /// Characters the last hand edit put in, for colouring them.
    private var editedRange: NSRange?
    private var keyMonitor: Any?
    private var hasRevealed = false
    /// The scrollers of the code's sideways offset, under the left, middle and right columns; they move together.
    private let offsetScrollers = MergeEditorLayout.Column.allCases.map { _ in
        // A scroller takes its direction from the frame it starts with.
        ChromeScroller(frame: NSRect(x: 0, y: 0, width: 100, height: 10))
    }
    private var isPointingAtScrollers = false
    /// True while the current conflict is brought into sight, which moves the caret and the code itself.
    private var isRevealing = false
    private var isForwardingWheel = false
    private var fadeTask: Task<Void, Never>?

    var textView: CodeTextView { canvas.textView }

    init(_ input: MergeEditorInput) {
        model = MergeEditorModel(
            base: Self.lines(input.base),
            left: Self.lines(input.left),
            right: Self.lines(input.right)
        )
        language = SyntaxLanguage.forPath(input.path)
        toolbar = MergeEditorToolbar(left: input.leftSide.name, right: input.rightSide.name)
        header = MergeEditorHeader(input)
        canvas = MergeEditorCanvas(model, language: language)
        super.init(frame: .zero)
        scroll.drawsBackground = true
        scroll.backgroundColor = Theme.Color.surfaceTerminal.nsColor
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.tracksContentWidth = true
        scroll.documentView = canvas
        scroll.contentView.postsBoundsChangedNotifications = true
        footerLine.dividers = [.bottom]
        [toolbar, header, scroll, footerLine].forEach(addSubview)
        for scroller in offsetScrollers {
            // A scroll view enables its own scrollers; one on its own stays disabled and draws no knob.
            scroller.isEnabled = true
            scroller.target = self
            scroller.action = #selector(offsetScrollerMoved)
            scroller.isHidden = true
            addSubview(scroller)
        }
        wire()
        loadText()
        render()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private func wire() {
        toolbar.onPrevious = { [weak self] in self?.moveConflict(forward: false) }
        toolbar.onNext = { [weak self] in self?.moveConflict(forward: true) }
        toolbar.onApplyNonConflicting = { [weak self] sides in
            self?.perform { $0.applyNonConflicting(sides) }
        }
        toolbar.onToggleFold = { [weak self] in
            guard let self else { return }
            model.isCollapsed.toggle()
            render()
        }
        canvas.onTake = { [weak self] side, index in self?.perform { $0.apply(side, at: index) } }
        canvas.onIgnore = { [weak self] side, index in self?.perform { $0.ignore(side, at: index) } }
        canvas.onResize = { [weak self] in self?.needsLayout = true }
        canvas.onOffset = { [weak self] in
            self?.placeOffsetKnobs()
            self?.showOffsetScrollers()
        }
        canvas.onExpand = { [weak self] gap in
            guard let self else { return }
            model.expand(gap: gap)
            render()
        }
        textView.delegate = self
        let center = NotificationCenter.default
        center.addObserver(
            self,
            selector: #selector(textStorageEdited),
            name: NSTextStorage.didProcessEditingNotification,
            object: textView.textStorage
        )
        center.addObserver(
            self,
            selector: #selector(scrolled),
            name: NSView.boundsDidChangeNotification,
            object: scroll.contentView
        )
    }

    private static func lines(_ text: String) -> [String] {
        text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    }

    // MARK: DialogBody

    func height(forWidth width: CGFloat) -> CGFloat {
        MergeEditorMetrics.height - Metrics.dialogTitleHeight - Metrics.dialogButtonHeight
            - DialogMetrics.footerPadding * 2
    }

    var fitsShorterHeight: Bool { true }

    var opensAtFullHeight: Bool { true }

    func shortestHeight(forWidth width: CGFloat) -> CGFloat {
        MergeEditorMetrics.toolbarHeight + MergeEditorMetrics.headerHeight + MergeEditorMetrics.row * 6
    }

    // MARK: Operations

    func acceptWhole(_ side: MergeEditorModel.Side) {
        perform { $0.acceptWhole(side) }
    }

    /// Runs an operation on the model and brings the result's text and the rows after it.
    private func perform(_ operation: (inout MergeEditorModel) -> Void) {
        operation(&model)
        followModel()
        render()
    }

    private func moveConflict(forward: Bool) {
        if forward { model.moveToNextConflict() } else { model.moveToPreviousConflict() }
        render()
        layoutSubtreeIfNeeded()
        revealCurrent()
    }

    private func render() {
        canvas.show(model)
        toolbar.show(model)
        needsLayout = true
    }

    /// Scrolls the current conflict into sight, a quarter down from the top, and its first changed word
    /// sideways; puts the caret on that word when it is in the result, else at the conflict's start.
    private func revealCurrent() {
        guard let index = model.currentConflict, let band = canvas.rows.band(ofChange: index) else { return }
        let word = canvas.firstChangedWord(ofChange: index)
        let start = model.result.prefix(model.changes[index].resultRange.lowerBound)
            .reduce(0) { $0 + $1.utf16.count + 1 }
        let caret = word?.resultOffset ?? start
        isRevealing = true
        textView.setSelectedRange(NSRange(location: min(caret, (textView.string as NSString).length), length: 0))
        isRevealing = false
        if let word { canvas.reveal(word.span) }
        let visible = scroll.contentView.bounds
        guard band.top < visible.minY || band.top > visible.maxY - MergeEditorMetrics.row * 3 else { return }
        scroll.contentView.scroll(to: NSPoint(x: 0, y: max(0, band.top - visible.height / 4)))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    // MARK: The result's text

    private func loadText() {
        isFollowingModel = true
        textView.string = model.resultText
        isFollowingModel = false
        undo.removeAllActions()
        if let storage = textView.textStorage { coloring.reset(storage, language: language, semantic: []) }
    }

    /// Makes the text the model's result, replacing only what lies between the start and the end both share.
    ///
    /// Undo starts over: the steps before would land on another text.
    private func followModel() {
        guard let storage = textView.textStorage else { return }
        let old = Array(storage.string.utf16)
        let new = Array(model.resultText.utf16)
        var prefix = 0
        while prefix < min(old.count, new.count), old[prefix] == new[prefix] { prefix += 1 }
        var suffix = 0
        while suffix < min(old.count, new.count) - prefix, old[old.count - 1 - suffix] == new[new.count - 1 - suffix] {
            suffix += 1
        }
        guard prefix + suffix < max(old.count, new.count) else { return }
        let replaced = NSRange(location: prefix, length: old.count - prefix - suffix)
        let piece = String(decoding: new[prefix..<(new.count - suffix)], as: UTF16.self)
        isFollowingModel = true
        storage.beginEditing()
        storage.replaceCharacters(
            in: replaced,
            with: NSAttributedString(string: piece, attributes: CodeTextView.baseAttributes)
        )
        storage.endEditing()
        isFollowingModel = false
        undo.removeAllActions()
        coloring.apply(
            to: storage,
            language: language,
            semantic: [],
            edited: NSRange(location: prefix, length: (piece as NSString).length)
        )
    }

    // Every change of the characters by hand, undo and redo included, goes to the model as it happens.
    @objc private func textStorageEdited(_ notification: Notification) {
        guard !isFollowingModel, let storage = notification.object as? NSTextStorage,
            storage.editedMask.contains(.editedCharacters)
        else { return }
        let range = storage.editedRange
        let replaced = range.location..<(range.location + range.length - storage.changeInLength)
        model.editResult(utf16: replaced, with: (storage.string as NSString).substring(with: range))
        editedRange = editedRange.map { NSUnionRange($0, range) } ?? range
    }

    // The caret, or the moving end of a selection, past the edge of the result's column brings the code to it.
    func textViewDidChangeSelection(_ notification: Notification) {
        canvas.caretMoved()
        guard !isFollowingModel, !isRevealing, let caret = textView.caretFrame(at: textView.caretLineOffset) else {
            return
        }
        canvas.reveal(caret.minX..<caret.maxX)
    }

    func textDidChange(_ notification: Notification) {
        if let storage = textView.textStorage {
            coloring.apply(to: storage, language: language, semantic: [], edited: editedRange)
        }
        editedRange = nil
        render()
    }

    func undoManager(for view: NSTextView) -> UndoManager? {
        undo
    }

    @objc private func scrolled(_ notification: Notification) {
        // The code view is not the scroll view's document, so nothing else tells it to lay out what came into sight.
        textView.textLayoutManager?.textViewportLayoutController.layoutViewport()
    }

    // MARK: Sideways

    @objc private func offsetScrollerMoved(_ scroller: NSScroller) {
        let page = MergeEditorColumns(width: canvas.frame.width).codeWidth(.result)
        switch scroller.hitPart {
        case .decrementPage: canvas.scroll(toOffset: canvas.offset - page)
        case .incrementPage: canvas.scroll(toOffset: canvas.offset + page)
        default: canvas.scroll(toOffset: scroller.doubleValue * canvas.maxOffset)
        }
    }

    /// Puts the scrollers' knobs where the offset is; with nothing to scroll they hide.
    private func placeOffsetKnobs() {
        let limit = canvas.maxOffset
        let columns = MergeEditorColumns(width: canvas.frame.width)
        for (column, scroller) in zip(MergeEditorLayout.Column.allCases, offsetScrollers) {
            let shown = columns.codeWidth(column)
            scroller.knobProportion = shown + limit > 0 ? shown / (shown + limit) : 1
            scroller.doubleValue = limit > 0 ? canvas.offset / limit : 0
            if limit == 0 { scroller.isHidden = true }
        }
    }

    /// Shows the scrollers while the code moves or the pointer is over them; a moment after, they fade.
    private func showOffsetScrollers() {
        guard canvas.maxOffset > 0 else { return }
        fadeTask?.cancel()
        // A fade under way must not hide them when it ends: its task is no longer the current one.
        fadeTask = nil
        NSAnimationContext.runAnimationGroup { context in
            // A zero-length animation ends a fade under way.
            context.duration = 0
            for scroller in offsetScrollers {
                scroller.isHidden = false
                scroller.animator().alphaValue = 1
            }
        }
        guard !isPointingAtScrollers else { return }
        fadeTask = Task { [weak self] in
            try? await Task.sleep(for: MergeEditorMetrics.scrollerFadeDelay)
            guard !Task.isCancelled else { return }
            self?.fadeOffsetScrollers()
        }
    }

    private func fadeOffsetScrollers() {
        let task = fadeTask
        NSAnimationContext.runAnimationGroup { context in
            context.duration = MergeEditorMetrics.scrollerFade
            offsetScrollers.forEach { $0.animator().alphaValue = 0 }
        } completionHandler: { [weak self] in
            // Faded out, they take no clicks or cursor from the rows under them.
            Task { @MainActor in
                guard let self, self.fadeTask == task else { return }
                self.offsetScrollers.forEach { $0.isHidden = true }
            }
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas where area.owner === self { removeTrackingArea(area) }
        for scroller in offsetScrollers {
            addTrackingArea(
                NSTrackingArea(
                    rect: scroller.frame,
                    options: [.mouseEnteredAndExited, .activeInKeyWindow],
                    owner: self
                )
            )
        }
    }

    // The scrollers come up under the pointer even while faded out.
    override func mouseEntered(with event: NSEvent) {
        isPointingAtScrollers = true
        showOffsetScrollers()
    }

    override func mouseExited(with event: NSEvent) {
        isPointingAtScrollers = false
        showOffsetScrollers()
    }

    // The wheel over a scroller goes on as over the rows under it. The scroll view may hand an event it has no
    // use for back up the chain, here: that one goes on up.
    override func scrollWheel(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard !isForwardingWheel, offsetScrollers.contains(where: { !$0.isHidden && $0.frame.contains(point) })
        else { return super.scrollWheel(with: event) }
        isForwardingWheel = true
        defer { isForwardingWheel = false }
        canvas.scrollWheel(with: event)
    }

    // MARK: Keys

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        guard window != nil else { return }
        // F7 reaches the code view first, which has no use for it.
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.window === window, Int(event.keyCode) == FilesKeyCode.f7, hasKeyboard else {
                return event
            }
            let flags = event.modifierFlags.intersection([.shift, .command, .option, .control])
            guard flags.isEmpty || flags == .shift else { return event }
            moveConflict(forward: flags.isEmpty)
            return nil
        }
    }

    isolated deinit {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
    }

    /// Whether the keyboard is in the editor, not in a question over it.
    private var hasKeyboard: Bool {
        guard let responder = window?.firstResponder as? NSView else { return false }
        return responder.isDescendant(of: self) || responder === enclosingDialog
    }

    // MARK: Layout

    override func layout() {
        super.layout()
        typealias Dims = MergeEditorMetrics
        let width = bounds.width
        toolbar.frame = NSRect(x: 0, y: 0, width: width, height: Dims.toolbarHeight)
        header.frame = NSRect(x: 0, y: Dims.toolbarHeight, width: width, height: Dims.headerHeight)
        let top = Dims.toolbarHeight + Dims.headerHeight
        scroll.frame = NSRect(x: 0, y: top, width: width, height: max(0, bounds.height - top))
        footerLine.frame = NSRect(x: 0, y: bounds.height - 1, width: width, height: 1)
        let content = scroll.contentSize
        canvas.frame = NSRect(x: 0, y: 0, width: content.width, height: max(canvas.rows.height, content.height))
        // The rows' height may have brought or hidden the scroller: the titles follow the canvas.
        let columns = MergeEditorColumns(width: canvas.frame.width)
        header.columns = columns
        let scrollerHeight = Theme.Size.scrollerSlot + Theme.Size.scrollerInset * 2
        for (column, scroller) in zip(MergeEditorLayout.Column.allCases, offsetScrollers) {
            scroller.frame = NSRect(
                x: columns.codeX(column),
                y: scroll.frame.maxY - scrollerHeight,
                width: columns.codeWidth(column),
                height: scrollerHeight
            )
        }
        placeOffsetKnobs()
        updateTrackingAreas()
        if !hasRevealed, window != nil, content.height > 0 {
            hasRevealed = true
            revealCurrent()
        }
    }
}

// MARK: - Columns

/// Where the columns of the Merge… editor lie across a width: numbers, code, a gutter, and again twice.
struct MergeEditorColumns {
    var width: CGFloat

    /// Width of the left and middle columns' code; the right one takes what rounding leaves.
    private var code: CGFloat {
        typealias Dims = MergeEditorMetrics
        return max(0, ((width - Dims.numberColumn * 3 - Dims.gutter * 2) / 3).rounded(.down))
    }

    private var step: CGFloat { MergeEditorMetrics.numberColumn + code + MergeEditorMetrics.gutter }

    /// Left edge of a column, its line numbers.
    func x(_ column: MergeEditorLayout.Column) -> CGFloat {
        switch column {
        case .left: 0
        case .result: step
        case .right: step * 2
        }
    }

    /// Left edge of a column's code.
    func codeX(_ column: MergeEditorLayout.Column) -> CGFloat {
        x(column) + MergeEditorMetrics.numberColumn
    }

    func codeWidth(_ column: MergeEditorLayout.Column) -> CGFloat {
        column == .right ? max(0, width - codeX(.right)) : code
    }

    /// Left edge of the gutter right of the left column (`.left`) or left of the right one (`.right`).
    func gutterX(_ side: MergeEditorModel.Side) -> CGFloat {
        codeX(side == .left ? .left : .result) + code
    }

    /// Left edge and width of a column's numbers and code together.
    func span(_ column: MergeEditorLayout.Column) -> (x: CGFloat, width: CGFloat) {
        (x(column), MergeEditorMetrics.numberColumn + codeWidth(column))
    }
}

// MARK: - Canvas

/// The rows: the read-only columns drawn, the result a code view between them, the gutters' buttons and the
/// fold strips on top.
private final class MergeEditorCanvas: ClipWidthView {
    var onTake: ((MergeEditorModel.Side, Int) -> Void)?
    var onIgnore: ((MergeEditorModel.Side, Int) -> Void)?
    var onExpand: ((Int) -> Void)?
    /// Runs when the code moves sideways.
    var onOffset: (() -> Void)?
    let textView = CodeTextView.make()
    /// How far the code of the three columns is scrolled sideways, one offset for all three.
    ///
    /// From 0 up to ``maxOffset``; line numbers, gutters, fold strips and the bars of the bands stay.
    private(set) var offset: CGFloat = 0
    private(set) var rows: MergeEditorLayout
    private var model: MergeEditorModel
    private let colors: (left: [[SyntaxToken]], right: [[SyntaxToken]])
    private let renderer: DiffLineRenderer
    private var prepared: [PreparedKey: DiffLineRenderer.Line] = [:]
    /// Changed words of the base lines the result holds in waiting changes, by line, the sides still waiting and
    /// whether a side is taken.
    private var baseWords: [BaseWordsKey: [Range<Int>]] = [:]
    private let folded = FoldedParagraphs()
    private var gutterRows: [GutterRow] = []
    private var strips: [(strip: FoldStrip, top: CGFloat)] = []
    private var spacingStyles: [CGFloat: NSParagraphStyle] = [:]
    /// The result's column: the code view inside, wider than it and moved left by the offset.
    private let resultClip = FlippedView()
    /// Over the result's code padding while the code is scrolled sideways: text moved past the column's left
    /// edge is cut there, as in the other columns.
    private var resultPadding: DrawingView?
    /// Width of the longest line of the left and right columns.
    private let widestSide: CGFloat
    /// Columns of the result's longest line.
    private var widestResultColumns = 0

    private struct PreparedKey: Hashable {
        var side: MergeEditorModel.Side
        var line: Int
        var muted: Bool
        /// How the line's changed words are marked; `nil` when they are not.
        var word: LineHighlight.Style?
    }

    private struct BaseWordsKey: Hashable {
        var line: Int
        var left: Bool
        var right: Bool
        var taken: Bool
    }

    /// The buttons of one change in the gutters, on its first row.
    private struct GutterRow {
        var top: CGFloat
        var left: [GlyphButton]
        var right: [GlyphButton]
    }

    /// How a column paints a band: the strip's fill and bar, its changed words while the change waits, and code
    /// dimmed once the change is settled.
    private struct Look {
        var fill: RGBA?
        var bar: RGBA?
        var word: LineHighlight.Style?
        var muted = false

        static let plain = Look()
        static let pending = Look(fill: Theme.Color.diffHunkFill, bar: Theme.Color.statusWorking, word: .changeWord)
        static let conflict = Look(fill: Theme.Color.promptFill, bar: Theme.Color.promptBorder, word: .conflictWord)
        static let current = Look(fill: Theme.Color.promptFill, bar: Theme.Color.accent, word: .conflictWord)
        static let taken = Look(fill: Theme.Color.diffAddFill, bar: Theme.Color.statusDone)
        static let settled = Look(muted: true)
    }

    init(_ model: MergeEditorModel, language: SyntaxLanguage?) {
        self.model = model
        rows = MergeEditorLayout(model)
        let advance = ("0" as NSString).size(withAttributes: [.font: FilesFonts.code]).width
        let renderer = DiffLineRenderer(font: FilesFonts.code, advance: advance)
        self.renderer = renderer
        colors = (Self.colors(model.left, language: language), Self.colors(model.right, language: language))
        let color = Theme.Color.textTerminal.nsColor
        widestSide = (model.left + model.right).reduce(0) { widest, line in
            max(widest, renderer.line(line, color: color, tokens: [], highlights: []).width)
        }
        super.init(frame: .zero)
        textView.isHorizontallyResizable = false
        textView.isVerticallyResizable = false
        textView.autoresizingMask = []
        textView.clipsToBounds = true
        textView.textContainerInset = NSSize(width: MergeEditorMetrics.codePadding, height: 0)
        textView.textContentStorage?.delegate = folded
        textView.underlay = { [weak self] rect in self?.drawResultStrips(in: rect) }
        resultClip.autoresizingMask = []
        resultClip.clipsToBounds = true
        resultClip.addSubview(textView)
        let padding = DrawingView { [weak self] rect in self?.drawResultPadding(in: rect) }
        padding.isHidden = true
        // AppKit hands it a dirty rect past its bounds, over the text.
        padding.clipsToBounds = true
        resultClip.addSubview(padding)
        resultPadding = padding
        addSubview(resultClip)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private var columns: MergeEditorColumns { MergeEditorColumns(width: bounds.width) }

    /// The furthest the code scrolls sideways: the longest line of the three columns, with the code's padding on
    /// both sides, past the narrowest column; 0 when every line fits.
    var maxOffset: CGFloat {
        let columns = columns
        let shown = min(columns.codeWidth(.left), columns.codeWidth(.result), columns.codeWidth(.right))
        return max(0, ceil(max(widestSide, widestResult)) + MergeEditorMetrics.codePadding * 2 - shown)
    }

    /// Width of the result's longest line.
    ///
    /// TextKit 2 lays out only the lines near the visible ones, so the longest line is counted in columns; a
    /// laid-out line wider than its columns, such as one with CJK or emoji, widens it.
    private var widestResult: CGFloat {
        let counted = CGFloat(widestResultColumns) * CodeTextView.columnWidth
        return max(counted, textView.textLayoutManager?.usageBoundsForTextContainer.maxX ?? 0)
    }

    /// The offset as drawn: on whole pixels, so the code stays sharp.
    private var shift: CGFloat {
        let scale = window?.backingScaleFactor ?? 2
        return (offset * scale).rounded() / scale
    }

    /// Scrolls the code of the three columns sideways to `x`, kept between 0 and ``maxOffset``.
    func scroll(toOffset x: CGFloat) {
        guard setOffset(x) else { return }
        needsLayout = true
    }

    /// Scrolls the code sideways the least that shows `span` with a few characters' room, when it is past an edge.
    ///
    /// - Parameter span: Points from the left edge of a column's code at no offset; the result's code view
    ///   counts the same way. Its start wins when it is wider than the column.
    func reveal(_ span: Range<CGFloat>) {
        typealias Dims = MergeEditorMetrics
        let room = CodeTextView.columnWidth * Dims.revealColumns
        let shown = columns.codeWidth(.result)
        if span.lowerBound < offset + Dims.codePadding {
            scroll(toOffset: span.lowerBound - Dims.codePadding - room)
        } else if span.upperBound > offset + shown - Dims.codePadding {
            let end = span.upperBound + Dims.codePadding + room - shown
            scroll(toOffset: min(end, span.lowerBound - Dims.codePadding - room))
        }
    }

    /// Where the first changed word of a change is: on its first row that marks a word in any column, the
    /// leftmost word there.
    struct ChangedWord {
        /// The word's left and right edges, as ``reveal(_:)`` takes them.
        var span: Range<CGFloat>
        /// The word's UTF-16 offset in the result's text, when the word is in the result.
        var resultOffset: Int?
    }

    /// The first changed word of a change, `nil` when it marks none.
    func firstChangedWord(ofChange index: Int) -> ChangedWord? {
        guard model.changes.indices.contains(index) else { return nil }
        let change = model.changes[index]
        let color = Theme.Color.textTerminal.nsColor
        for row in 0..<max(change.base.count, change.left.count, change.right.count) {
            var words: [ChangedWord] = []
            if let word = change.changedBaseWords(line: row).first {
                words.append(resultWord(word, line: change.resultRange.lowerBound + row))
            }
            for side in [MergeEditorModel.Side.left, .right] {
                guard let word = change.changedWords(of: side, line: row).first else { continue }
                let edges = renderer.line(change.lines(of: side)[row], color: color, tokens: [], highlights: [])
                    .offsets(of: word)
                let x = MergeEditorMetrics.codePadding
                words.append(ChangedWord(span: (x + edges.lowerBound)..<(x + edges.upperBound)))
            }
            // On a tie the result's word wins: the caret can go there.
            if let first = words.min(by: { $0.span.lowerBound < $1.span.lowerBound }) { return first }
        }
        return nil
    }

    /// A changed word of the result's line `line`: where its code view lays it out, or by columns while that line
    /// is not laid out yet.
    private func resultWord(_ word: Range<Int>, line: Int) -> ChangedWord {
        let start = folded.starts.indices.contains(line) ? folded.starts[line] : 0
        let range = NSRange(location: start + word.lowerBound, length: word.count)
        if let rect = textView.rects(for: range).first {
            return ChangedWord(span: rect.minX..<rect.maxX, resultOffset: range.location)
        }
        let text = model.result.indices.contains(line) ? model.result[line] : ""
        let units = Array(text.utf16)
        func x(_ offset: Int) -> CGFloat {
            let prefix = String(decoding: units[..<min(offset, units.count)], as: UTF16.self)
            return MergeEditorMetrics.codePadding + CGFloat(DiffColumns.columns(of: prefix)) * CodeTextView.columnWidth
        }
        return ChangedWord(span: x(word.lowerBound)..<x(word.upperBound), resultOffset: range.location)
    }

    /// Sets the offset, kept between 0 and ``maxOffset``, and redraws the code; false when it stays.
    @discardableResult
    private func setOffset(_ x: CGFloat) -> Bool {
        let clamped = min(max(0, x), maxOffset)
        guard clamped != offset else { return false }
        offset = clamped
        needsDisplay = true
        textView.needsDisplay = true
        resultPadding?.needsDisplay = true
        onOffset?()
        return true
    }

    func show(_ model: MergeEditorModel) {
        self.model = model
        rows = MergeEditorLayout(model)
        place(rows.resultPlacement())
        makeControls()
        needsLayout = true
        needsDisplay = true
        textView.needsDisplay = true
        resultPadding?.needsDisplay = true
    }

    /// Redraws what follows the caret beside the result's text: the caret line's band under the padding.
    func caretMoved() {
        resultPadding?.needsDisplay = true
    }

    private static func colors(_ lines: [String], language: SyntaxLanguage?) -> [[SyntaxToken]] {
        guard let language else { return [] }
        return DiffSyntaxColors.perLine(
            SyntaxHighlighter.tokens(in: lines.joined(separator: "\n"), language: language),
            lines
        )
    }

    // MARK: The result's lines

    /// Puts the result's lines on their rows: the first one down to its row, space under a line where the other
    /// columns run longer or a strip sits, folded lines out of the layout.
    private func place(_ placement: MergeEditorLayout.ResultPlacement) {
        if textView.textContainerInset.height != placement.firstTop {
            textView.textContainerInset = NSSize(width: MergeEditorMetrics.codePadding, height: placement.firstTop)
        }
        guard let storage = textView.textStorage else { return }
        let lines = LineIndex(storage.string)
        widestResultColumns = lines.widestColumns
        space(placement.spaceAfter, in: storage, lines: lines)
        folded.starts = lines.starts
        guard folded.hidden != placement.hidden else { return }
        folded.hidden = placement.hidden
        if let layoutManager = textView.textLayoutManager {
            layoutManager.invalidateLayout(for: layoutManager.documentRange)
            layoutManager.textViewportLayoutController.layoutViewport()
        }
    }

    /// Sets the paragraph spacing of the lines whose space under them changed.
    private func space(_ wanted: [Int: CGFloat], in storage: NSTextStorage, lines: LineIndex) {
        let length = storage.length
        var current: [Int: CGFloat] = [:]
        storage.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: length)) { value, range, _ in
            guard let style = value as? NSParagraphStyle, style.paragraphSpacing > 0, range.length > 0 else { return }
            for line in lines.line(of: range.location)...lines.line(of: NSMaxRange(range) - 1) {
                current[line] = style.paragraphSpacing
            }
        }
        let changed = Set(current.keys).union(wanted.keys).filter { current[$0] != wanted[$0] }
        guard !changed.isEmpty else { return }
        storage.beginEditing()
        for line in changed where line < lines.lineCount {
            let start = lines.starts[line]
            let end = line + 1 < lines.lineCount ? lines.starts[line + 1] : length
            guard end > start else { continue }
            storage.addAttribute(
                .paragraphStyle,
                value: spacingStyle(wanted[line] ?? 0),
                range: NSRange(location: start, length: end - start)
            )
        }
        storage.endEditing()
    }

    private func spacingStyle(_ spacing: CGFloat) -> NSParagraphStyle {
        if let style = spacingStyles[spacing] { return style }
        let base = CodeTextView.baseAttributes[.paragraphStyle] as? NSParagraphStyle ?? .default
        let style = (base.mutableCopy() as? NSMutableParagraphStyle) ?? NSMutableParagraphStyle()
        style.paragraphSpacing = spacing
        spacingStyles[spacing] = style
        return style
    }

    // MARK: Controls

    private func makeControls() {
        gutterRows.forEach { ($0.left + $0.right).forEach { $0.removeFromSuperview() } }
        strips.forEach { $0.strip.removeFromSuperview() }
        gutterRows = []
        strips = []
        for band in rows.bands {
            switch band.kind {
            case .change(let index):
                gutterRows.append(gutterRow(for: index, top: band.top))
            case .fold(let gap):
                let strip = FoldStrip(count: band.lines.left.count)
                strip.onPress = { [weak self] in self?.onExpand?(gap) }
                addSubview(strip)
                strips.append((strip, band.top))
            case .unchanged:
                break
            }
        }
    }

    /// `» ×` in the left gutter and `× «` in the right one, for what each side can still do.
    private func gutterRow(for index: Int, top: CGFloat) -> GutterRow {
        let change = model.changes[index]
        func buttons(_ side: MergeEditorModel.Side) -> [GlyphButton] {
            var result: [GlyphButton] = []
            if change.canTake(side) {
                let take = GlyphButton(side == .left ? "»" : "«", isIgnore: false)
                take.toolTip = change.takeAppends(side) ? "Append to Result" : "Accept into Result"
                take.onPress = { [weak self] in self?.onTake?(side, index) }
                result.append(take)
            }
            if change.canIgnore(side) {
                let ignore = GlyphButton("×", isIgnore: true)
                ignore.toolTip = "Ignore"
                ignore.onPress = { [weak self] in self?.onIgnore?(side, index) }
                result.append(ignore)
            }
            return side == .left ? result : result.reversed()
        }
        let row = GutterRow(top: top, left: buttons(.left), right: buttons(.right))
        (row.left + row.right).forEach(addSubview)
        return row
    }

    override func layout() {
        super.layout()
        typealias Dims = MergeEditorMetrics
        let columns = columns
        // A new width or text may leave less room to scroll.
        setOffset(offset)
        resultClip.frame = NSRect(
            x: columns.codeX(.result),
            y: 0,
            width: columns.codeWidth(.result),
            height: bounds.height
        )
        textView.frame = NSRect(
            x: -shift,
            y: 0,
            width: columns.codeWidth(.result) + maxOffset,
            height: bounds.height
        )
        resultPadding?.frame = NSRect(x: 0, y: 0, width: Dims.codePadding, height: bounds.height)
        resultPadding?.isHidden = shift == 0
        for row in gutterRows {
            for (side, buttons) in [(MergeEditorModel.Side.left, row.left), (.right, row.right)] {
                let count = CGFloat(buttons.count)
                let total = count * Dims.glyphButton + max(0, count - 1) * Dims.glyphGap
                var x = columns.gutterX(side) + ((Dims.gutter - total) / 2).rounded()
                for button in buttons {
                    button.frame = NSRect(
                        x: x,
                        y: row.top + (Dims.row - Dims.glyphButton) / 2,
                        width: Dims.glyphButton,
                        height: Dims.glyphButton
                    )
                    x += Dims.glyphButton + Dims.glyphGap
                }
            }
        }
        for (strip, top) in strips {
            strip.frame = NSRect(x: 0, y: top, width: bounds.width, height: Dims.foldStrip)
        }
    }

    // MARK: Scrolling

    /// Where a gesture goes: the code sideways or the rows up and down.
    private enum WheelTarget {
        case code
        case rows
    }

    private var wheelTarget: WheelTarget?

    // A gesture that starts mostly sideways moves the code while there is room to, any other one the rows; it
    // keeps the direction it started with, momentum included.
    override func scrollWheel(with event: NSEvent) {
        if event.phase.contains(.began) || event.phase.contains(.mayBegin)
            || (event.phase.isEmpty && event.momentumPhase.isEmpty)
        {
            wheelTarget = nil
        }
        let deltaX = event.scrollingDeltaX
        let deltaY = event.scrollingDeltaY
        if wheelTarget == nil, deltaX != 0 || deltaY != 0 {
            wheelTarget = abs(deltaX) > abs(deltaY) && maxOffset > 0 ? .code : .rows
        }
        guard wheelTarget == .code else { return super.scrollWheel(with: event) }
        let step = event.hasPreciseScrollingDeltas ? deltaX : deltaX * MergeEditorMetrics.row
        scroll(toOffset: offset - step)
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        Theme.Color.surfaceTerminal.nsColor.setFill()
        dirtyRect.fill()
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        drawGutters(in: dirtyRect)
        for band in rows.bands where band.bottom >= dirtyRect.minY && band.top <= dirtyRect.maxY {
            if case .fold = band.kind { continue }
            drawSide(.left, of: band, in: context)
            drawSide(.right, of: band, in: context)
            for (offset, line) in band.lines.result.enumerated() {
                drawNumber(line + 1, in: .result, top: band.top + CGFloat(offset) * MergeEditorMetrics.row)
            }
        }
    }

    /// The gutters between the columns, along the rows: a chrome band between two dividers.
    private func drawGutters(in rect: NSRect) {
        typealias Dims = MergeEditorMetrics
        guard let first = rows.bands.first, let last = rows.bands.last else { return }
        let top = max(first.top, rect.minY)
        let bottom = min(last.bottom, rect.maxY)
        guard bottom > top else { return }
        for side in [MergeEditorModel.Side.left, .right] {
            let x = columns.gutterX(side)
            Theme.Color.surfaceChrome.nsColor.setFill()
            NSRect(x: x, y: top, width: Dims.gutter, height: bottom - top).fill()
            Theme.Color.borderDivider.nsColor.setFill()
            NSRect(x: x, y: top, width: 1, height: bottom - top).fill()
            NSRect(x: x + Dims.gutter - 1, y: top, width: 1, height: bottom - top).fill()
        }
    }

    private func drawSide(_ side: MergeEditorModel.Side, of band: MergeEditorLayout.Band, in context: CGContext) {
        typealias Dims = MergeEditorMetrics
        let column: MergeEditorLayout.Column = side == .left ? .left : .right
        let look = look(of: band, in: column)
        let codeX = columns.codeX(column)
        let codeWidth = columns.codeWidth(column)
        if let fill = look.fill {
            fill.nsColor.setFill()
            NSRect(x: codeX, y: band.top, width: codeWidth, height: band.height).fill()
        }
        if let bar = look.bar {
            bar.nsColor.setFill()
            NSRect(x: codeX, y: band.top, width: Dims.bar, height: band.height).fill()
        }
        let textX = codeX + Dims.codePadding
        let change = band.kind.change.flatMap { model.changes.indices.contains($0) ? model.changes[$0] : nil }
        for (offset, line) in band.lines.of(column).enumerated() {
            let top = band.top + CGFloat(offset) * Dims.row
            drawNumber(line + 1, in: column, top: top)
            let key = PreparedKey(side: side, line: line, muted: look.muted, word: look.word)
            let prepared = self.prepared[key] ?? prepare(key, words: change?.changedWords(of: side, line: offset) ?? [])
            context.saveGState()
            context.clip(to: CGRect(x: textX, y: top, width: max(0, codeX + codeWidth - textX), height: Dims.row))
            renderer.draw(prepared, x: textX - shift, rowTop: top, baseline: CodeTextView.centredBaseline, in: context)
            context.restoreGState()
        }
    }

    private func prepare(_ key: PreparedKey, words: [Range<Int>]) -> DiffLineRenderer.Line {
        let lines = key.side == .left ? model.left : model.right
        let tokens = key.side == .left ? colors.left : colors.right
        let line = renderer.line(
            lines.indices.contains(key.line) ? lines[key.line] : "",
            color: (key.muted ? Theme.Color.textMuted : Theme.Color.textTerminal).nsColor,
            tokens: tokens.indices.contains(key.line) ? tokens[key.line] : [],
            highlights: key.word.map { style in words.map { LineHighlight(range: $0, style: style) } } ?? []
        )
        prepared[key] = line
        return line
    }

    private func drawNumber(_ number: Int, in column: MergeEditorLayout.Column, top: CGFloat) {
        typealias Dims = MergeEditorMetrics
        let text = NSAttributedString(
            string: "\(number)",
            attributes: [.font: MergeEditorFonts.number, .foregroundColor: Theme.Color.textFaint.nsColor]
        )
        let size = text.size()
        text.draw(
            at: NSPoint(
                x: columns.codeX(column) - Dims.numberPadding - size.width,
                y: top + ((Dims.row - size.height) / 2).rounded()
            )
        )
    }

    /// The strips of the result's changes, under its text in the code view's coordinates: on the part of the
    /// view the column shows, the bar at its left edge.
    private func drawResultStrips(in rect: NSRect) {
        drawResultBands(in: rect, left: shift, width: resultClip.bounds.width, words: true)
    }

    /// The result's code padding, in the column's coordinates: its background, the caret line's band and the
    /// strips, without text or words.
    private func drawResultPadding(in rect: NSRect) {
        Theme.Color.surfaceTerminal.nsColor.setFill()
        rect.fill()
        if let band = textView.lineBand(at: textView.caretLineOffset) {
            Theme.Color.surfaceChrome.nsColor.setFill()
            NSRect(x: 0, y: band.minY, width: MergeEditorMetrics.codePadding, height: band.height).fill()
        }
        drawResultBands(in: rect, left: 0, width: MergeEditorMetrics.codePadding, words: false)
    }

    /// The fills and bars of the result's bands from `left`, `width` wide; with `words`, the changed words too.
    private func drawResultBands(in rect: NSRect, left: CGFloat, width: CGFloat, words: Bool) {
        for band in rows.bands where band.bottom >= rect.minY && band.top <= rect.maxY {
            let look = look(of: band, in: .result)
            if let fill = look.fill {
                fill.nsColor.setFill()
                NSRect(x: left, y: band.top, width: width, height: band.height).fill()
            }
            if let bar = look.bar {
                bar.nsColor.setFill()
                NSRect(x: left, y: band.top, width: MergeEditorMetrics.bar, height: band.height).fill()
            }
            if words, let word = look.word, let index = band.kind.change, model.changes.indices.contains(index) {
                drawResultWords(of: model.changes[index], in: band, color: word.fill)
            }
        }
    }

    /// The changed words of a waiting change in the result, which still holds its base lines there.
    private func drawResultWords(of change: MergeEditorModel.Change, in band: MergeEditorLayout.Band, color: NSColor) {
        let font = FilesFonts.code
        let left = change.canIgnore(.left)
        let right = change.canIgnore(.right)
        let taken = change.leftState == .taken || change.rightState == .taken
        color.setFill()
        for (offset, line) in band.lines.result.enumerated() where folded.starts.indices.contains(line) {
            let key = BaseWordsKey(line: change.baseRange.lowerBound + offset, left: left, right: right, taken: taken)
            let words = baseWords[key] ?? change.changedBaseWords(line: offset)
            baseWords[key] = words
            let top = band.top + CGFloat(offset) * MergeEditorMetrics.row + CodeTextView.centredBaseline - font.ascender
            for word in words {
                let range = NSRange(location: folded.starts[line] + word.lowerBound, length: word.count)
                for rect in textView.rects(for: range) {
                    NSRect(x: rect.minX, y: top, width: rect.width, height: font.ascender - font.descender).fill()
                }
            }
        }
    }

    private func look(of band: MergeEditorLayout.Band, in column: MergeEditorLayout.Column) -> Look {
        guard case .change(let index) = band.kind, model.changes.indices.contains(index) else { return .plain }
        let change = model.changes[index]
        switch column {
        case .left: return Self.look(of: change, on: .left)
        case .right: return Self.look(of: change, on: .right)
        case .result: return Self.resultLook(of: change, isCurrent: index == model.currentConflict)
        }
    }

    /// A side's column: marked while the side waits, dimmed once it is taken or ignored or the change is settled;
    /// unmarked where the side kept the base.
    private static func look(of change: MergeEditorModel.Change, on side: MergeEditorModel.Side) -> Look {
        guard change.kind.changes(side) else { return .plain }
        if change.isResolved || change.state(of: side) != .open { return .settled }
        return change.kind.isConflict ? .conflict : .pending
    }

    /// The result's column: green once a side is taken, even while the other side of a conflict waits; marked
    /// while nothing is taken and the change waits, the current conflict by the accent.
    private static func resultLook(of change: MergeEditorModel.Change, isCurrent: Bool) -> Look {
        if change.leftState == .taken || change.rightState == .taken { return .taken }
        guard change.isResolved else {
            guard change.kind.isConflict else { return .pending }
            return isCurrent ? .current : .conflict
        }
        return .plain
    }
}

/// Keeps the result's folded lines out of the code view's layout: TextKit 2 skips a paragraph its content
/// manager's delegate declines.
private nonisolated final class FoldedParagraphs: NSObject, NSTextContentStorageDelegate {
    /// The folded lines, zero-based.
    var hidden = IndexSet()
    /// UTF-16 offset where each line of the text starts.
    var starts: [Int] = [0]

    func textContentManager(
        _ textContentManager: NSTextContentManager,
        shouldEnumerate textElement: NSTextElement,
        options: NSTextContentManager.EnumerationOptions
    ) -> Bool {
        guard !hidden.isEmpty, let range = textElement.elementRange else { return true }
        let offset = textContentManager.offset(from: textContentManager.documentRange.location, to: range.location)
        var low = 0
        var high = starts.count
        while low < high {
            let middle = (low + high) / 2
            if starts[middle] <= offset { low = middle + 1 } else { high = middle }
        }
        return !hidden.contains(max(0, low - 1))
    }
}

// MARK: - Toolbar

/// The bar over the columns: ↑ ↓ through the conflicts, the non-conflicting changes of a side or both, the fold
/// of unchanged lines, and the counter at the right.
private final class MergeEditorToolbar: Surface {
    var onPrevious: (() -> Void)?
    var onNext: (() -> Void)?
    var onApplyNonConflicting: ((MergeEditorModel.Sides) -> Void)?
    var onToggleFold: (() -> Void)?
    private let previous = PathButton(path: FilesIcon.arrowUp, iconSize: MergeEditorMetrics.arrowIcon)
    private let next = PathButton(path: FilesIcon.arrowDown, iconSize: MergeEditorMetrics.arrowIcon)
    private let firstSeparator = Surface(background: Theme.Color.borderDivider)
    private let left = ToolButton(glyph: "»", title: "Left")
    private let all = ToolButton(glyph: "»«", title: "All")
    private let right = ToolButton(glyph: "«", title: "Right")
    private let secondSeparator = Surface(background: Theme.Color.borderDivider)
    private let fold = ChromeButton(icon: .expandAll, style: .statusIcon)
    private let dot = StatusDotView(.waiting, diameter: Metrics.dotMedium)
    private let summary = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.statusWaiting)

    init(left leftName: String, right rightName: String) {
        super.init()
        dividers = [.bottom]
        previous.color = Theme.Color.textMuted
        next.color = Theme.Color.textMuted
        previous.toolTip = "Previous conflict ⇧F7"
        next.toolTip = "Next conflict F7"
        previous.setAccessibilityLabel("Previous conflict")
        next.setAccessibilityLabel("Next conflict")
        left.toolTip = "Apply non-conflicting changes from the left (\(leftName))"
        all.toolTip = "Apply non-conflicting changes from both sides"
        right.toolTip = "Apply non-conflicting changes from the right (\(rightName))"
        fold.iconSize = MergeEditorMetrics.foldIcon
        previous.onPress = { [weak self] in self?.onPrevious?() }
        next.onPress = { [weak self] in self?.onNext?() }
        left.onPress = { [weak self] in self?.onApplyNonConflicting?(.left) }
        all.onPress = { [weak self] in self?.onApplyNonConflicting?(.both) }
        right.onPress = { [weak self] in self?.onApplyNonConflicting?(.right) }
        fold.onPress = { [weak self] in self?.onToggleFold?() }
        [previous, next, firstSeparator, left, all, right, secondSeparator, fold, dot, summary].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show(_ model: MergeEditorModel) {
        let fromLeft = model.openNonConflicting(.left)
        let fromRight = model.openNonConflicting(.right)
        left.isEnabled = fromLeft > 0
        right.isEnabled = fromRight > 0
        all.isEnabled = fromLeft + fromRight > 0
        let hasConflict = model.openConflictCount > 0
        previous.isEnabled = hasConflict
        next.isEnabled = hasConflict
        // The icon shows what a click does, as Expand all and Collapse all of a tree.
        fold.icon = model.isCollapsed ? .expandAll : .collapseAll
        fold.setAccessibilityLabel(model.isCollapsed ? "Expand unchanged" : "Collapse unchanged")
        let isDone = !model.hasUnaccepted
        dot.style = isDone ? .done : .waiting
        summary.stringValue = model.summary
        summary.color = isDone ? Theme.Color.textBody : Theme.Color.statusWaiting
        needsLayout = true
    }

    override func layout() {
        super.layout()
        typealias Dims = MergeEditorMetrics
        let height = bounds.height
        var x = Dims.toolbarPadding
        func put(_ view: NSView, width: CGFloat, height viewHeight: CGFloat) {
            view.frame = NSRect(x: x, y: ((height - viewHeight) / 2).rounded(), width: width, height: viewHeight)
            x += width + Dims.toolbarGap
        }
        put(previous, width: Dims.iconButton, height: Dims.iconButton)
        put(next, width: Dims.iconButton, height: Dims.iconButton)
        put(firstSeparator, width: 1, height: Dims.separatorHeight)
        for button in [left, all, right] {
            put(button, width: button.fittingWidth, height: Dims.toolButtonHeight)
        }
        put(secondSeparator, width: 1, height: Dims.separatorHeight)
        put(fold, width: Dims.iconButton, height: Dims.iconButton)
        let summaryWidth = summary.fittingWidth
        let summaryX = bounds.width - Dims.toolbarPadding - summaryWidth
        place(summary, x: summaryX, height: height, width: summaryWidth)
        let diameter = Metrics.dotMedium
        dot.frame = NSRect(
            x: summaryX - Dims.summaryGap - diameter,
            y: (height - diameter) / 2,
            width: diameter,
            height: diameter
        )
    }
}

// MARK: - Column titles

/// `fix-reattach workspace … read-only` over the left column, `Result fix-reattach after the merge` over the
/// middle one, `main target … read-only` over the right one.
private final class MergeEditorHeader: Surface {
    var columns = MergeEditorColumns(width: 0) {
        didSet { if columns.width != oldValue.width { needsLayout = true } }
    }
    private let titles: [Title]

    /// The labels over one column.
    private struct Title {
        var name: TextLabel
        var role: TextLabel
        var readOnly: TextLabel?
    }

    init(_ input: MergeEditorInput) {
        func title(_ name: String, _ role: String, readOnly: Bool) -> Title {
            Title(
                name: TextLabel(name, style: DesignTokens.Text.bodyStrong, color: Theme.Color.textPrimary),
                role: TextLabel(role, style: DesignTokens.Text.small, color: Theme.Color.textMuted),
                readOnly: readOnly
                    ? TextLabel("read-only", style: DesignTokens.Text.caption, color: Theme.Color.textMuted) : nil
            )
        }
        titles = [
            title(input.leftSide.name, input.leftSide.role, readOnly: true),
            title("Result", input.resultRole, readOnly: false),
            title(input.rightSide.name, input.rightSide.role, readOnly: true),
        ]
        super.init(background: Theme.Color.surfaceSidebar)
        dividers = [.bottom]
        for title in titles {
            [title.name, title.role].forEach(addSubview)
            if let readOnly = title.readOnly { addSubview(readOnly) }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layout() {
        super.layout()
        typealias Dims = MergeEditorMetrics
        let height = bounds.height
        for (column, title) in zip(MergeEditorLayout.Column.allCases, titles) {
            let span = columns.span(column)
            var end = span.x + span.width - Dims.headerRight
            if let readOnly = title.readOnly {
                let width = readOnly.fittingWidth
                place(readOnly, x: end - width, height: height, width: width)
                end -= width + Dims.headerGap
            }
            var x = span.x + Dims.headerLeft
            for label in [title.name, title.role] {
                let width = min(label.fittingWidth, max(0, end - x))
                place(label, x: x, height: height, width: width)
                x += width + Dims.headerGap - DesignTokens.Space.s4
            }
        }
    }
}

// MARK: - Controls

/// The folder after the title (`Sources/DrakkarState/Review`, `project root`) and the `synced file` tag.
private final class MergeEditorAccessory: FlippedView {
    private let folder: TextLabel
    private let syncedTag: Surface?
    private let tagLabel = TextLabel("synced file", style: DesignTokens.Text.caption, color: Theme.Color.textMuted)

    init(path: String, isSynced: Bool) {
        let directory = (path as NSString).deletingLastPathComponent
        folder = TextLabel(
            directory.isEmpty ? "project root" : directory,
            style: DesignTokens.Text.monoSmall,
            color: Theme.Color.textMuted
        )
        syncedTag = isSynced ? Surface(border: Theme.Color.borderControl, cornerRadius: DesignTokens.Radius.xs) : nil
        super.init(frame: .zero)
        addSubview(folder)
        if let tag = syncedTag {
            tag.addSubview(tagLabel)
            addSubview(tag)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private var tagWidth: CGFloat { tagLabel.fittingWidth + MergeEditorMetrics.tagPadding * 2 - DesignTokens.Space.s4 }

    override var fittingSize: NSSize {
        typealias Dims = MergeEditorMetrics
        let width = folder.fittingWidth + (syncedTag == nil ? 0 : Dims.accessoryGap - DesignTokens.Space.s4 + tagWidth)
        return NSSize(width: width, height: Dims.tagHeight)
    }

    override func layout() {
        super.layout()
        typealias Dims = MergeEditorMetrics
        let folderWidth = min(folder.fittingWidth, bounds.width)
        place(folder, x: 0, height: bounds.height, width: folderWidth)
        guard let tag = syncedTag else { return }
        let x = folderWidth + Dims.accessoryGap - DesignTokens.Space.s4
        tag.frame = NSRect(x: x, y: 0, width: max(0, min(tagWidth, bounds.width - x)), height: Dims.tagHeight)
        tag.place(
            tagLabel,
            x: Dims.tagPadding - DesignTokens.Space.s2,
            height: Dims.tagHeight,
            width: tagLabel.fittingWidth
        )
    }
}

/// `» Left` in the toolbar: a mono glyph and a word without a border, on a selected-surface square while hovered.
private final class ToolButton: NSControl {
    var onPress: (() -> Void)?
    private let glyph: String
    private let title: String
    private var hovering = false

    init(glyph: String, title: String) {
        self.glyph = glyph
        self.title = title
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    override var isEnabled: Bool {
        didSet {
            if !isEnabled { hovering = false }
            needsDisplay = true
            window?.invalidateCursorRects(for: self)
        }
    }

    private var glyphText: NSAttributedString {
        let color = isEnabled ? (hovering ? Theme.Color.textPrimary : Theme.Color.textMuted) : Theme.Color.textDisabled
        return NSAttributedString(
            string: glyph,
            attributes: [.font: MergeEditorFonts.glyph, .foregroundColor: color.nsColor]
        )
    }

    private var titleText: NSAttributedString {
        let color = isEnabled ? (hovering ? Theme.Color.textPrimary : Theme.Color.textBody) : Theme.Color.textDisabled
        return NSAttributedString(string: title, attributes: [.font: Typography.row, .foregroundColor: color.nsColor])
    }

    var fittingWidth: CGFloat {
        typealias Dims = MergeEditorMetrics
        return ceil(Dims.toolButtonPadding * 2 + glyphText.size().width + Dims.toolButtonGap + titleText.size().width)
    }

    override func draw(_ dirtyRect: NSRect) {
        typealias Dims = MergeEditorMetrics
        if isEnabled, hovering {
            Theme.Color.surfaceSelected.nsColor.setFill()
            let radius = CGFloat(DesignTokens.Radius.sm)
            NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
        }
        let glyph = glyphText
        let title = titleText
        let glyphSize = glyph.size()
        let titleSize = title.size()
        glyph.draw(at: NSPoint(x: Dims.toolButtonPadding, y: ((bounds.height - glyphSize.height) / 2).rounded()))
        title.draw(
            at: NSPoint(
                x: Dims.toolButtonPadding + glyphSize.width + Dims.toolButtonGap,
                y: ((bounds.height - titleSize.height) / 2).rounded()
            )
        )
    }

    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(
            NSTrackingArea(
                rect: .zero,
                options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                owner: self
            )
        )
        super.updateTrackingAreas()
    }

    override func mouseEntered(with event: NSEvent) {
        hovering = isEnabled
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        hovering = false
        needsDisplay = true
    }

    override func resetCursorRects() {
        if isEnabled { addPointingHand() }
    }

    override func mouseUp(with event: NSEvent) {
        if isEnabled, bounds.contains(convert(event.locationInWindow, from: nil)) { onPress?() }
    }

    override func accessibilityRole() -> NSAccessibility.Role? { .button }

    override func accessibilityLabel() -> String? { "\(glyph) \(title)" }

    override func accessibilityPerformPress() -> Bool {
        guard isEnabled else { return false }
        onPress?()
        return true
    }
}

/// `»`, `«` or `×` in a gutter: a glyph on an 18-point square, on a selected-surface one while hovered.
private final class GlyphButton: NSControl {
    var onPress: (() -> Void)?
    private let glyph: String
    private let isIgnore: Bool
    private var hovering = false

    init(_ glyph: String, isIgnore: Bool) {
        self.glyph = glyph
        self.isIgnore = isIgnore
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        if hovering {
            Theme.Color.surfaceSelected.nsColor.setFill()
            let radius = CGFloat(DesignTokens.Radius.xs)
            NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
        }
        let idle = isIgnore ? Theme.Color.textMuted : Theme.Color.textBody
        let text = NSAttributedString(
            string: glyph,
            attributes: [
                .font: isIgnore ? MergeEditorFonts.smallGlyph : MergeEditorFonts.glyph,
                .foregroundColor: (hovering ? Theme.Color.textPrimary : idle).nsColor,
            ]
        )
        let size = text.size()
        text.draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: ((bounds.height - size.height) / 2).rounded()))
    }

    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(
            NSTrackingArea(
                rect: .zero,
                options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                owner: self
            )
        )
        super.updateTrackingAreas()
    }

    override func mouseEntered(with event: NSEvent) {
        hovering = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        hovering = false
        needsDisplay = true
    }

    override func resetCursorRects() {
        addPointingHand()
    }

    // The code view under the gutter's edge must not take the click.
    override func mouseDown(with event: NSEvent) {}

    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onPress?() }
    }

    override func accessibilityRole() -> NSAccessibility.Role? { .button }

    override func accessibilityLabel() -> String? { toolTip }

    override func accessibilityPerformPress() -> Bool {
        onPress?()
        return true
    }
}

/// `┈┈┈┈ ⋯ 8 unchanged lines ┈┈┈┈` across the three columns where unchanged lines are folded; a click opens it.
private final class FoldStrip: NSControl {
    var onPress: (() -> Void)?
    private let count: Int
    private var hovering = false

    init(count: Int) {
        self.count = count
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        typealias Dims = MergeEditorMetrics
        Theme.Color.surfaceSidebar.nsColor.setFill()
        bounds.fill()
        let color = (hovering ? Theme.Color.textPrimary : Theme.Color.textMuted).nsColor
        let dashes = NSAttributedString(
            string: "┈┈┈┈",
            attributes: [.font: MergeEditorFonts.smallGlyph, .foregroundColor: color]
        )
        let words = NSAttributedString(
            string: "⋯ \(count) unchanged lines",
            attributes: [.font: DesignTokens.Text.Base.small.nsFont, .foregroundColor: color]
        )
        let dashWidth = dashes.size().width
        let wordsSize = words.size()
        var x = ((bounds.width - dashWidth * 2 - wordsSize.width - Dims.foldGap * 2) / 2).rounded()
        for part in [dashes, words, dashes] {
            let size = part.size()
            part.draw(at: NSPoint(x: x, y: ((bounds.height - size.height) / 2).rounded()))
            x += size.width + Dims.foldGap
        }
    }

    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(
            NSTrackingArea(
                rect: .zero,
                options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                owner: self
            )
        )
        super.updateTrackingAreas()
    }

    override func mouseEntered(with event: NSEvent) {
        hovering = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        hovering = false
        needsDisplay = true
    }

    override func resetCursorRects() {
        addPointingHand()
    }

    // The code view under the strip must not take the click.
    override func mouseDown(with event: NSEvent) {}

    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onPress?() }
    }

    override func accessibilityRole() -> NSAccessibility.Role? { .button }

    override func accessibilityLabel() -> String? { "Show \(count) unchanged lines" }

    override func accessibilityPerformPress() -> Bool {
        onPress?()
        return true
    }
}
