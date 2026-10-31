import AppKit
import DrakkarCore
import DrakkarState

/// Sizes of Push and Push rejected.
private enum PushMetrics {
    static let width = Scale.length(800)
    static let rejectedWidth = Scale.length(560)
    /// Commits and files side by side, at least this tall; 1 more for the divider under them.
    static let splitHeight = Scale.length(180)
    static let listWidth = Scale.length(340)
    /// The narrowest the commits get by a drag of their edge, and the narrowest they leave the files; not scaled,
    /// as the width dragged is not.
    static let listMinWidth: CGFloat = 240
    static let filesMinWidth: CGFloat = 360
    static let listPadding = Scale.length(6)
    static let rowGap = Scale.length(2)
    /// A row of the list: two lines in `padding: 4px 8px`, at least 44 tall.
    static let commitRow = Scale.length(44)
    static let filesHeader = Scale.length(30)
    /// The tree's room inside the files: `padding: 4px 6px 6px`, nothing on the right beside a legacy scroller.
    static let filesPadding = Scale.size(width: 6, height: 4)
    static let filesBottom = Scale.length(6)
    /// Push rejected: `padding: 14px 16px 0`, 12 between parts, incoming rows 28 in a `4px 10px` box.
    static let bodyTop = Scale.length(14)
    static let incomingRow = Scale.length(28)
    static let incomingPadding = Scale.size(width: 10, height: 4)
    static let hintLift = Scale.length(4)
    static let modeRow = Scale.length(26)
    /// The note of a push that skips the upstream: `padding: 8px 16px`, 18-point lines, a divider under it.
    static let redirectPadding = Scale.size(width: 16, height: 8)
    static let redirectLine = Scale.length(18)
}

/// Push… ⇧⌘K and, when the remote turns it down, Push rejected.
@MainActor
enum PushDialogs {
    /// The outgoing commits and the files of what is selected among them: all changes, one commit or several.
    ///
    /// - Returns: The window and the list of commits, which takes focus so that ↑ and ↓ pick a commit.
    static func push(
        store: PushStore,
        onPush: @escaping () -> Void,
        onCancel: @escaping () -> Void
    ) -> (dialog: DialogView, focus: NSView) {
        let body = PushBody(store: store)
        let title = BranchTitle()
        let cancel = ChromeButton("Cancel", style: .plain, onPress: onCancel)
        let run = ChromeButton("Push", style: .primary)
        run.onPress = onPush
        let dialog = DialogView(
            title: store.project.gitTitle("Push"),
            accessory: title,
            width: PushMetrics.width,
            body: body,
            hint: [.confirm("push"), .keys("↑↓", "commit"), .keys("⌘-click", "select"), .cancel],
            buttons: [cancel, run],
            sizeKey: .push
        )
        dialog.requiresCommandForDefault = true
        dialog.onCancel = onCancel
        dialog.onDefault = onPush
        body.onRender = { [weak dialog] in
            title.show(branch: store.branch ?? "HEAD", arrow: store.target == nil ? nil : " → ", target: store.target)
            let count = GitText.count(store.outgoing.count, "commit")
            run.title =
                store.phase == .pushing ? "Pushing…" : (store.force ? "Force push \(count)" : "Push \(count)")
            run.isEnabled = store.canPush
            // The note of a push that skips the upstream and the commits appear once loaded: the body grows.
            dialog?.bodyDidResize()
        }
        // The body rendered before it had this: a store read already shows in the title and on Push at once.
        body.onRender?()
        return (dialog, body.commitList)
    }

    /// The remote's new commits, the update mode, Update and push / Update only.
    static func rejected(
        store: PushStore,
        onUpdate: @escaping (_ andPush: Bool) -> Void,
        onCancel: @escaping () -> Void
    ) -> DialogView {
        let body = RejectedBody(store: store)
        let title = BranchTitle()
        title.show(branch: store.branch ?? "HEAD", arrow: " → ", target: store.target)
        let cancel = ChromeButton("Cancel", style: .plain, onPress: onCancel)
        let updateOnly = ChromeButton("Update only", style: .secondary) { onUpdate(false) }
        let updateAndPush = ChromeButton("Update and push", style: .primary)
        updateAndPush.onPress = { onUpdate(true) }
        let dialog = DialogView(
            title: store.project.gitTitle("Push rejected"),
            accessory: title,
            width: PushMetrics.rejectedWidth,
            body: body,
            hint: [.confirm("update and push"), .cancel],
            buttons: [cancel, updateOnly, updateAndPush],
            sizeKey: .pushRejected
        )
        dialog.requiresCommandForDefault = true
        dialog.onCancel = onCancel
        dialog.onDefault = { onUpdate(true) }
        body.onRender = { [weak dialog] in
            let busy = store.phase == .updating
            updateAndPush.isEnabled = !busy
            updateOnly.isEnabled = !busy
            updateAndPush.title = busy ? "Updating…" : "Update and push"
            dialog?.bodyDidResize()
        }
        return dialog
    }
}

// MARK: - Push

private final class PushBody: FlippedView, DialogBody {
    var onRender: (() -> Void)?
    private let store: PushStore
    private let redirect = Surface()
    private let redirectText = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textMuted).wraps()
    private let split = Surface()
    private let commits = Surface(background: Theme.Color.surfaceSidebar)
    private let commitScroll = ChromeScrollView()
    /// All changes and the commit rows; it keeps the keyboard for ↑ and ↓, a click on a row gives it back.
    let commitList = CommitList()
    /// All changes, then the commits newest first.
    private var listRows: [PushListRow] = []
    /// What ``listRows`` were made of.
    private var listedContent: ListContent?
    /// The selection the list was last scrolled to.
    private var shownSelection: PushStore.Selection?
    /// The edge between the commits and the files.
    private let handle = DividerHandle(.horizontal)
    /// Width the edge was dragged to, `nil` for the default, which grows with the dialog.
    private var wantedListWidth: Double?
    private var dragStart: CGFloat = 0
    private let files = Surface(background: Theme.Color.surfaceTerminal)
    private let filesHeader = Surface()
    private let filesWhat = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textBody)
    private let filesCount = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    private let filesTotals = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    /// Expand all and Collapse all at the end of the files' header.
    private let controls = TreeControls(locates: false)
    private let fileScroll = ChromeScrollView()
    private let fileList = PushFilesView()
    /// The selection whose files the tree shows: another one opens every folder again.
    private var treeSelection: PushStore.Selection?
    private let message = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textMuted).wraps()
    private var loop: ObservationLoop?

    /// What the rows of the list show besides the selection.
    private struct ListContent: Equatable {
        var commits: [Commit]
        var files: Int
        /// Whose commits show no author.
        var userName: String?
    }

    init(store: PushStore) {
        self.store = store
        super.init(frame: .zero)
        wantedListWidth = store.project.app?.pushCommitsWidth
        redirect.dividers = [.bottom]
        redirect.addSubview(redirectText)
        redirect.isHidden = true
        addSubview(redirect)
        split.dividers = [.bottom]
        commits.dividers = [.right]
        commitScroll.drawsBackground = false
        commitScroll.hasVerticalScroller = true
        commitScroll.tracksContentWidth = true
        commitScroll.documentView = commitList
        commitList.addSubview(message)
        commitList.onStep = { [weak store] step in store?.step(by: step) }
        commitList.onResize = { [weak self] in self?.needsLayout = true }
        commits.addSubview(commitScroll)
        filesHeader.dividers = [.bottom]
        [filesWhat, filesCount, filesTotals, controls].forEach(filesHeader.addSubview)
        let tree = fileList.tree
        controls.onExpandAll = { tree.expandAll() }
        controls.onCollapseAll = { tree.collapseAll() }
        tree.onFoldsChange = { [weak controls] folds in controls?.update(folds) }
        fileScroll.drawsBackground = false
        fileScroll.hasVerticalScroller = true
        fileScroll.autohidesScrollers = true
        fileScroll.tracksContentWidth = true
        fileScroll.documentView = fileList
        files.addSubview(filesHeader)
        files.addSubview(fileScroll)
        split.addSubview(commits)
        split.addSubview(files)
        split.addSubview(handle)
        addSubview(split)
        setUpHandle()
        loop = ObservationLoop { [weak self] in self?.render() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private func setUpHandle() {
        handle.onBegin = { [weak self] in
            guard let self else { return }
            dragStart = commits.frame.width
        }
        handle.onDrag = { [weak self] offset in
            guard let self else { return }
            wantedListWidth = Double(dragStart + offset)
            needsLayout = true
        }
        handle.onEnd = { [weak self] in
            guard let self else { return }
            let width = Double(listWidth)
            wantedListWidth = width
            store.project.app?.resizePushCommits(to: width)
        }
        handle.onReset = { [weak self] in
            guard let self else { return }
            wantedListWidth = nil
            store.project.app?.resizePushCommits(to: nil)
            needsLayout = true
        }
    }

    private func render() {
        redirect.isHidden = store.redirect == nil
        redirectText.attributedStringValue = store.redirect.map(Self.redirectNote) ?? NSAttributedString()
        renderList()
        message.stringValue = store.phase == .loading ? "Reading commits…" : (store.error ?? "")
        message.color = store.outgoing.isEmpty ? Theme.Color.textMuted : Theme.Color.statusError
        renderFiles()
        onRender?()
        needsLayout = true
    }

    /// All changes, then a row per commit; nothing while there are no commits to push.
    ///
    /// The rows are made again only for other commits: another selection lights other rows, as making 240 rows
    /// took longer than a key repeat.
    private func renderList() {
        let content = ListContent(
            commits: store.outgoing,
            files: store.totals.count,
            userName: store.userName
        )
        if content != listedContent {
            listedContent = content
            buildList()
        }
        for (index, row) in listRows.enumerated() {
            row.isSelected =
                index == 0 ? store.selection == .allChanges : store.selection.contains(store.outgoing[index - 1].hash)
        }
    }

    private func buildList() {
        listRows.forEach { $0.removeFromSuperview() }
        listRows = []
        guard !store.outgoing.isEmpty else { return }
        let all = PushListRow(
            title: "All changes",
            meta: "\(GitText.count(store.outgoing.count, "commit")) · \(GitText.count(store.totals.count, "file"))"
        )
        all.onPick = { [weak self] _ in self?.pick { $0.selectAllChanges() } }
        listRows.append(all)
        for commit in store.outgoing {
            let author = store.showsAuthor(of: commit) ? " · \(commit.author)" : ""
            let row = PushListRow(
                title: commit.subject,
                meta: "\(GitText.short(commit.hash))\(author) · \(GitFormat.date(commit.date))"
            )
            row.onPick = { [weak self] keys in
                self?.pick { store in
                    if keys.contains(.command) {
                        store.toggle(commit.hash)
                    } else if keys.contains(.shift) {
                        store.extendSelection(to: commit.hash)
                    } else {
                        store.select(commit.hash)
                    }
                }
            }
            listRows.append(row)
        }
        listRows.forEach(commitList.addSubview)
    }

    /// Selects as a click on a row asks, and gives the list the keyboard back.
    private func pick(_ selecting: (PushStore) -> Void) {
        selecting(store)
        window?.makeFirstResponder(commitList)
    }

    /// The files' header, `9c49719`, `All changes` or `3 commits` with the count of files and lines, and the tree.
    private func renderFiles() {
        let shown = store.selectedFiles
        let hasCommits = !store.outgoing.isEmpty
        switch store.selection {
        case .allChanges:
            filesWhat.stringValue = "All changes"
            filesWhat.color = Theme.Color.textBody
        case .commits(let hashes) where hashes.count == 1:
            filesWhat.stringValue = hashes.first.map(GitText.short) ?? ""
            filesWhat.color = Theme.Color.statusWaiting
        case .commits(let hashes):
            filesWhat.stringValue = GitText.count(hashes.count, "commit")
            filesWhat.color = Theme.Color.textBody
        }
        filesWhat.isHidden = !hasCommits
        filesCount.stringValue = hasCommits ? GitText.count(shown.count, "file") : ""
        filesTotals.attributedStringValue =
            hasCommits
            ? GitFormat.counts(
                additions: shown.reduce(0) { $0 + ($1.additions ?? 0) },
                deletions: shown.reduce(0) { $0 + ($1.deletions ?? 0) },
                font: DesignTokens.Text.monoSmall.nsFont
            )
            : NSAttributedString()
        controls.isHidden = !hasCommits
        let otherSelection = treeSelection != store.selection
        treeSelection = store.selection
        // Every folder opens again for another selection: the folds are not kept.
        fileList.tree.show(shown.map(ReviewFile.init), selected: nil, resetFolds: otherSelection)
        if otherSelection { fileList.scroll(.zero) }
    }

    /// `feature tracks origin/develop; this push goes to origin/feature`, the names in mono.
    private static func redirectNote(_ redirect: PushRedirect) -> NSAttributedString {
        let plain = DesignTokens.Text.small.nsFont
        let mono = DesignTokens.Text.monoSmall.nsFont.withSize(DesignTokens.Text.small.size)
        let note = NSMutableAttributedString()
        func name(_ text: String) { note.append(GitFormat.text(text, mono, Theme.Color.textBody)) }
        func words(_ text: String) { note.append(GitFormat.text(text, plain, Theme.Color.textMuted)) }
        name(redirect.branch)
        words(" tracks ")
        name(redirect.upstream)
        words("; this push goes to ")
        name(redirect.destination)
        if redirect.setsUpstream { words(" and makes it the upstream") }
        return note
    }

    /// Height of the note above the commits, with its divider; 0 without one.
    private func redirectHeight(width: CGFloat) -> CGFloat {
        guard store.redirect != nil else { return 0 }
        let padding = PushMetrics.redirectPadding
        return padding.height * 2 + textHeight(width: width - padding.width * 2) + 1
    }

    private func textHeight(width: CGFloat) -> CGFloat {
        max(PushMetrics.redirectLine, redirectText.fittingHeight(width: width))
    }

    var fitsShorterHeight: Bool { true }

    /// The list's rows in its padding: the list grows with the commits, the split never below its old height.
    private var listContentHeight: CGFloat {
        let rows = CGFloat(listRows.count)
        return PushMetrics.listPadding * 2 + rows * (PushMetrics.commitRow + PushMetrics.rowGap)
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        redirectHeight(width: width) + max(PushMetrics.splitHeight, listContentHeight) + 1
    }

    func shortestHeight(forWidth width: CGFloat) -> CGFloat {
        redirectHeight(width: width) + PushMetrics.splitHeight + 1
    }

    /// Width of the commits: the one dragged to within limits, else the default share of the dialog.
    private var listWidth: CGFloat {
        guard let wantedListWidth else {
            return DialogSizing.leadingPane(
                PushMetrics.listWidth,
                defaultWidth: PushMetrics.width,
                bodyWidth: bounds.width
            )
        }
        return DialogSizing.draggedPane(
            CGFloat(wantedListWidth),
            minimum: PushMetrics.listMinWidth,
            trailingMinimum: PushMetrics.filesMinWidth,
            bodyWidth: bounds.width
        )
    }

    /// Places the note at the top; returns where the commits start.
    private func layoutRedirect() -> CGFloat {
        let top = redirectHeight(width: bounds.width)
        redirect.frame = NSRect(x: 0, y: 0, width: bounds.width, height: top)
        let padding = PushMetrics.redirectPadding
        let textWidth = bounds.width - padding.width * 2
        let lines = textHeight(width: textWidth)
        let text = redirectText.fittingHeight(width: textWidth)
        // One line sits in the middle of its 18 points, as with a CSS line-height.
        redirectText.frame = NSRect(
            x: padding.width,
            y: padding.height + (lines - text) / 2,
            width: textWidth,
            height: text
        )
        return top
    }

    override func layout() {
        super.layout()
        let top = layoutRedirect()
        let height = max(0, bounds.height - top - 1)
        split.frame = NSRect(x: 0, y: top, width: bounds.width, height: height + 1)
        let listWidth = listWidth
        commits.frame = NSRect(x: 0, y: 0, width: listWidth, height: height)
        let thickness = Metrics.resizeHandleThickness
        // Over the divider at the commits' right edge, above both sides.
        handle.frame = NSRect(x: listWidth - (thickness + 1) / 2, y: 0, width: thickness, height: height)
        layoutList(width: listWidth, height: height)
        layoutFiles(x: listWidth, height: height)
    }

    private func layoutList(width listWidth: CGFloat, height: CGFloat) {
        let padding = PushMetrics.listPadding
        commitScroll.frame = NSRect(x: 0, y: 0, width: listWidth - 1, height: height)
        // A scroller that takes room (a mouse attached) narrows the rows instead of covering them.
        let clipWidth = commitScroll.contentSize.width
        let rowWidth = clipWidth - padding * 2
        var y = padding
        for row in listRows {
            row.frame = NSRect(x: padding, y: y, width: rowWidth, height: PushMetrics.commitRow)
            y += PushMetrics.commitRow + PushMetrics.rowGap
        }
        let messageHeight = message.fittingHeight(width: rowWidth - DesignTokens.Space.s8 * 2)
        message.frame = NSRect(
            x: padding + DesignTokens.Space.s8,
            y: y,
            width: rowWidth - DesignTokens.Space.s8 * 2,
            height: messageHeight
        )
        commitList.frame = NSRect(
            x: 0,
            y: 0,
            width: clipWidth,
            height: max(commitScroll.contentSize.height, y + messageHeight + padding)
        )
        revealSelection()
    }

    private func layoutFiles(x: CGFloat, height: CGFloat) {
        let filesWidth = bounds.width - x
        files.frame = NSRect(x: x, y: 0, width: filesWidth, height: height)
        let headerHeight = PushMetrics.filesHeader
        let lineHeight = headerHeight - 1
        filesHeader.frame = NSRect(x: 0, y: 0, width: filesWidth, height: headerHeight)
        let gap = DesignTokens.Space.s10 - DesignTokens.Space.s4
        var left = DesignTokens.Space.s12
        filesHeader.place(filesWhat, x: left, height: lineHeight, width: filesWhat.fittingWidth)
        left += filesWhat.fittingWidth + gap
        filesHeader.place(filesCount, x: left, height: lineHeight, width: filesCount.fittingWidth)
        // The lines follow the count of files: right-aligned they stood short of the column of the files'
        // counts, the buttons being in its way.
        left += filesCount.fittingWidth + gap
        filesHeader.place(filesTotals, x: left, height: lineHeight, width: filesTotals.fittingWidth)
        // The buttons pad themselves: they reach 6 points into the header's padding.
        let controlsWidth = controls.width
        let controlsX = filesWidth - DesignTokens.Space.s6 - controlsWidth
        let button = TreeControlsMetrics.button
        controls.frame = NSRect(x: controlsX, y: (lineHeight - button) / 2, width: controlsWidth, height: button)
        fileScroll.frame = NSRect(x: 0, y: headerHeight, width: filesWidth, height: max(0, height - headerHeight))
        // A legacy scroller takes its own room; an overlay one or none leaves the rows the full width.
        let scrollerShown = fileScroll.verticalScroller.map { !$0.isHidden } ?? false
        fileList.besideScroller = fileScroll.scrollerStyle == .legacy && scrollerShown
        fileList.resize(width: fileScroll.contentSize.width)
    }

    /// Scrolls just enough to show the row of a new selection whole: All changes, or the commit clicked or
    /// stepped to last.
    private func revealSelection() {
        guard store.selection != shownSelection else { return }
        shownSelection = store.selection
        let index =
            store.selection == .allChanges
            ? 0 : store.outgoing.firstIndex { $0.hash == store.anchor }.map { $0 + 1 }
        guard let index, index < listRows.count else { return }
        let row = listRows[index].frame.insetBy(dx: 0, dy: -PushMetrics.rowGap)
        let clip = commitScroll.contentView
        var top = clip.bounds.minY
        if row.maxY > clip.bounds.maxY { top = row.maxY - clip.bounds.height }
        // All changes, the first row, brings the list's top padding with it.
        top = index == 0 ? 0 : max(0, min(top, row.minY))
        guard top != clip.bounds.minY else { return }
        clip.scroll(to: NSPoint(x: 0, y: top))
        commitScroll.reflectScrolledClipView(clip)
    }
}

/// The rows of the Push list; ↑ and ↓ move the selection while it has the keyboard.
private final class CommitList: FlippedView, ClipWidthDocument {
    /// Runs with -1 for ↑ and 1 for ↓.
    var onStep: ((Int) -> Void)?
    /// Runs when the clip view narrows or widens after the dialog laid the rows out, as when the
    /// scroller starts taking room: the dialog lays them out again.
    var onResize: (() -> Void)?

    private enum Key {
        static let down: UInt16 = 125
        static let up: UInt16 = 126
    }

    override var acceptsFirstResponder: Bool { true }

    func resize(width: CGFloat) {
        setFrameSize(NSSize(width: width, height: frame.height))
        onResize?()
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case Key.down: onStep?(1)
        case Key.up: onStep?(-1)
        default: super.keyDown(with: event)
        }
    }
}

/// A row of the Push list, All changes or a commit: a title over a mono line, `9c49719 · Today 12:00` for a
/// commit of yours, `9c49719 · Alex · Today 12:00` for someone else's.
private final class PushListRow: ClickableSurface {
    /// Runs on a click that ends inside, with the modifier keys held as it ends: ⌘ adds or removes the commit,
    /// ⇧ selects the range to it.
    var onPick: ((NSEvent.ModifierFlags) -> Void)?
    private let title: TextLabel
    private let meta: TextLabel

    /// Lines of a row: title 18 tall, meta 16, inside `padding: 4px 8px`.
    private static let titleTop = Scale.length(5)
    private static let titleHeight = Scale.length(18)
    private static let metaHeight = Scale.length(16)

    /// Lit as the selection: a fill, a brighter title and meta.
    var isSelected = false {
        didSet {
            guard isSelected != oldValue else { return }
            light()
        }
    }

    init(title text: String, meta line: String) {
        title = TextLabel(text, style: DesignTokens.Text.body, color: Theme.Color.textBody)
        meta = TextLabel(line, style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
        super.init(background: nil, cornerRadius: DesignTokens.Radius.sm)
        addSubview(title)
        addSubview(meta)
    }

    private func light() {
        title.color = isSelected ? Theme.Color.textPrimary : Theme.Color.textBody
        meta.color = isSelected ? Theme.Color.textBody : Theme.Color.textMuted
        background = isSelected ? Theme.Color.surfaceSelected : nil
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func resetCursorRects() {
        addPointingHand()
    }

    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onPick?(event.modifierFlags) }
    }

    override func accessibilityPerformPress() -> Bool {
        onPick?([])
        return onPick != nil
    }

    override func layout() {
        super.layout()
        let width = bounds.width - DesignTokens.Space.s8 * 2
        place(title, x: DesignTokens.Space.s8, top: Self.titleTop, height: Self.titleHeight, width: width)
        place(
            meta,
            x: DesignTokens.Space.s8,
            top: Self.titleTop + Self.titleHeight,
            height: Self.metaHeight,
            width: width
        )
    }
}

/// The files of the selection as a tree in the files' padding; a click folds a folder and leaves the keyboard
/// with the commits.
private final class PushFilesView: FlippedView, ClipWidthDocument {
    let tree = ChangedFilesTree()

    override init(frame: NSRect) {
        super.init(frame: frame)
        tree.takesKeyboard = false
        addSubview(tree)
        tree.onResize = { [weak self] in
            guard let self else { return }
            resize(width: frame.width)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// True while a legacy scroller stands right of the files, which keeps the rows clear of it itself.
    var besideScroller = false

    func resize(width: CGFloat) {
        let padding = PushMetrics.filesPadding
        // Beside a scroller the counts keep clear of it by the rows' own room; without one they keep the
        // padding from the dialog's edge, as on the left.
        let right = besideScroller ? 0 : padding.width
        tree.resize(width: max(0, width - padding.width - right))
        tree.setFrameOrigin(NSPoint(x: padding.width, y: padding.height))
        setFrameSize(NSSize(width: width, height: padding.height + tree.frame.height + PushMetrics.filesBottom))
    }
}

// MARK: - Push rejected

private final class RejectedBody: FlippedView, DialogBody {
    var onRender: (() -> Void)?
    private let store: PushStore
    private let intro = TextLabel("", style: DesignTokens.Text.body, color: Theme.Color.textBody).wraps()
    private let box = Surface(
        background: Theme.Color.surfaceTerminal,
        border: Theme.Color.borderDivider,
        cornerRadius: DesignTokens.Radius.md
    )
    private var incomingRows: [IncomingCommitRow] = []
    private let updateBy = TextLabel("Update by", font: Typography.row, color: Theme.Color.textBody)
    private let modes = SegmentedControl([Segment("Merge"), Segment("Rebase")], selectedIndex: 0, compact: true)
    private let asIn = TextLabel("as in Update project", style: DesignTokens.Text.small, color: Theme.Color.textMuted)
    private let hint = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textMuted).wraps()
    private let error = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.statusError).wraps()
    private var loop: ObservationLoop?

    init(store: PushStore) {
        self.store = store
        super.init(frame: .zero)
        modes.selectedIndex = store.updateMode == .merge ? 0 : 1
        modes.onChange = { [weak store] index in store?.updateMode = index == 0 ? .merge : .rebase }
        incomingRows = store.incoming.map(IncomingCommitRow.init(commit:))
        incomingRows.forEach(box.addSubview)
        [intro, box, updateBy, modes, asIn, hint, error].forEach(addSubview)
        loop = ObservationLoop { [weak self] in self?.render() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private func render() {
        let branch = store.branch ?? "HEAD"
        let target = store.target ?? "The remote"
        intro.stringValue =
            "\(target) has \(GitText.count(store.incoming.count, "new commit")) that \(branch) doesn’t have. "
            + "Nothing was pushed."
        let mine = GitText.count(store.outgoing.count, "commit")
        let how =
            store.updateMode == .rebase
            ? "Update and push puts your \(mine) on top of \(target), then pushes them."
            : "Update and push merges \(target) into \(branch), then pushes your \(mine) with the merge commit."
        let uncommitted = store.uncommittedCount
        hint.stringValue =
            how
            + (uncommitted > 0
                ? " Uncommitted changes in \(branch) (\(GitText.count(uncommitted, "file"))) are stashed first and put back after."
                : "")
        error.stringValue = store.error ?? ""
        onRender?()
        needsLayout = true
    }

    private func parts(width: CGFloat) -> [(NSView, CGFloat)] {
        let inner = width - DesignTokens.Space.s16 * 2
        var result: [(NSView, CGFloat)] = [
            (intro, intro.fittingHeight(width: inner)),
            (box, PushMetrics.incomingPadding.height * 2 + CGFloat(incomingRows.count) * PushMetrics.incomingRow),
            (modes, PushMetrics.modeRow),
            (hint, hint.fittingHeight(width: inner)),
        ]
        if store.error != nil { result.append((error, error.fittingHeight(width: inner))) }
        return result
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        let parts = parts(width: width)
        let gaps = DesignTokens.Space.s12 * CGFloat(parts.count - 1) - PushMetrics.hintLift
        return PushMetrics.bodyTop + parts.reduce(0) { $0 + $1.1 } + gaps
    }

    override func layout() {
        super.layout()
        let x = DesignTokens.Space.s16
        let inner = bounds.width - x * 2
        var y = PushMetrics.bodyTop
        let spare = spareHeight
        for (view, needed) in parts(width: bounds.width) {
            // The incoming commits take the room of a taller window.
            let height = view === box ? needed + spare : needed
            if view === hint { y -= PushMetrics.hintLift }
            if view === modes {
                place(updateBy, x: x, top: y, height: height, width: updateBy.fittingWidth)
                var modesX = x + updateBy.fittingWidth + DesignTokens.Space.s10 - DesignTokens.Space.s4
                let size = modes.fittingSize
                modes.frame = NSRect(
                    x: modesX,
                    y: y + (height - size.height) / 2,
                    width: size.width,
                    height: size.height
                )
                modesX += size.width + DesignTokens.Space.s10
                place(asIn, x: modesX, top: y, height: height, width: asIn.fittingWidth)
            } else {
                view.frame = NSRect(x: x, y: y, width: inner, height: height)
            }
            y += height + DesignTokens.Space.s12
        }
        let padding = PushMetrics.incomingPadding
        for (index, row) in incomingRows.enumerated() {
            row.frame = NSRect(
                x: padding.width,
                y: padding.height + CGFloat(index) * PushMetrics.incomingRow,
                width: inner - padding.width * 2,
                height: PushMetrics.incomingRow
            )
        }
    }
}

/// `e91b2c4  fix(ci): cache GhosttyKit between runs  anna · Today 16:40`.
private final class IncomingCommitRow: FlippedView {
    private let hashLabel: TextLabel
    private let subject: TextLabel
    private let meta: TextLabel

    init(commit: Commit) {
        hashLabel = TextLabel(
            GitText.short(commit.hash),
            style: DesignTokens.Text.monoSmall,
            color: Theme.Color.textMuted
        )
        subject = TextLabel(commit.subject, font: Typography.row, color: Theme.Color.textBody)
        meta = TextLabel(
            "\(commit.author) · \(GitFormat.date(commit.date))",
            style: DesignTokens.Text.monoSmall,
            color: Theme.Color.textMuted
        )
        super.init(frame: .zero)
        [hashLabel, subject, meta].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layout() {
        super.layout()
        let gap = DesignTokens.Space.s10 - DesignTokens.Space.s4
        place(hashLabel, x: 0, height: bounds.height, width: hashLabel.fittingWidth)
        let metaWidth = meta.fittingWidth
        place(meta, x: bounds.width - metaWidth, height: bounds.height, width: metaWidth)
        let x = hashLabel.fittingWidth + gap
        place(subject, x: x, height: bounds.height, width: max(0, bounds.width - metaWidth - gap - x))
    }
}
