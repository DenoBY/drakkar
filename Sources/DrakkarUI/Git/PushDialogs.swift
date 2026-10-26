import AppKit
import DrakkarCore
import DrakkarState

/// Sizes of Push and Push rejected.
private enum PushMetrics {
    static let width = Scale.length(760)
    static let rejectedWidth = Scale.length(560)
    /// Commits and files side by side, at least this tall; 1 more for the divider under them.
    static let splitHeight = Scale.length(180)
    static let listWidth = Scale.length(340)
    static let listPadding = Scale.length(6)
    static let rowGap = Scale.length(2)
    static let listHeader = Scale.length(24)
    /// A commit row: two lines in `padding: 4px 8px`, at least 44 tall.
    static let commitRow = Scale.length(44)
    static let filesHeader = Scale.length(30)
    static let filesPadding = Scale.size(width: 6, height: 4)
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
    /// The outgoing commits and the files of the selected one.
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
            title: "Push",
            accessory: title,
            width: PushMetrics.width,
            body: body,
            hint: "⌘↵ push · ↑↓ commit · Esc close",
            buttons: [cancel, run],
            sizeKey: .push
        )
        dialog.requiresCommandForDefault = true
        dialog.onCancel = onCancel
        dialog.onDefault = onPush
        body.onRender = { [weak dialog] in
            let font = DesignTokens.Text.monoSmall.nsFont
            let files = GitText.count(store.totals.count, "file")
            let summary = NSMutableAttributedString(
                attributedString: GitFormat.text(
                    "\(GitText.count(store.outgoing.count, "commit")) · \(files) · ",
                    font,
                    Theme.Color.textMuted
                )
            )
            summary.append(
                GitFormat.counts(
                    additions: store.totalAdditions,
                    deletions: store.totalDeletions,
                    font: font
                )
            )
            title.show(
                branch: store.branch ?? "HEAD",
                arrow: store.target == nil ? nil : " → ",
                target: store.target,
                trailingSummary: store.outgoing.isEmpty ? nil : summary
            )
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
            title: "Push rejected",
            accessory: title,
            width: PushMetrics.rejectedWidth,
            body: body,
            hint: "⌘↵ update and push · Esc cancel",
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
    private let commitsHeader = TextLabel("", style: DesignTokens.Text.labelCaps, color: Theme.Color.textMuted)
    private let commitScroll = ChromeScrollView()
    /// The commit rows under the fixed COMMITS header; it takes the keyboard for ↑ and ↓.
    let commitList = CommitList()
    private var commitRows: [OutgoingCommitRow] = []
    private var shownSelection: String?
    private let files = Surface(background: Theme.Color.surfaceTerminal)
    private let filesHeader = Surface()
    private let filesHash = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.statusWaiting)
    private let filesCount = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    private let filesTotals = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    private let fileList = FlippedView()
    private let fileScroll = ChromeScrollView()
    private var fileRows: [CommitFileLine] = []
    private let message = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textMuted).wraps()
    private var loop: ObservationLoop?

    init(store: PushStore) {
        self.store = store
        super.init(frame: .zero)
        redirect.dividers = [.bottom]
        redirect.addSubview(redirectText)
        redirect.isHidden = true
        addSubview(redirect)
        split.dividers = [.bottom]
        commits.dividers = [.right]
        commits.addSubview(commitsHeader)
        commitScroll.drawsBackground = false
        commitScroll.hasVerticalScroller = true
        commitScroll.tracksContentWidth = true
        commitScroll.documentView = commitList
        commitList.addSubview(message)
        commitList.onStep = { [weak self] step in self?.step(step) }
        commitList.onResize = { [weak self] in self?.needsLayout = true }
        commits.addSubview(commitScroll)
        filesHeader.dividers = [.bottom]
        [filesHash, filesCount, filesTotals].forEach(filesHeader.addSubview)
        fileScroll.drawsBackground = false
        fileScroll.hasVerticalScroller = true
        fileScroll.autohidesScrollers = true
        fileScroll.documentView = fileList
        files.addSubview(filesHeader)
        files.addSubview(fileScroll)
        split.addSubview(commits)
        split.addSubview(files)
        addSubview(split)
        loop = ObservationLoop { [weak self] in self?.render() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private func render() {
        redirect.isHidden = store.redirect == nil
        redirectText.attributedStringValue = store.redirect.map(Self.redirectNote) ?? NSAttributedString()
        let header = NSMutableAttributedString(attributedString: GitFormat.caps("COMMITS"))
        header.append(
            GitFormat.text("  \(store.outgoing.count)", DesignTokens.Text.monoSmall.nsFont, Theme.Color.textMuted)
        )
        commitsHeader.attributedStringValue = header
        commitRows.forEach { $0.removeFromSuperview() }
        commitRows = store.outgoing.map { commit in
            let row = OutgoingCommitRow(commit: commit, isSelected: commit.hash == store.selectedHash)
            row.onClick = { [weak store] in store?.select(commit.hash) }
            commitList.addSubview(row)
            return row
        }
        message.stringValue = store.phase == .loading ? "Reading commits…" : (store.error ?? "")
        message.color = store.outgoing.isEmpty ? Theme.Color.textMuted : Theme.Color.statusError
        let selected = store.outgoing.first { $0.hash == store.selectedHash }
        let selectedFiles = selected.flatMap { store.files[$0.hash] } ?? []
        filesHash.stringValue = selected.map { GitText.short($0.hash) } ?? ""
        filesCount.stringValue = selected == nil ? "" : GitText.count(selectedFiles.count, "file")
        filesTotals.attributedStringValue =
            selected == nil
            ? NSAttributedString()
            : GitFormat.counts(
                additions: selectedFiles.reduce(0) { $0 + ($1.additions ?? 0) },
                deletions: selectedFiles.reduce(0) { $0 + ($1.deletions ?? 0) },
                font: DesignTokens.Text.monoSmall.nsFont
            )
        fileRows.forEach { $0.removeFromSuperview() }
        fileRows = selectedFiles.map { file in
            let row = CommitFileLine(file: file)
            fileList.addSubview(row)
            return row
        }
        onRender?()
        needsLayout = true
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

    /// Moves the selection `step` commits down the list, or up when negative.
    private func step(_ step: Int) {
        guard let index = store.outgoing.firstIndex(where: { $0.hash == store.selectedHash }) else { return }
        let next = min(max(index + step, 0), store.outgoing.count - 1)
        guard next != index else { return }
        store.select(store.outgoing[next].hash)
    }

    var fitsShorterHeight: Bool { true }

    /// The rows under the header: the list grows with the commits, the split never below its old height.
    private var listContentHeight: CGFloat {
        let rows = CGFloat(commitRows.count)
        return PushMetrics.rowGap + rows * (PushMetrics.commitRow + PushMetrics.rowGap) + PushMetrics.listPadding
    }

    private var listTop: CGFloat { PushMetrics.listPadding + PushMetrics.listHeader }

    func height(forWidth width: CGFloat) -> CGFloat {
        redirectHeight(width: width) + max(PushMetrics.splitHeight, listTop + listContentHeight) + 1
    }

    func shortestHeight(forWidth width: CGFloat) -> CGFloat {
        redirectHeight(width: width) + PushMetrics.splitHeight + 1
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
        let listWidth = DialogSizing.leadingPane(
            PushMetrics.listWidth,
            defaultWidth: PushMetrics.width,
            bodyWidth: bounds.width
        )
        commits.frame = NSRect(x: 0, y: 0, width: listWidth, height: height)
        let padding = PushMetrics.listPadding
        let inner = listWidth - padding * 2 - 1
        commits.place(
            commitsHeader,
            x: padding + DesignTokens.Space.s8,
            top: padding,
            height: PushMetrics.listHeader,
            width: inner
        )
        commitScroll.frame = NSRect(x: 0, y: listTop, width: listWidth - 1, height: height - listTop)
        // A scroller that takes room (a mouse attached) narrows the rows instead of covering them.
        let clipWidth = commitScroll.contentSize.width
        let rowWidth = clipWidth - padding * 2
        var y = PushMetrics.rowGap
        for row in commitRows {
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
        let filesWidth = bounds.width - listWidth
        files.frame = NSRect(x: listWidth, y: 0, width: filesWidth, height: height)
        let headerHeight = PushMetrics.filesHeader
        filesHeader.frame = NSRect(x: 0, y: 0, width: filesWidth, height: headerHeight)
        var x = DesignTokens.Space.s12
        filesHeader.place(filesHash, x: x, height: headerHeight - 1, width: filesHash.fittingWidth)
        x += filesHash.fittingWidth + DesignTokens.Space.s10 - DesignTokens.Space.s4
        filesHeader.place(filesCount, x: x, height: headerHeight - 1, width: filesCount.fittingWidth)
        filesHeader.place(
            filesTotals,
            x: filesWidth - DesignTokens.Space.s12 - filesTotals.fittingWidth,
            height: headerHeight - 1,
            width: filesTotals.fittingWidth
        )
        fileScroll.frame = NSRect(x: 0, y: headerHeight, width: filesWidth, height: height - headerHeight)
        let rowsPadding = PushMetrics.filesPadding
        var rowY = rowsPadding.height
        for row in fileRows {
            row.frame = NSRect(
                x: rowsPadding.width,
                y: rowY,
                width: filesWidth - rowsPadding.width * 2,
                height: GitMetrics.fileRow
            )
            rowY += GitMetrics.fileRow
        }
        fileList.frame = NSRect(x: 0, y: 0, width: filesWidth, height: rowY + rowsPadding.height)
    }

    /// Scrolls just enough to show the newly selected commit whole.
    private func revealSelection() {
        guard store.selectedHash != shownSelection else { return }
        shownSelection = store.selectedHash
        guard let index = store.outgoing.firstIndex(where: { $0.hash == store.selectedHash }),
            index < commitRows.count
        else { return }
        let row = commitRows[index].frame.insetBy(dx: 0, dy: -PushMetrics.rowGap)
        let clip = commitScroll.contentView
        var top = clip.bounds.minY
        if row.maxY > clip.bounds.maxY { top = row.maxY - clip.bounds.height }
        top = max(0, min(top, row.minY))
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

/// A commit of the Push list: subject over `hash · author · date`.
private final class OutgoingCommitRow: ClickableSurface {
    private let subject: TextLabel
    private let meta: TextLabel

    /// Lines of a commit row: subject 18 tall, meta 16, inside `padding: 4px 8px`.
    private static let subjectTop = Scale.length(5)
    private static let subjectHeight = Scale.length(18)
    private static let metaHeight = Scale.length(16)

    init(commit: Commit, isSelected: Bool) {
        subject = TextLabel(
            commit.subject,
            style: DesignTokens.Text.body,
            color: isSelected ? Theme.Color.textPrimary : Theme.Color.textBody
        )
        meta = TextLabel(
            "\(GitText.short(commit.hash)) · \(commit.author) · \(GitFormat.date(commit.date))",
            style: DesignTokens.Text.monoSmall,
            color: isSelected ? Theme.Color.textBody : Theme.Color.textMuted
        )
        super.init(background: isSelected ? Theme.Color.surfaceSelected : nil, cornerRadius: DesignTokens.Radius.sm)
        addSubview(subject)
        addSubview(meta)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layout() {
        super.layout()
        let width = bounds.width - DesignTokens.Space.s8 * 2
        place(subject, x: DesignTokens.Space.s8, top: Self.subjectTop, height: Self.subjectHeight, width: width)
        place(
            meta,
            x: DesignTokens.Space.s8,
            top: Self.subjectTop + Self.subjectHeight,
            height: Self.metaHeight,
            width: width
        )
    }
}

/// `session.py daemon  +18 −4`: one file of a commit, read-only.
package final class CommitFileLine: Surface {
    private let name: TextLabel
    private let folder: TextLabel
    private let counts = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)

    init(file: GitFileEntry) {
        name = GitColors.name(file.name, kind: file.kind, font: Typography.row)
        folder = TextLabel(file.folder, style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
        super.init(cornerRadius: DesignTokens.Radius.sm)
        counts.attributedStringValue = GitFormat.counts(
            additions: file.additions,
            deletions: file.deletions,
            font: DesignTokens.Text.monoSmall.nsFont
        )
        toolTip = [file.path, file.deletedHint].compactMap(\.self).joined(separator: "\n")
        [name, folder, counts].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override package func layout() {
        super.layout()
        let right = bounds.width - DesignTokens.Space.s8
        let countsWidth = counts.fittingWidth
        place(counts, x: right - countsWidth, height: bounds.height, width: countsWidth)
        var x = DesignTokens.Space.s8
        let nameWidth = min(name.fittingWidth, right - countsWidth - x - DesignTokens.Space.s8)
        place(name, x: x, height: bounds.height, width: nameWidth)
        x += nameWidth + DesignTokens.Space.s6 - DesignTokens.Space.s4
        place(folder, x: x, height: bounds.height, width: max(0, min(folder.fittingWidth, right - countsWidth - x)))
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
