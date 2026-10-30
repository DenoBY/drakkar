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
    private var hasRevealed = false
    /// The scrollers of the code's sideways offset, under the left, middle and right columns; they move together.
    private let offsetScrollers = MergeEditorLayout.Column.allCases.map { _ in
        // A scroller takes its direction from the frame it starts with.
        ChromeScroller(frame: NSRect(x: 0, y: 0, width: 100, height: 10))
    }
    private var isPointingAtScrollers = false
    /// True while the current conflict is brought into sight, which moves the caret and the code itself.
    private var isRevealing = false
    /// A range of the result its code view asked to bring into sight, waiting for the layout.
    private var pendingSight: NSRange?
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
        toolbar.onResolveSimple = { [weak self] in self?.perform { $0.resolveSimple() } }
        toolbar.onToggleFold = { [weak self] in
            guard let self else { return }
            model.isCollapsed.toggle()
            render()
        }
        canvas.onTake = { [weak self] side, index in self?.perform { $0.apply(side, at: index) } }
        canvas.onIgnore = { [weak self] side, index in self?.perform { $0.ignore(side, at: index) } }
        canvas.onUndoMerge = { [weak self] index in self?.perform { $0.undoMerge(at: index) } }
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
        textView.bringsIntoSight = { [weak self] request in self?.bringIntoSight(request) ?? false }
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

    /// Scrolls the current conflict's rows into sight, their first rows in every column at the anchor a quarter
    /// down, and the code back to the lines' start; puts the caret at the start of the conflict's first line in the
    /// result.
    private func revealCurrent() {
        guard let index = model.currentConflict, let top = canvas.resultTop(ofChange: index) else { return }
        let start = model.result.prefix(model.changes[index].resultRange.lowerBound)
            .reduce(0) { $0 + $1.utf16.count + 1 }
        isRevealing = true
        textView.setSelectedRange(NSRange(location: min(start, (textView.string as NSString).length), length: 0))
        isRevealing = false
        canvas.scroll(toOffset: 0)
        let clip = scroll.contentView
        let visible = clip.bounds
        guard top < visible.minY || top > visible.maxY - MergeEditorMetrics.row * 3,
            let offset = canvas.rows.offset(revealing: index, viewport: visible.height)
        else { return }
        clip.scroll(to: NSPoint(x: 0, y: offset))
        scroll.reflectScrolledClipView(clip)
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
        canvas.follow()
        // The code view is not the scroll view's document, so nothing else tells it to lay out what came into sight.
        textView.textLayoutManager?.textViewportLayoutController.layoutViewport()
    }

    // MARK: Scrolling the result

    /// Brings what the result's code view asks for into sight by the result's own rows.
    ///
    /// A range waits for the layout after the edit or move that asked: the rows may change with it.
    private func bringIntoSight(_ request: CodeTextView.SightRequest) -> Bool {
        switch request {
        case .range(let range):
            pendingSight = range
            needsLayout = true
            return true
        case .rect(let rect):
            return showResultRows(rect.minY..<rect.maxY)
        }
    }

    /// Scrolls the rows the least that brings `rows` of the result into sight; false when they are in sight.
    @discardableResult
    private func showResultRows(_ rows: Range<CGFloat>) -> Bool {
        let clip = scroll.contentView
        let visible = clip.bounds
        let offset = canvas.rows.offset(showing: rows, in: .result, from: visible.minY, viewport: visible.height)
        guard offset != visible.minY else { return false }
        clip.scroll(to: NSPoint(x: visible.minX, y: offset))
        scroll.reflectScrolledClipView(clip)
        return true
    }

    // MARK: Sideways

    @objc private func offsetScrollerMoved(_ scroller: NSScroller) {
        let page = canvas.columns.codeWidth(.result)
        switch scroller.hitPart {
        case .decrementPage: canvas.scroll(toOffset: canvas.offset - page)
        case .incrementPage: canvas.scroll(toOffset: canvas.offset + page)
        default: canvas.scroll(toOffset: scroller.doubleValue * canvas.maxOffset)
        }
    }

    /// Puts the scrollers' knobs where the offset is; with nothing to scroll they hide.
    private func placeOffsetKnobs() {
        let limit = canvas.maxOffset
        let columns = canvas.columns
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
        let columns = canvas.columns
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
        // A taller or shorter viewport moves the anchor the columns line up on.
        canvas.follow()
        if !hasRevealed, window != nil, content.height > 0 {
            hasRevealed = true
            revealCurrent()
        }
        if let range = pendingSight {
            pendingSight = nil
            canvas.layoutSubtreeIfNeeded()
            let caret = textView.caretFrame(at: range.location).map { $0.minY..<$0.maxY }
            if let rows = canvas.resultRows(of: range) ?? caret { showResultRows(rows) }
        }
    }
}

// MARK: - Canvas

/// The rows: the read-only columns drawn, the result a code view between them, each column's rows one under
/// another; the line numbers in the gutters, the gutters' buttons and each column's fold strips on top.
private final class MergeEditorCanvas: ClipWidthView {
    var onTake: ((MergeEditorModel.Side, Int) -> Void)?
    var onIgnore: ((MergeEditorModel.Side, Int) -> Void)?
    /// `×` on a conflict Resolve simple joined.
    var onUndoMerge: ((Int) -> Void)?
    var onExpand: ((Int) -> Void)?
    /// Runs when the code moves sideways.
    var onOffset: (() -> Void)?
    let textView = CodeTextView.make()
    /// How far the code of the three columns is scrolled sideways, one offset for all three.
    ///
    /// From 0 up to ``maxOffset``; line numbers, gutters, fold strips and the changes' fills and outlines stay.
    private(set) var offset: CGFloat = 0
    private(set) var rows: MergeEditorLayout
    private var model: MergeEditorModel
    private let colors: (left: [[SyntaxToken]], right: [[SyntaxToken]])
    private let renderer: DiffLineRenderer
    private var prepared: [PreparedKey: DiffLineRenderer.Line] = [:]
    /// Changed words of the base lines the result holds in waiting changes, by line, the sides still waiting and
    /// whether a side is taken.
    private var baseWords: [BaseWordsKey: [Range<Int>]] = [:]
    /// How each change paints, by its index.
    private var looks: [Look] = []
    /// The result's lines that differ from the base.
    private var markers: [Marker] = []
    private let folded = FoldedParagraphs()
    private var gutterRows: [GutterRow] = []
    /// `×` at the right of the result's column on the first row of each conflict Resolve simple joined, its top
    /// in the result's rows.
    private var undoButtons: [(button: IconButton, top: CGFloat)] = []
    private var strips: [PlacedStrip] = []
    /// How far down the canvas each column's rows are drawn from where its own layout puts them: the axis's offset
    /// less the column's own; 0 for every column while nothing is scrolled.
    private var shifts: [MergeEditorLayout.Column: CGFloat] = [:]
    /// The controls on each column's rows, moved down with them: the left gutter's buttons and the left column's fold
    /// strips, the result's `×` and strips, the right gutter's buttons and the right column's strips.
    private let controls = Dictionary(
        uniqueKeysWithValues: MergeEditorLayout.Column.allCases.map { ($0, RowControls()) }
    )
    private var spacingStyles: [CGFloat: NSParagraphStyle] = [:]
    /// The result's column: the code view inside, wider than it and moved left by the offset; the column's bounds
    /// start the result's shift above its top, which brings the code view down to its rows.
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
        /// How the line's changed words are marked; `nil` when they are not.
        var word: LineHighlight.Style?
    }

    private struct BaseWordsKey: Hashable {
        var line: Int
        var left: Bool
        var right: Bool
        var taken: Bool
    }

    /// The buttons of one change in the gutters, on the first row of each side, the tops in the side's rows.
    private struct GutterRow {
        var leftTop: CGFloat
        var rightTop: CGFloat
        var left: [IconButton]
        var right: [IconButton]

        func buttons(_ side: MergeEditorModel.Side) -> [IconButton] {
            side == .left ? left : right
        }

        func top(_ side: MergeEditorModel.Side) -> CGFloat {
            side == .left ? leftTop : rightTop
        }
    }

    /// A fold strip of a column, its top in the column's rows.
    private struct PlacedStrip {
        var strip: FoldStrip
        var column: MergeEditorLayout.Column
        var top: CGFloat
    }

    /// How a side of a change runs through its gutter.
    private enum Ribbon {
        /// The side waits: its rows, the result's and the bend between them filled.
        case open
        /// The side of a conflict still waiting after the other was taken: a faint fill, no strip where a column
        /// has no line.
        case pending
        /// Resolved: a dotted outline.
        case outline
    }

    /// How a change paints its rows: each side's ribbon, the fill of waiting rows by the change's type, the
    /// outline's colour and how its changed words are marked.
    private struct Look {
        /// The ribbon of each side; `nil` where the side kept the base, or was taken while the other waits.
        var left: Ribbon?
        var right: Ribbon?
        /// The fill of waiting rows: green added, blue modified, grey deleted, red a conflict, stronger the current.
        var fill: RGBA
        /// The fill of the result's rows; `nil` once the change is resolved.
        var resultFill: RGBA?
        /// Whether one side of a conflict is taken while the other waits.
        var isHalf: Bool
        /// The outline's colour over the code's background: the marker's tone, purple for a join.
        var outline: RGBA
        var word: LineHighlight.Style

        init(_ change: MergeEditorModel.Change, isCurrent: Bool) {
            func ribbon(_ side: MergeEditorModel.Side) -> Ribbon? {
                guard change.kind.changes(side) else { return nil }
                if let waiting = change.waitingSide { return waiting == side ? .pending : nil }
                return !change.isResolved && change.state(of: side) == .open ? .open : .outline
            }
            left = ribbon(.left)
            right = ribbon(.right)
            isHalf = change.waitingSide != nil
            let tone: RGBA
            switch change.type {
            case .added:
                fill = Theme.Color.mergeAddFill
                tone = Theme.Color.mergeMarkerAdd
            case .deleted:
                fill = Theme.Color.mergeDeleteFill
                tone = Theme.Color.mergeMarkerDelete
            case .modified:
                fill = Theme.Color.mergeChangeFill
                tone = Theme.Color.mergeMarkerChange
            case .conflict:
                fill = isCurrent ? Theme.Color.mergeConflictCurrentFill : Theme.Color.mergeConflictFill
                tone = Theme.Color.mergeMarkerConflict
            }
            resultFill = isHalf ? Theme.Color.mergeConflictPendingFill : change.isResolved ? nil : fill
            outline = (change.isMerged ? Theme.Color.mergeMarkerMerged : tone).over(Theme.Color.surfaceTerminal)
            word = change.kind.isConflict ? .conflictWord : .changeWord
        }

        func ribbon(_ side: MergeEditorModel.Side) -> Ribbon? {
            side == .left ? left : right
        }

        /// The fill of a side's rows: by type while the side waits, faint while it waits on the taken one.
        func fill(of side: MergeEditorModel.Side) -> RGBA? {
            switch ribbon(side) {
            case .open: fill
            case .pending: Theme.Color.mergeConflictPendingFill
            case .outline, nil: nil
            }
        }

        /// Whether the result's rows are filled in the gutter of `side`: its ribbon waits; in the left gutter, where
        /// the result's numbers are, also while a half-taken conflict waits on either side.
        func fillsResult(in side: MergeEditorModel.Side) -> Bool {
            switch ribbon(side) {
            case .open, .pending: true
            case .outline, nil: side == .left && isHalf
            }
        }

        /// What a side's rows get in its column.
        func paint(of side: MergeEditorModel.Side) -> RowPaint {
            RowPaint(
                fill: fill(of: side),
                strip: ribbon(side) == .open,
                outline: ribbon(side) == .outline ? outline : nil
            )
        }

        /// What the result's rows get in its column: the strip while a side waits by its type, the outline once a
        /// side is settled.
        var resultPaint: RowPaint {
            RowPaint(
                fill: resultFill,
                strip: left == .open || right == .open,
                outline: left == .outline || right == .outline ? outline : nil
            )
        }

        /// Whether the result's changed words are marked: the change waits and no side is taken.
        var marksResultWords: Bool { resultFill != nil && !isHalf }
    }

    /// What a change's rows get in one column.
    private struct RowPaint {
        /// The rows' fill; `nil` for none.
        var fill: RGBA?
        /// Whether a column with no line of the change gets a strip of the fill where its lines would go.
        var strip: Bool
        /// The dotted outline's colour; `nil` for none.
        var outline: RGBA?
    }

    /// A result line that differs from the base.
    private struct Marker {
        var line: Int
        var color: RGBA
        /// Whether the marker reaches a point above the line, over the outline of the change it starts.
        var rises: Bool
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
        restyle()
        textView.isHorizontallyResizable = false
        textView.isVerticallyResizable = false
        textView.autoresizingMask = []
        textView.clipsToBounds = true
        textView.textContainerInset = NSSize(width: MergeEditorMetrics.codePadding, height: 0)
        textView.textContentStorage?.delegate = folded
        textView.underlay = { [weak self] rect in self?.drawResultRows(in: rect) }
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
        for column in MergeEditorLayout.Column.allCases {
            controls[column].map(addSubview)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    var columns: MergeEditorColumns {
        MergeEditorColumns(width: bounds.width, maxNumber: max(model.left.count, model.result.count, model.right.count))
    }

    /// How far down the canvas a column's rows are drawn from where its own layout puts them.
    private func rowShift(_ column: MergeEditorLayout.Column) -> CGFloat {
        shifts[column] ?? 0
    }

    /// Where on the canvas the result's rows of a change start.
    func resultTop(ofChange index: Int) -> CGFloat? {
        rows.span(ofChange: index, in: .result).map { $0.lowerBound + rowShift(.result) }
    }

    /// Top and bottom of the result's lines that `range` of its text runs over, in the result's rows; `nil` when
    /// one of them is folded.
    func resultRows(of range: NSRange) -> Range<CGFloat>? {
        let layout = rows.column(.result)
        guard let top = layout.top(of: resultLine(at: range.location)),
            let bottom = layout.top(of: resultLine(at: NSMaxRange(range)))
        else { return nil }
        return top..<(bottom + MergeEditorMetrics.row)
    }

    /// The result's line holding a text offset.
    private func resultLine(at offset: Int) -> Int {
        let starts = folded.starts
        var low = 0
        var high = starts.count
        while high - low > 1 {
            let middle = (low + high) / 2
            if starts[middle] <= offset { low = middle } else { high = middle }
        }
        return low
    }

    /// Moves each column's rows to where the axis on screen puts them; when one moves, redraws the rows on screen
    /// and brings the result's code view and the controls along.
    func follow() {
        guard updateShifts() else { return }
        placeRows()
    }

    /// Works out each column's shift for the rows on screen and redraws them when one changed; false when none did.
    private func updateShifts() -> Bool {
        guard let clip = superview as? NSClipView else { return false }
        let visible = clip.bounds
        let scale = window?.backingScaleFactor ?? 2
        var wanted: [MergeEditorLayout.Column: CGFloat] = [:]
        for column in MergeEditorLayout.Column.allCases {
            let shift = visible.minY - rows.columnOffset(column, at: visible.minY, viewport: visible.height)
            // On whole pixels, so the code stays sharp.
            wanted[column] = (shift * scale).rounded() / scale
        }
        guard wanted != shifts else { return false }
        shifts = wanted
        // The rows drawn ahead of the scroll moved too.
        setNeedsDisplay(visibleRect.union(preparedContentRect))
        return true
    }

    /// Puts the result's code view and each column's controls on the column's rows.
    private func placeRows() {
        // The result's column moves what it shows, not the code view: TextKit 2 lays its viewport out anew, several
        // times slower, when the view itself moves.
        resultClip.setBoundsOrigin(NSPoint(x: 0, y: -rowShift(.result)))
        for (column, layer) in controls {
            layer.frame = NSRect(x: 0, y: rowShift(column), width: bounds.width, height: bounds.height)
        }
    }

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
        restyle()
        place(rows.resultPlacement())
        makeControls()
        needsLayout = true
        needsDisplay = true
        textView.needsDisplay = true
        resultPadding?.needsDisplay = true
    }

    /// Works out how each change paints and which of the result's lines carry a marker.
    private func restyle() {
        looks = model.changes.indices.map { Look(model.changes[$0], isCurrent: $0 == model.currentConflict) }
        let starts = Set(model.changes.compactMap { $0.resultRange.isEmpty ? nil : $0.resultRange.lowerBound })
        let lines = model.resultMarkers
        markers = lines.indices.compactMap { line in
            lines[line].map { marker in
                Marker(
                    line: line,
                    color: Self.color(of: marker),
                    rises: starts.contains(line) && (line == 0 || lines[line - 1] == nil)
                )
            }
        }
    }

    private static func color(of marker: MergeEditorModel.ResultMarker) -> RGBA {
        switch marker {
        case .merged: Theme.Color.mergeMarkerMerged
        case .changed: Theme.Color.mergeMarkerChange
        case .added: Theme.Color.mergeMarkerAdd
        }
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
        undoButtons.forEach { $0.button.removeFromSuperview() }
        gutterRows = []
        strips = []
        undoButtons = []
        let left = rows.column(.left).segments
        let result = rows.column(.result).segments
        let right = rows.column(.right).segments
        for (place, band) in rows.bands.enumerated() {
            guard let index = band.kind.change else { continue }
            gutterRows.append(gutterRow(for: index, leftTop: left[place].lowerBound, rightTop: right[place].lowerBound))
            guard model.changes[index].isMerged else { continue }
            let undo = IconButton(MergeIcon.ignore, idle: Theme.Color.textMuted, fillsOnHover: false)
            undo.toolTip = "Undo Resolve simple"
            undo.onPress = { [weak self] in self?.onUndoMerge?(index) }
            controls[.result]?.addSubview(undo)
            undoButtons.append((undo, result[place].lowerBound))
        }
        for column in MergeEditorLayout.Column.allCases {
            for fold in rows.column(column).strips {
                // The three strips of a run open the same lines: VoiceOver gets one.
                let strip = FoldStrip(count: fold.lines.count, isAccessible: column == .result)
                strip.onPress = { [weak self] in self?.onExpand?(fold.gap) }
                controls[column]?.addSubview(strip)
                strips.append(PlacedStrip(strip: strip, column: column, top: fold.top))
            }
        }
    }

    /// `× »` in the left gutter and `« ×` in the right one, for what each side can still do; the side a half-taken
    /// conflict waits on appends instead of `»` or `«`.
    private func gutterRow(for index: Int, leftTop: CGFloat, rightTop: CGFloat) -> GutterRow {
        let change = model.changes[index]
        func buttons(_ side: MergeEditorModel.Side) -> [IconButton] {
            var result: [IconButton] = []
            if change.canTake(side) {
                let appends = change.takeAppends(side)
                let icon =
                    switch side {
                    case .left: appends ? MergeIcon.appendLeft : MergeIcon.takeLeft
                    case .right: appends ? MergeIcon.appendRight : MergeIcon.takeRight
                    }
                let take = IconButton(icon)
                take.toolTip = appends ? "Append to Result" : "Accept into Result"
                take.onPress = { [weak self] in self?.onTake?(side, index) }
                result.append(take)
            }
            if change.canIgnore(side) {
                let ignore = IconButton(MergeIcon.ignore)
                ignore.toolTip = "Ignore"
                ignore.onPress = { [weak self] in self?.onIgnore?(side, index) }
                result.append(ignore)
            }
            return side == .left ? result.reversed() : result
        }
        let row = GutterRow(leftTop: leftTop, rightTop: rightTop, left: buttons(.left), right: buttons(.right))
        row.left.forEach { controls[.left]?.addSubview($0) }
        row.right.forEach { controls[.right]?.addSubview($0) }
        return row
    }

    override func layout() {
        super.layout()
        typealias Dims = MergeEditorMetrics
        let columns = columns
        // A new width or text may leave less room to scroll.
        setOffset(offset)
        // New rows or a new height on screen may move the columns.
        let moved = updateShifts()
        resultClip.frame = NSRect(
            x: columns.codeX(.result),
            y: 0,
            width: columns.codeWidth(.result),
            height: bounds.height
        )
        textView.frame = NSRect(x: -shift, y: 0, width: columns.codeWidth(.result) + maxOffset, height: bounds.height)
        // In the code view's rows, so the caret line's band and the changes' fills and outlines under it line up.
        resultPadding?.frame = NSRect(x: 0, y: 0, width: Dims.codePadding, height: bounds.height)
        resultPadding?.isHidden = shift == 0
        placeRows()
        if moved { textView.textLayoutManager?.textViewportLayoutController.layoutViewport() }
        // The controls ride on their column's rows: placed where the column's own layout puts the rows.
        let buttonTop = (Dims.row - Dims.rowButton) / 2
        for row in gutterRows {
            // Pressed against the side's numbers: the left buttons end where the slot ends, the right start there.
            for side in [MergeEditorModel.Side.left, .right] {
                let slot = columns.gutter(side).buttons
                let count = CGFloat(row.buttons(side).count)
                let total = count * Dims.rowButton + max(0, count - 1) * Dims.rowButtonGap
                var x = side == .left ? slot.upperBound - total : slot.lowerBound
                let y = row.top(side) + buttonTop
                for button in row.buttons(side) {
                    button.frame = NSRect(x: x, y: y, width: Dims.rowButton, height: Dims.rowButton)
                    x += Dims.rowButton + Dims.rowButtonGap
                }
            }
        }
        for placed in strips {
            placed.strip.frame = NSRect(
                x: columns.codeX(placed.column),
                y: placed.top,
                width: columns.codeWidth(placed.column),
                height: Dims.foldStrip
            )
        }
        // Over the result's column, not its code view: the code scrolls sideways under it.
        for (button, top) in undoButtons {
            button.frame = NSRect(
                x: columns.codeX(.result) + columns.codeWidth(.result) - Dims.undoInset - Dims.rowButton,
                y: top + buttonTop,
                width: Dims.rowButton,
                height: Dims.rowButton
            )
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
        let columns = columns
        let changes = changeRows(crossing: dirtyRect)
        drawGutters(changes, columns: columns, in: dirtyRect, context: context)
        drawMarkers(columns: columns, in: dirtyRect, context: context)
        drawRibbons(changes, columns: columns, context: context)
        drawSide(.left, columns: columns, in: dirtyRect, context: context)
        drawSide(.right, columns: columns, in: dirtyRect, context: context)
        for column in MergeEditorLayout.Column.allCases {
            drawNumbers(of: column, columns: columns, in: dirtyRect)
        }
    }

    /// A change's rows in each column, where the canvas draws them.
    private struct ChangeRows {
        var index: Int
        var left: Range<CGFloat>
        var result: Range<CGFloat>
        var right: Range<CGFloat>

        func of(_ side: MergeEditorModel.Side) -> Range<CGFloat> {
            side == .left ? left : right
        }
    }

    /// The changes with rows in some column near `rect`: a strip on a border just past it counts.
    private func changeRows(crossing rect: NSRect) -> [ChangeRows] {
        let segments = MergeEditorLayout.Column.allCases.map { column in
            (rows.column(column).segments, rowShift(column))
        }
        var changes: [ChangeRows] = []
        for (place, band) in rows.bands.enumerated() {
            guard let index = band.kind.change, looks.indices.contains(index) else { continue }
            let spans = segments.map { segments, shift in
                (segments[place].lowerBound + shift)..<(segments[place].upperBound + shift)
            }
            let top = spans.map(\.lowerBound).min() ?? 0
            let bottom = spans.map(\.upperBound).max() ?? 0
            let reach = MergeEditorMetrics.ribbonStrip
            guard bottom + reach >= rect.minY, top - reach <= rect.maxY else { continue }
            changes.append(ChangeRows(index: index, left: spans[0], result: spans[1], right: spans[2]))
        }
        return changes
    }

    /// The bands of the axis whose rows of `column` cross `rect`, each with the top and bottom of those rows
    /// `shift` down from the column's own layout; strips of folded lines left out.
    ///
    /// A strip or a dotted line on a border just past `rect` counts.
    private func bands(
        of column: MergeEditorLayout.Column,
        crossing rect: NSRect,
        shift: CGFloat
    ) -> [(band: MergeEditorLayout.Band, span: Range<CGFloat>)] {
        zip(rows.bands, rows.column(column).segments).compactMap { band, segment in
            if case .fold = band.kind { return nil }
            let span = (segment.lowerBound + shift)..<(segment.upperBound + shift)
            let reach = MergeEditorMetrics.ribbonStrip
            return span.upperBound + reach >= rect.minY && span.lowerBound - reach <= rect.maxY ? (band, span) : nil
        }
    }

    /// The gutters between the columns: a chrome band, the fills of waiting rows running through it, its edges
    /// wherever no fill reaches them.
    private func drawGutters(
        _ changes: [ChangeRows],
        columns: MergeEditorColumns,
        in rect: NSRect,
        context: CGContext
    ) {
        for side in [MergeEditorModel.Side.left, .right] {
            let gutter = columns.gutter(side)
            Theme.Color.surfaceChrome.nsColor.setFill()
            NSRect(
                x: gutter.span.lowerBound,
                y: rect.minY,
                width: gutter.span.upperBound - gutter.span.lowerBound,
                height: rect.height
            )
            .fill()
            let fills = changes.flatMap { gutterFills(of: $0, in: gutter, on: side) }
            for fill in fills {
                fill.color.nsColor.setFill()
                fill.rect.fill()
            }
            var edges: [CGRect] = []
            for x in [gutter.span.lowerBound, gutter.span.upperBound - 1] {
                let covered = fills.filter { $0.rect.minX <= x && $0.rect.maxX >= x + 1 }.map {
                    $0.rect.minY..<$0.rect.maxY
                }
                for part in MergeRibbon.uncovered(rect.minY..<rect.maxY, by: covered) {
                    edges.append(CGRect(x: x, y: part.lowerBound, width: 1, height: part.upperBound - part.lowerBound))
                }
            }
            context.setFillColor(Theme.Color.borderDivider.nsColor.cgColor)
            context.fill(edges)
        }
    }

    /// The fills of a change's rows in the gutter of `side`: the side's rows from its edge to the bend, the result's
    /// from the bend to its edge; where a waiting ribbon's column has no line, a strip on the border.
    private func gutterFills(
        of change: ChangeRows,
        in gutter: MergeEditorColumns.Gutter,
        on side: MergeEditorModel.Side
    ) -> [(rect: NSRect, color: RGBA)] {
        let look = looks[change.index]
        let opens = look.ribbon(side) == .open
        var fills: [(rect: NSRect, color: RGBA)] = []
        func add(_ rows: Range<CGFloat>, across x: Range<CGFloat>, _ color: RGBA) {
            if !rows.isEmpty {
                let width = x.upperBound - x.lowerBound
                fills.append((NSRect(x: x.lowerBound, y: rows.lowerBound, width: width, height: rows.length), color))
            } else if opens {
                fills.append((MergeRibbon.insertion(at: rows.lowerBound, across: x), color))
            }
        }
        if let fill = look.fill(of: side) { add(change.of(side), across: gutter.sideRows, fill) }
        if look.fillsResult(in: side), let fill = look.resultFill {
            add(change.result, across: gutter.resultRows, fill)
        }
        return fills
    }

    /// The bends of the gutters: a waiting ribbon filled between the side's rows and the result's, a resolved
    /// change's dotted edges.
    private func drawRibbons(_ changes: [ChangeRows], columns: MergeEditorColumns, context: CGContext) {
        for change in changes {
            let look = looks[change.index]
            for side in [MergeEditorModel.Side.left, .right] {
                guard let ribbon = look.ribbon(side) else { continue }
                let gutter = columns.gutter(side)
                // A ribbon runs left to right: from the side's rows to the result's in the left gutter, back in the
                // right one.
                let (start, end) = side == .left ? (change.left, change.result) : (change.result, change.right)
                switch ribbon {
                case .open, .pending:
                    guard let fill = look.fill(of: side) else { continue }
                    context.addPath(MergeRibbon.band(across: gutter.bend, from: start, to: end))
                    context.setFillColor(fill.nsColor.cgColor)
                    context.fillPath()
                case .outline:
                    var borders = [(start.lowerBound, end.lowerBound)]
                    if !start.isEmpty || !end.isEmpty { borders.append((start.upperBound, end.upperBound)) }
                    for (from, to) in borders {
                        let edge = MergeRibbon.edge(through: gutter.span, bend: gutter.bend, from: from, to: to)
                        drawEdge(edge, color: look.outline, context: context)
                    }
                }
            }
        }
    }

    /// One dotted edge of an outline through a gutter: dots on the grid over the flats, the S dashed in step.
    private func drawEdge(_ edge: MergeRibbon.Edge, color: RGBA, context: CGContext) {
        context.setFillColor(color.nsColor.cgColor)
        context.fill(edge.flats.flatMap { dots(across: $0.x, border: $0.border) })
        context.saveGState()
        context.addPath(edge.curve)
        context.setStrokeColor(color.nsColor.cgColor)
        context.setLineWidth(MergeEditorMetrics.dot)
        context.setLineDash(phase: edge.phase, lengths: edge.dashes)
        context.strokePath()
        context.restoreGState()
    }

    /// The dots of a dotted line in the point above the border `y`, on the canvas's grid across `x`, moved `offset`
    /// for a view whose x is not the canvas's.
    private func dots(across x: Range<CGFloat>, border y: CGFloat, offset: CGFloat = 0) -> [CGRect] {
        let size = MergeEditorMetrics.dot
        return MergeRibbon.dots(across: x).map { dot in
            CGRect(x: dot + offset, y: y - size, width: size, height: size)
        }
    }

    /// A change's rows across a column: their fill, a strip where the column has no line of a waiting change, the
    /// dotted outline on their borders.
    ///
    /// - Parameters:
    ///   - rows: Top and bottom of the change's rows, a point where the column has none.
    ///   - x: Where the column runs, in the view drawn in.
    ///   - canvasX: Where `x` starts on the canvas, which sets the grid of dots.
    ///   - paint: What the rows get.
    ///   - context: The context drawn in.
    private func drawRows(
        _ rows: Range<CGFloat>,
        across x: Range<CGFloat>,
        canvasX: CGFloat,
        paint: RowPaint,
        context: CGContext
    ) {
        if let fill = paint.fill {
            context.setFillColor(fill.nsColor.cgColor)
            if !rows.isEmpty {
                context.fill(CGRect(x: x.lowerBound, y: rows.lowerBound, width: x.length, height: rows.length))
            } else if paint.strip {
                context.fill(MergeRibbon.insertion(at: rows.lowerBound, across: x))
            }
        }
        guard let outline = paint.outline else { return }
        let offset = x.lowerBound - canvasX
        let span = canvasX..<(canvasX + x.length)
        let borders = rows.isEmpty ? [rows.lowerBound] : [rows.lowerBound, rows.upperBound]
        context.setFillColor(outline.nsColor.cgColor)
        context.fill(borders.flatMap { dots(across: span, border: $0, offset: offset) })
    }

    private func drawSide(
        _ side: MergeEditorModel.Side,
        columns: MergeEditorColumns,
        in rect: NSRect,
        context: CGContext
    ) {
        typealias Dims = MergeEditorMetrics
        let column: MergeEditorLayout.Column = side == .left ? .left : .right
        let codeX = columns.codeX(column)
        let codeWidth = columns.codeWidth(column)
        let textX = codeX + Dims.codePadding
        for (band, span) in bands(of: column, crossing: rect, shift: rowShift(column)) {
            let index = band.kind.change.flatMap { looks.indices.contains($0) ? $0 : nil }
            let look = index.map { looks[$0] }
            let fill = look?.fill(of: side)
            if let look {
                let across = codeX..<(codeX + codeWidth)
                drawRows(span, across: across, canvasX: codeX, paint: look.paint(of: side), context: context)
            }
            let lines = band.lines.of(column)
            for offset in Self.offsets(of: lines.count, from: span.lowerBound, crossing: rect) {
                let line = lines.lowerBound + offset
                let top = span.lowerBound + CGFloat(offset) * Dims.row
                let key = PreparedKey(side: side, line: line, word: fill == nil ? nil : look?.word)
                // The words only for a line not drawn before: rows redraw on every step while the columns part.
                let prepared =
                    self.prepared[key]
                    ?? prepare(key, words: index.map { model.changes[$0].changedWords(of: side, line: offset) } ?? [])
                context.saveGState()
                context.clip(to: CGRect(x: textX, y: top, width: max(0, codeX + codeWidth - textX), height: Dims.row))
                renderer.draw(
                    prepared,
                    x: textX - shift,
                    rowTop: top,
                    baseline: CodeTextView.centredBaseline,
                    in: context
                )
                context.restoreGState()
            }
        }
    }

    /// Which of `count` rows from `top` cross `rect`.
    private static func offsets(of count: Int, from top: CGFloat, crossing rect: NSRect) -> Range<Int> {
        let row = MergeEditorMetrics.row
        let first = max(0, Int(((rect.minY - top) / row).rounded(.down)))
        let last = min(count, Int(((rect.maxY - top) / row).rounded(.up)))
        return first..<max(first, last)
    }

    private func prepare(_ key: PreparedKey, words: [Range<Int>]) -> DiffLineRenderer.Line {
        let lines = key.side == .left ? model.left : model.right
        let tokens = key.side == .left ? colors.left : colors.right
        let line = renderer.line(
            lines.indices.contains(key.line) ? lines[key.line] : "",
            color: Theme.Color.textTerminal.nsColor,
            tokens: tokens.indices.contains(key.line) ? tokens[key.line] : [],
            highlights: key.word.map { style in words.map { LineHighlight(range: $0, style: style) } } ?? []
        )
        prepared[key] = line
        return line
    }

    /// The result's change markers in the left gutter, against its edge: one strip down lines in a row, reaching a
    /// point above a change's first line to meet its outline.
    private func drawMarkers(columns: MergeEditorColumns, in rect: NSRect, context: CGContext) {
        guard let strip = columns.gutter(.left).markerStrip else { return }
        let layout = rows.column(.result)
        let shift = rowShift(.result)
        for marker in markers {
            let rise = marker.rises ? MergeEditorMetrics.dot : 0
            guard let top = layout.top(of: marker.line).map({ $0 + shift - rise }) else { continue }
            let bottom = top + MergeEditorMetrics.row + rise
            guard bottom >= rect.minY, top <= rect.maxY else { continue }
            context.setFillColor(marker.color.nsColor.cgColor)
            context.fill(CGRect(x: strip.lowerBound, y: top, width: strip.length, height: bottom - top))
        }
    }

    /// A column's line numbers, centred in its column of a gutter on the column's rows; the current conflict's
    /// first line brighter and bold.
    private func drawNumbers(of column: MergeEditorLayout.Column, columns: MergeEditorColumns, in rect: NSRect) {
        typealias Dims = MergeEditorMetrics
        let slot = columns.numbers(of: column)
        let plain: [NSAttributedString.Key: Any] = [
            .font: MergeEditorFonts.number, .foregroundColor: Theme.Color.textFaint.nsColor,
        ]
        let current: [NSAttributedString.Key: Any] = [
            .font: MergeEditorFonts.currentNumber, .foregroundColor: Theme.Color.textPrimary.nsColor,
        ]
        let currentLine = currentConflictStart(in: column)
        for (band, span) in bands(of: column, crossing: rect, shift: rowShift(column)) {
            let lines = band.lines.of(column)
            for offset in Self.offsets(of: lines.count, from: span.lowerBound, crossing: rect) {
                let line = lines.lowerBound + offset
                let text = NSAttributedString(string: "\(line + 1)", attributes: line == currentLine ? current : plain)
                let size = text.size()
                text.draw(
                    at: NSPoint(
                        x: slot.lowerBound + ((slot.upperBound - slot.lowerBound - size.width) / 2).rounded(),
                        y: span.lowerBound + CGFloat(offset) * Dims.row + ((Dims.row - size.height) / 2).rounded()
                    )
                )
            }
        }
    }

    /// The current conflict's first line in a column; `nil` with no current conflict, or none of its lines there.
    private func currentConflictStart(in column: MergeEditorLayout.Column) -> Int? {
        guard let index = model.currentConflict, model.changes.indices.contains(index) else { return nil }
        let change = model.changes[index]
        let lines =
            switch column {
            case .left: change.leftRange
            case .result: change.resultRange
            case .right: change.rightRange
            }
        return lines.isEmpty ? nil : lines.lowerBound
    }

    /// The result's rows under its text, in the code view's coordinates, on the part of the view the column shows.
    private func drawResultRows(in rect: NSRect) {
        drawResultBands(in: rect, left: shift, width: resultClip.bounds.width, words: true)
    }

    /// The result's code padding, in the code view's rows: its background, the caret line's band and the rows'
    /// fills and outlines, without text or words.
    private func drawResultPadding(in rect: NSRect) {
        Theme.Color.surfaceTerminal.nsColor.setFill()
        rect.fill()
        if let band = textView.lineBand(at: textView.caretLineOffset) {
            Theme.Color.surfaceChrome.nsColor.setFill()
            NSRect(x: 0, y: band.minY, width: MergeEditorMetrics.codePadding, height: band.height).fill()
        }
        drawResultBands(in: rect, left: 0, width: MergeEditorMetrics.codePadding, words: false)
    }

    /// The fills, strips and outlines of the result's changes from `left`, `width` wide, where the column's left
    /// edge is `left`, in the code view's rows; with `words`, the changed words too.
    private func drawResultBands(in rect: NSRect, left: CGFloat, width: CGFloat, words: Bool) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let canvasX = columns.codeX(.result)
        for (band, span) in bands(of: .result, crossing: rect, shift: 0) {
            guard let index = band.kind.change, looks.indices.contains(index) else { continue }
            let look = looks[index]
            drawRows(span, across: left..<(left + width), canvasX: canvasX, paint: look.resultPaint, context: context)
            if words, look.marksResultWords {
                drawResultWords(of: model.changes[index], in: band, top: span.lowerBound, color: look.word.fill)
            }
        }
    }

    /// The changed words of a waiting change in the result, which still holds its base lines there from `top`.
    private func drawResultWords(
        of change: MergeEditorModel.Change,
        in band: MergeEditorLayout.Band,
        top: CGFloat,
        color: NSColor
    ) {
        let font = FilesFonts.code
        let left = change.canIgnore(.left)
        let right = change.canIgnore(.right)
        let taken = change.leftState == .taken || change.rightState == .taken
        color.setFill()
        for (offset, line) in band.lines.result.enumerated() where folded.starts.indices.contains(line) {
            let key = BaseWordsKey(line: change.baseRange.lowerBound + offset, left: left, right: right, taken: taken)
            let words = baseWords[key] ?? change.changedBaseWords(line: offset)
            baseWords[key] = words
            let wordTop = top + CGFloat(offset) * MergeEditorMetrics.row + CodeTextView.centredBaseline - font.ascender
            for word in words {
                let range = NSRange(location: folded.starts[line] + word.lowerBound, length: word.count)
                for rect in textView.rects(for: range) {
                    NSRect(x: rect.minX, y: wordTop, width: rect.width, height: font.ascender - font.descender).fill()
                }
            }
        }
    }
}

extension Range where Bound == CGFloat {
    /// How far the range runs.
    fileprivate var length: CGFloat { upperBound - lowerBound }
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

/// The bar over the columns: ↑ ↓ through the conflicts, the non-conflicting changes of a side or both, Resolve
/// simple, the fold of unchanged lines, and the counter at the right.
private final class MergeEditorToolbar: Surface {
    var onPrevious: (() -> Void)?
    var onNext: (() -> Void)?
    var onApplyNonConflicting: ((MergeEditorModel.Sides) -> Void)?
    var onResolveSimple: (() -> Void)?
    var onToggleFold: (() -> Void)?
    private let previous = PathButton(path: FilesIcon.arrowUp, iconSize: MergeEditorMetrics.arrowIcon)
    private let next = PathButton(path: FilesIcon.arrowDown, iconSize: MergeEditorMetrics.arrowIcon)
    private let firstSeparator = Surface(background: Theme.Color.borderDivider)
    private let left = ToolButton(.glyph("»"), title: "Left")
    private let all = ToolButton(.glyph("»«"), title: "All")
    private let right = ToolButton(.glyph("«"), title: "Right")
    private let secondSeparator = Surface(background: Theme.Color.borderDivider)
    private let resolveSimple = ToolButton(.icon(.magicWand), title: "Resolve simple")
    private let thirdSeparator = Surface(background: Theme.Color.borderDivider)
    private let fold = ChromeButton(icon: .expandAll, style: .statusIcon)
    private let dot = StatusDotView(.waiting, diameter: Metrics.dotMedium)
    private let summary = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.statusWaiting)

    init(left leftName: String, right rightName: String) {
        super.init()
        dividers = [.bottom]
        previous.color = Theme.Color.textMuted
        next.color = Theme.Color.textMuted
        previous.toolTip = "Previous conflict"
        next.toolTip = "Next conflict"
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
        resolveSimple.onPress = { [weak self] in self?.onResolveSimple?() }
        fold.onPress = { [weak self] in self?.onToggleFold?() }
        [
            previous, next, firstSeparator, left, all, right, secondSeparator, resolveSimple, thirdSeparator, fold,
            dot, summary,
        ]
        .forEach(addSubview)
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
        resolveSimple.isEnabled = model.simpleConflictCount > 0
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
        put(resolveSimple, width: resolveSimple.fittingWidth, height: Dims.toolButtonHeight)
        put(thirdSeparator, width: 1, height: Dims.separatorHeight)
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
    var columns = MergeEditorColumns(width: 0, maxNumber: 0) {
        didSet { if columns != oldValue { needsLayout = true } }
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
            let x = columns.codeX(column)
            var end = x + columns.codeWidth(column) - Dims.headerRight
            if let readOnly = title.readOnly {
                let width = readOnly.fittingWidth
                place(readOnly, x: end - width, height: height, width: width)
                end -= width + Dims.headerGap
            }
            var labelX = x + Dims.headerLeft
            for label in [title.name, title.role] {
                let width = min(label.fittingWidth, max(0, end - labelX))
                place(label, x: labelX, height: height, width: width)
                labelX += width + Dims.headerGap - DesignTokens.Space.s4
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

/// `» Left` in the toolbar: a mono glyph or an icon and a word without a border, on a selected-surface square while
/// hovered.
private final class ToolButton: NSControl {
    /// What stands before the word.
    enum Mark {
        case glyph(String)
        case icon(Icon)
    }

    var onPress: (() -> Void)?
    private let mark: Mark
    private let title: String
    private var hovering = false

    init(_ mark: Mark, title: String) {
        self.mark = mark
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

    private var markColor: RGBA {
        isEnabled ? (hovering ? Theme.Color.textPrimary : Theme.Color.textMuted) : Theme.Color.textDisabled
    }

    private func glyphText(_ glyph: String) -> NSAttributedString {
        NSAttributedString(
            string: glyph,
            attributes: [.font: MergeEditorFonts.glyph, .foregroundColor: markColor.nsColor]
        )
    }

    private var markWidth: CGFloat {
        switch mark {
        case .glyph(let glyph): glyphText(glyph).size().width
        case .icon: MergeEditorMetrics.toolIcon
        }
    }

    private var titleText: NSAttributedString {
        let color = isEnabled ? (hovering ? Theme.Color.textPrimary : Theme.Color.textBody) : Theme.Color.textDisabled
        return NSAttributedString(string: title, attributes: [.font: Typography.row, .foregroundColor: color.nsColor])
    }

    var fittingWidth: CGFloat {
        typealias Dims = MergeEditorMetrics
        return ceil(Dims.toolButtonPadding * 2 + markWidth + Dims.toolButtonGap + titleText.size().width)
    }

    override func draw(_ dirtyRect: NSRect) {
        typealias Dims = MergeEditorMetrics
        if isEnabled, hovering {
            Theme.Color.surfaceSelected.nsColor.setFill()
            let radius = CGFloat(DesignTokens.Radius.sm)
            NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
        }
        switch mark {
        case .glyph(let glyph):
            let text = glyphText(glyph)
            let size = text.size()
            text.draw(at: NSPoint(x: Dims.toolButtonPadding, y: ((bounds.height - size.height) / 2).rounded()))
        case .icon(let icon):
            let side = Dims.toolIcon
            let rect = NSRect(
                x: Dims.toolButtonPadding,
                y: ((bounds.height - side) / 2).rounded(),
                width: side,
                height: side
            )
            IconView.draw(icon, color: markColor, in: rect)
        }
        let title = titleText
        let titleSize = title.size()
        title.draw(
            at: NSPoint(
                x: Dims.toolButtonPadding + markWidth + Dims.toolButtonGap,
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

    override func accessibilityLabel() -> String? {
        switch mark {
        case .glyph(let glyph): "\(glyph) \(title)"
        case .icon: title
        }
    }

    override func accessibilityPerformPress() -> Bool {
        guard isEnabled else { return false }
        onPress?()
        return true
    }
}

/// The icons of the Merge… editor's buttons, as SVG paths on 14 points: `»` and `«`, `×`, and two nested right angles
/// of Append to Result, `┘┘` on the left side and `└└` on the right.
private enum MergeIcon {
    static let takeLeft = "M3.5 3.5L7 7L3.5 10.5M7.25 3.5L10.75 7L7.25 10.5"
    static let takeRight = "M10.5 3.5L7 7L10.5 10.5M6.75 3.5L3.25 7L6.75 10.5"
    static let appendLeft = "M10 3.5V10.5H3.5M7.75 3.5V8.25H3.5"
    static let appendRight = "M4 3.5V10.5H10.5M6.25 3.5V8.25H10.5"
    static let ignore = "M4.25 4.25L9.75 9.75M9.75 4.25L4.25 9.75"
    static let viewBox: CGFloat = 14
}

/// A stroked icon on an 18-point square: brighter and on a selected-surface square while hovered; `×` of a joined
/// conflict on the result's band only brightens.
private final class IconButton: NSControl {
    var onPress: (() -> Void)?
    private let icon: CGPath
    private let idle: RGBA
    private let fillsOnHover: Bool
    private var hovering = false

    init(_ icon: String, idle: RGBA = Theme.Color.textBody, fillsOnHover: Bool = true) {
        self.icon = SVGPath.path(icon)
        self.idle = idle
        self.fillsOnHover = fillsOnHover
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        if hovering, fillsOnHover {
            Theme.Color.surfaceSelected.nsColor.setFill()
            let radius = CGFloat(DesignTokens.Radius.xs)
            NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
        }
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let size = MergeEditorMetrics.rowIcon
        let scale = size / MergeIcon.viewBox
        context.saveGState()
        context.translateBy(x: (bounds.width - size) / 2, y: (bounds.height - size) / 2)
        context.scaleBy(x: scale, y: scale)
        context.addPath(icon)
        context.setStrokeColor((hovering ? Theme.Color.textPrimary : idle).nsColor.cgColor)
        context.setLineWidth(MergeEditorMetrics.rowIconStroke / scale)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.strokePath()
        context.restoreGState()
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

/// The controls riding on one column's rows, as tall and wide as the canvas; a click between them goes on to the rows
/// under it.
private final class RowControls: FlippedView {
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }
}

/// `┈┈┈┈ ⋯ 8 unchanged lines ┈┈┈┈` across a column where its unchanged lines are folded; a click opens it.
private final class FoldStrip: NSControl {
    var onPress: (() -> Void)?
    private let count: Int
    private let isAccessible: Bool
    private var hovering = false

    init(count: Int, isAccessible: Bool) {
        self.count = count
        self.isAccessible = isAccessible
        super.init(frame: .zero)
        // A narrow column cuts the words rather than letting them run over the gutters.
        clipsToBounds = true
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

    override func isAccessibilityElement() -> Bool { isAccessible }

    override func accessibilityRole() -> NSAccessibility.Role? { .button }

    override func accessibilityLabel() -> String? { "Show \(count) unchanged lines" }

    override func accessibilityPerformPress() -> Bool {
        onPress?()
        return true
    }
}
