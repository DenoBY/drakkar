import AppKit
import DrakkarCore
import DrakkarState

/// The editor between the title and the footer: the toolbar, the column titles and the rows.
final class MergeEditorBody: FlippedView, DialogBody, NSTextViewDelegate {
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
        ChromeScroller(frame: NSRect(x: 0, y: 0, width: 100, height: ScrollerMetrics.strip))
    }
    /// True while the current conflict is brought into sight, which moves the caret and the code itself.
    private var isRevealing = false
    /// A range of the result its code view asked to bring into sight, waiting for the layout.
    private var pendingSight: NSRange?
    private var isForwardingWheel = false
    /// The number columns' ends in the strip the rows stop above, so the columns reach the footer.
    private let gutterFoots = [MergeGutterFoot(), MergeGutterFoot()]

    var textView: CodeTextView { canvas.textView }

    init(_ input: MergeEditorInput) {
        model = MergeEditorModel(
            base: Self.lines(input.base),
            left: Self.lines(input.left),
            right: Self.lines(input.right)
        )
        // Taken before the text loads, so Undo does not step back over them.
        if input.takesNonConflicting { model.applyNonConflicting(.both) }
        language = SyntaxLanguage.forPath(input.path)
        toolbar = MergeEditorToolbar(left: input.leftSide.name, right: input.rightSide.name)
        header = MergeEditorHeader(input)
        canvas = MergeEditorCanvas(model, language: language)
        super.init(frame: .zero)
        scroll.drawsBackground = true
        scroll.backgroundColor = Theme.Color.surfaceTerminal.nsColor
        scroll.hasVerticalScroller = true
        scroll.documentView = canvas
        scroll.contentView.postsBoundsChangedNotifications = true
        footerLine.dividers = [.bottom]
        [toolbar, header, scroll, footerLine].forEach(addSubview)
        for scroller in offsetScrollers {
            scroller.target = self
            scroller.action = #selector(offsetScrollerMoved)
            addSubview(scroller)
        }
        gutterFoots.forEach { addSubview($0, positioned: .below, relativeTo: footerLine) }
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
        canvas.onOffset = { [weak self] in self?.placeOffsetKnobs() }
        canvas.onWheelOffset = { [weak self] in self?.offsetScrollers.forEach { $0.noteUserScrolled() } }
        canvas.onExpand = { [weak self] gap, opening in
            guard let self else { return }
            switch opening {
            case .whole: model.expand(gap: gap)
            case .step(let side): model.expand(gap: gap, side: side == .above ? .above : .below)
            }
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
        let (prefix, suffix) = SharedEnds.of(old, new)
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
        canvas.scroll(toOffset: scroller.doubleValue * canvas.maxOffset)
        offsetScrollers.forEach { $0.noteUserScrolled() }
    }

    /// Puts the scrollers' knobs where the offset is; with nothing to scroll they hide by themselves.
    private func placeOffsetKnobs() {
        let limit = canvas.maxOffset
        let columns = canvas.columns
        for (column, scroller) in zip(MergeEditorLayout.Column.allCases, offsetScrollers) {
            let shown = columns.codeWidth(column)
            scroller.knobProportion = shown + limit > 0 ? shown / (shown + limit) : 1
            scroller.doubleValue = limit > 0 ? canvas.offset / limit : 0
        }
    }

    // The wheel over a scroller goes on as over the rows under it. The scroll view may hand an event it has no
    // use for back up the chain, here: that one goes on up.
    override func scrollWheel(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard !isForwardingWheel, offsetScrollers.contains(where: { $0.isScrollable && $0.frame.contains(point) })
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
        canvas.setFrameSize(NSSize(width: scroll.contentSize.width, height: canvas.frame.height))
        // The sideways scrollers lie in this strip and take clicks there: the rows stop above it.
        let bottom = canvas.maxOffset > 0 ? ScrollerMetrics.strip : 0
        if scroll.clipInsets.bottom != bottom {
            scroll.clipInsets = NSEdgeInsets(top: 0, left: 0, bottom: bottom, right: 0)
        }
        let content = scroll.contentSize
        canvas.frame = NSRect(x: 0, y: 0, width: content.width, height: max(canvas.rows.height, content.height))
        let columns = canvas.columns
        header.columns = columns
        for (column, scroller) in zip(MergeEditorLayout.Column.allCases, offsetScrollers) {
            scroller.frame = NSRect(
                x: columns.codeX(column),
                y: scroll.frame.maxY - ScrollerMetrics.strip,
                // The last one stops at the vertical scroller.
                width: columns.codeWidth(column) - (column == .right ? ScrollerMetrics.strip : 0),
                height: ScrollerMetrics.strip
            )
        }
        for (side, foot) in zip([MergeEditorModel.Side.left, .right], gutterFoots) {
            let span = columns.gutter(side).span
            foot.isHidden = bottom == 0
            foot.frame = NSRect(
                x: span.lowerBound,
                y: scroll.frame.maxY - ScrollerMetrics.strip,
                width: span.upperBound - span.lowerBound,
                height: ScrollerMetrics.strip
            )
        }
        placeOffsetKnobs()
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

/// The end of a number column below the rows, the colour of the column.
final class MergeGutterFoot: Surface {
    init() {
        super.init(background: Theme.Color.surfaceChrome)
        dividers = [.left, .right]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }
}

/// What two texts share at their start and at their end, so only the middle is replaced.
enum SharedEnds {
    /// Counts the UTF-16 units `old` and `new` share at their start and at their end, never splitting a surrogate
    /// pair: half an emoji would go into the text as U+FFFD.
    static func of(_ old: [UInt16], _ new: [UInt16]) -> (prefix: Int, suffix: Int) {
        var prefix = 0
        while prefix < min(old.count, new.count), old[prefix] == new[prefix] { prefix += 1 }
        if prefix > 0, UTF16.isLeadSurrogate(new[prefix - 1]) { prefix -= 1 }
        var suffix = 0
        while suffix < min(old.count, new.count) - prefix, old[old.count - 1 - suffix] == new[new.count - 1 - suffix] {
            suffix += 1
        }
        if suffix > 0, UTF16.isTrailSurrogate(new[new.count - suffix]) { suffix -= 1 }
        return (prefix, suffix)
    }
}
