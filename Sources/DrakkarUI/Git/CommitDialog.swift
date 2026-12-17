import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// Sizes of the Commit window and its first-commit variant.
private enum CommitMetrics {
    static let width = Scale.length(920)
    static let firstCommitWidth = Scale.length(820)
    /// Files and diff side by side; 1 more for the divider under them.
    static let splitHeight = Scale.length(300)
    static let firstCommitSplitHeight = Scale.length(240)
    /// The shortest the files and the diff get in a short window: the diff's header and a few rows.
    static let splitMinHeight = Scale.length(120)
    static let listWidth = Scale.length(320)
    /// Space around the file tree: `padding: 6px`.
    static let listInset: CGFloat = DesignTokens.Space.s6
    static let diffHeader: CGFloat = DesignTokens.Size.s30
    /// The message box: `padding: 12px 16px 0`, text inset `8px 10px`, 100 tall (72 for a first commit).
    static let messageTop: CGFloat = DesignTokens.Space.s12
    static let messageHeight = Scale.length(100)
    static let firstCommitMessageHeight = Scale.length(72)
    /// The shortest the message gets in a short window: two lines.
    static let messageMinHeight = Scale.length(56)
    /// A taller window gives the message a quarter of the extra height, up to this.
    static let messageMaxHeight = Scale.length(180)
    static let messageInset = Scale.size(width: 10, height: 8)
    static let messageLineHeight: CGFloat = DesignTokens.Size.s20
    /// Text sits a point higher in its 20-point line than centring puts it.
    static let baselineNudge: CGFloat = 1
    static let gap: CGFloat = DesignTokens.Space.s6
    static let amendRow: CGFloat = DesignTokens.Size.s26
    /// The note under Amend: `margin: -2px 0 0 22px`, a 7-point dot 5 down, 18-point lines.
    static let noteIndent: CGFloat = DesignTokens.Space.s22
    static let noteLift: CGFloat = DesignTokens.Space.s2
    static let noteDot: CGFloat = 7
    static let noteDotTop: CGFloat = DesignTokens.Space.s5
    static let errorTop: CGFloat = DesignTokens.Space.s6
}

/// How the Commit window shares its room between the files, the diff and the message, at its default size
/// or one the user dragged it to.
package struct CommitLayout: Equatable {
    /// Height of the files and the diff side by side, without the divider under them.
    package var splitHeight: CGFloat
    /// Height of the message box.
    package var messageHeight: CGFloat
    /// Width of the file tree, with its divider; the diff takes the rest.
    package var listWidth: CGFloat

    /// The shares for a body `width` wide and `spare` points taller than it asks for.
    ///
    /// The message gets a quarter of the spare height, up to 180 points tall, the files and the diff the
    /// rest. A body shorter than it asks for takes the lack from both by what each can give, down to their
    /// shortest; the tree keeps its share of the default width, at most 480 points.
    ///
    /// - Parameters:
    ///   - width: The body's width.
    ///   - spare: Height beyond the body's own, 0 at the default size, below 0 in a short window.
    ///   - isFirstCommit: The first-commit variant, narrower and shorter by default.
    package init(width: CGFloat, spare: CGFloat, isFirstCommit: Bool) {
        let split = isFirstCommit ? CommitMetrics.firstCommitSplitHeight : CommitMetrics.splitHeight
        let message = isFirstCommit ? CommitMetrics.firstCommitMessageHeight : CommitMetrics.messageHeight
        if spare < 0 {
            let room = Self.shrinkRoom(isFirstCommit: isFirstCommit)
            let taken = min(-spare, room.split + room.message)
            let total = room.split + room.message
            let fromMessage = total > 0 ? (taken * room.message / total).rounded() : 0
            splitHeight = split - (taken - fromMessage)
            messageHeight = message - fromMessage
        } else {
            let messageExtra = min((spare / 4).rounded(), max(0, CommitMetrics.messageMaxHeight - message))
            splitHeight = split + spare - messageExtra
            messageHeight = message + messageExtra
        }
        listWidth = DialogSizing.leadingPane(
            CommitMetrics.listWidth,
            defaultWidth: isFirstCommit ? CommitMetrics.firstCommitWidth : CommitMetrics.width,
            bodyWidth: width
        )
    }
}

extension CommitLayout {
    /// How much the files with the diff and the message can each give up in a short window.
    static func shrinkRoom(isFirstCommit: Bool) -> (split: CGFloat, message: CGFloat) {
        let split = isFirstCommit ? CommitMetrics.firstCommitSplitHeight : CommitMetrics.splitHeight
        let message = isFirstCommit ? CommitMetrics.firstCommitMessageHeight : CommitMetrics.messageHeight
        return (max(0, split - CommitMetrics.splitMinHeight), max(0, message - CommitMetrics.messageMinHeight))
    }
}

/// The Commit window ⌘K: a tree of files with checkboxes, the selected file's diff, the message and Amend.
@MainActor
enum CommitDialog {
    /// Builds the window for a loaded store.
    ///
    /// - Parameters:
    ///   - store: The loaded model.
    ///   - onDone: Runs after a commit (`true`) or when the window closes without one; `push`
    ///     asks for the Push window next.
    /// - Returns: The window and the message field, which takes focus.
    static func make(
        store: CommitStore,
        onDone: @escaping (_ committed: Bool, _ push: Bool) -> Void
    ) -> (dialog: DialogView, focus: NSView) {
        let body = CommitBody(store: store)
        let title = BranchTitle()
        let cancel = ChromeButton("Cancel", style: .plain)
        let push = ChromeButton("Commit and push…", style: .secondary)
        let commit = ChromeButton("Commit", style: .primary)
        let canPush = store.canPush && !store.isFirstCommit
        let hint: [DialogHint] =
            [.confirm("commit")] + (canPush ? [.keys("⌥⌘↵", "commit and push")] : []) + [.keys("⇥", "files"), .cancel]
        let dialog = DialogView(
            title: "Commit to",
            accessory: title,
            width: store.isFirstCommit ? CommitMetrics.firstCommitWidth : CommitMetrics.width,
            body: body,
            hint: hint,
            buttons: canPush ? [cancel, push, commit] : [cancel, commit],
            sizeKey: .commit
        )
        dialog.requiresCommandForDefault = true
        if !store.isFirstCommit, store.project?.workspaces.isEmpty == false {
            title.onPick = { [weak title] in
                guard let title else { return }
                showCopyMenu(store: store, from: title)
            }
        }
        var finished = false
        let finish: (Bool, Bool) -> Void = { [weak dialog] committed, andPush in
            guard !finished else { return }
            finished = true
            dialog?.close()
            onDone(committed, andPush)
        }
        var isCommitting = false
        let run: (Bool) -> Void = { andPush in
            guard store.canCommit, !isCommitting else { return }
            isCommitting = true
            Task {
                let committed = await store.commit()
                isCommitting = false
                if committed { finish(true, andPush) }
            }
        }
        let cancelUnlessCommitting = unlessCommitting(
            store,
            isStarting: { isCommitting },
            cancel: { finish(false, false) }
        )
        cancel.onPress = cancelUnlessCommitting
        dialog.onCancel = cancelUnlessCommitting
        body.onResolve = { [weak dialog] path in
            // A text conflict opens Merge… over the window; any other kind opens Resolve conflict there.
            Task {
                guard store.opensMerge(path) else {
                    guard let pick = await store.openConflict(path), let window = dialog?.window else { return }
                    ResolveConflictDialog.show(pick, in: window) { choice in
                        Task { await store.resolveConflict(pick, choosing: choice) }
                    }
                    return
                }
                guard let merge = await store.openMerge(path), let window = dialog?.window else { return }
                MergeEditor.show(
                    MergeEditorInput(merge),
                    in: window,
                    onApply: { text in Task { await store.applyMerge(merge, text: text) } },
                    onCancel: {}
                )
            }
        }
        body.onAbort = { [weak dialog] operation, changes in
            guard let window = dialog?.window else { return }
            OperationAbortQuestion.ask(operation, changes: changes, in: window) {
                Task { await store.abortOperation(operation) }
            }
        }
        body.onSkip = { [weak dialog] operation, changes in
            guard let window = dialog?.window else { return }
            OperationSkipQuestion.ask(operation, changes: changes, in: window) {
                Task { await store.skipOperation(operation) }
            }
        }
        commit.onPress = { run(false) }
        push.onPress = { run(true) }
        dialog.onDefault = {
            // ⌥⌘↵ reaches the dialog as its ⌘↵; the option key picks Commit and push.
            let option = NSApp.currentEvent?.modifierFlags.contains(.option) ?? false
            run(option && canPush)
        }
        body.onResize = { [weak dialog] in dialog?.bodyDidResize() }
        body.onRender = { [weak dialog] in
            let included = store.included.count
            let files = GitText.count(included, "file")
            let summary = NSMutableAttributedString(
                attributedString: GitFormat.text(
                    "\(files) · ",
                    DesignTokens.Text.monoSmall.nsFont,
                    Theme.Color.textMuted
                )
            )
            summary.append(
                GitFormat.counts(
                    additions: store.includedAdditions,
                    deletions: store.includedDeletions,
                    font: DesignTokens.Text.monoSmall.nsFont
                )
            )
            title.show(branch: store.branch, summary: summary, trailing: store.isFirstCommit ? "first commit" : nil)
            push.toolTip = store.operation.map(OperationText.commitHint)
            commit.title = commitTitle(store, files: files)
            commit.isEnabled = store.canCommit
            // One way to finish a merge or rebase: Continue in the bar above.
            commit.toolTip = store.operation.map(OperationText.commitHint)
            push.title =
                store.isAmending
                ? (store.lastCommitIsPushed ? "Amend and force push…" : "Amend and push…") : "Commit and push…"
            push.isEnabled = store.canCommit
            cancel.isEnabled = store.phase != .committing
            dialog?.needsLayout = true
        }
        // The body's first render ran before `onRender` was set: without this the title has no branch and the
        // buttons stay on until the store changes.
        body.renderNow()
        return (dialog, body.firstField)
    }

    /// `cancel`, doing nothing while a commit runs: `git commit` (pre-commit hooks take seconds) finishes the window
    /// with its own result. `isStarting` covers the commit asked for whose task has not run yet.
    private static func unlessCommitting(
        _ store: CommitStore,
        isStarting: @escaping () -> Bool,
        cancel: @escaping () -> Void
    ) -> () -> Void {
        {
            guard !isStarting(), store.phase != .committing else { return }
            cancel()
        }
    }

    /// The copies to commit in, under the branch in the title; picking one reads its changes.
    private static func showCopyMenu(store: CommitStore, from title: BranchTitle) {
        guard let window = title.window, let project = store.project else { return }
        let entries: [MenuEntry] = store.copies.map { copy in
            var item = MenuItem(copy.isMain ? project.mainName : copy.name, icon: .branch) { [weak store] in
                guard let store else { return }
                Task { await store.pick(copy) }
            }
            item.iconColor = Theme.Color.statusRemote
            item.monoTitle = true
            item.note = copy.isMain ? "your branch" : "workspace"
            item.hint = copy.branch
            item.tick = copy === store.copy
            return .item(item)
        }
        let menu = PopupMenu(entries, width: GitMetrics.copyMenuWidth)
        title.isPickOn = true
        let anchor = title.convert(title.pickFrame, to: nil)
        menu.show(in: window, anchor: anchor, placement: .belowLeading) { [weak title] in title?.isPickOn = false }
    }

    private static func commitTitle(_ store: CommitStore, files: String) -> String {
        if store.operation != nil { return "Commit" }
        if store.isAmending { return "Amend commit" }
        if store.included.isEmpty { return "Commit" }
        if let workspace = store.pendingWorkspace { return "Commit \(files) and create \(workspace)" }
        return "Commit \(files)"
    }
}

/// The body of the Commit window.
private final class CommitBody: FlippedView, DialogBody, NSTextViewDelegate {
    var onResize: (() -> Void)?
    var onRender: (() -> Void)?
    /// Runs with a conflicted file whose Resolve… was clicked.
    var onResolve: ((String) -> Void)?
    /// Runs when the bar's Abort is clicked, to ask first, with the files changed since the stop.
    var onAbort: ((GitOperation, Int?) -> Void)?
    /// Runs when the bar's Skip is clicked, to ask first, with the files changed since the stop.
    var onSkip: ((GitOperation, Int?) -> Void)?
    /// True while Abort or Skip counts the changes since the stop: the bar's buttons wait.
    private var isCountingChanges = false
    private let store: CommitStore
    private let operationBar = OperationBar()
    private let split = Surface()
    private let list = CheckTree()
    private let listScroll = ChromeScrollView()
    private let diffPanel = Surface(background: Theme.Color.surfaceTerminal)
    private let diffHeader = Surface()
    private let diffPath = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    private let diffKind = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    private let diffView = DiffView(
        options: DiffView.Options(numberColumns: .newOnly, showsChangeMap: false, showsStickyHeader: false)
    )
    private let messageBox = Surface(
        background: Theme.Color.surfaceTerminal,
        border: Theme.Color.borderControl,
        cornerRadius: DesignTokens.Radius.sm
    )
    private let messageScroll = ChromeScrollView()
    private let messageView = NSTextView()
    private let amend: Checkbox?
    private let noteDot = StatusDotView(.done, diameter: CommitMetrics.noteDot)
    private let note = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textMuted).wraps()
    private let error = GitErrorView()
    private var loop: ObservationLoop?
    private var focusObservation: NSKeyValueObservation?
    private var shownAmendNote = false
    private var shownError = false
    private var shownErrorOutput = 0
    private var shownBar: CGFloat = 0

    init(store: CommitStore) {
        self.store = store
        diffView.keymap = { [weak store] in store?.project?.app?.settings.keymap ?? [:] }
        list.inset = CommitMetrics.listInset
        list.onToggle = { [weak store] paths in store?.toggle(paths) }
        list.onSelect = { [weak store] path in store?.select(path) }
        list.onFoldSection = { [weak store] _, isOpen in store?.setUnversionedOpen(isOpen) }
        list.showsFocus = true
        if let last = store.lastCommit {
            amend = Checkbox(
                "Amend last commit",
                note: "\(GitText.short(last.hash)) \(last.subject)",
                isOn: false,
                font: DesignTokens.Text.small.nsFont
            )
        } else {
            amend = nil
        }
        super.init(frame: .zero)
        list.onResize = { [weak self] in self?.needsLayout = true }
        list.onResolve = { [weak self] path in self?.onResolve?(path) }
        list.onTab = { [weak self] in
            guard let self else { return }
            window?.makeFirstResponder(messageView)
        }
        split.dividers = [.bottom]
        listScroll.drawsBackground = true
        listScroll.backgroundColor = Theme.Color.surfaceSidebar.nsColor
        listScroll.hasVerticalScroller = true
        listScroll.documentView = list
        diffHeader.dividers = [.bottom]
        diffPath.font = DesignTokens.Text.monoHint.nsFont
        diffKind.font = diffPath.font
        diffHeader.addSubview(diffPath)
        diffHeader.addSubview(diffKind)
        diffPanel.addSubview(diffHeader)
        diffPanel.addSubview(diffView)
        let listEdge = Surface(background: nil)
        listEdge.dividers = [.right]
        split.addSubview(listScroll)
        split.addSubview(listEdge)
        split.addSubview(diffPanel)
        addSubview(split)
        setUpMessage()
        messageBox.addSubview(messageScroll)
        addSubview(messageBox)
        if let amend {
            amend.onChange = { [weak store] on in store?.setAmending(on) }
            addSubview(amend)
        }
        [noteDot, note, error].forEach(addSubview)
        addSubview(operationBar)
        operationBar.onAbort = { [weak self] in self?.countChangesThenAsk(.abort) }
        operationBar.onSkip = { [weak self] in self?.countChangesThenAsk(.skip) }
        operationBar.onContinue = { [weak store] in
            guard let store, let operation = store.operation else { return }
            Task { await store.continueOperation(operation) }
        }
        listEdgeView = listEdge
        loop = ObservationLoop { [weak self] in self?.render() }
    }

    private var listEdgeView: Surface?

    /// Renders again now, for what was hooked up after the first render.
    func renderNow() {
        loop?.renderNow()
    }

    /// Counts what Abort or Skip loses besides the resolutions, with the bar's buttons grey, then asks.
    private func countChangesThenAsk(_ exit: OperationExit) {
        guard let operation = store.operation, !isCountingChanges else { return }
        isCountingChanges = true
        render()
        Task { [weak self] in
            guard let store = self?.store else { return }
            let changes = await store.changesSinceStop(operation)
            // Re-check after await: the window may have closed meanwhile.
            guard let self else { return }
            isCountingChanges = false
            render()
            guard store.operation?.isSameStop(as: operation) == true else { return }
            (exit == .abort ? onAbort : onSkip)?(operation, changes)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private func setUpMessage() {
        let font = Typography.monoRow
        messageView.font = font
        messageView.textColor = Theme.Color.textPrimary.nsColor
        messageView.insertionPointColor = Theme.Color.textBody.nsColor
        messageView.drawsBackground = false
        messageView.isRichText = false
        messageView.allowsUndo = true
        messageView.isAutomaticQuoteSubstitutionEnabled = false
        messageView.isAutomaticDashSubstitutionEnabled = false
        messageView.isAutomaticTextReplacementEnabled = false
        messageView.textContainerInset = .zero
        messageView.textContainer?.lineFragmentPadding = 0
        messageView.isVerticallyResizable = true
        messageView.autoresizingMask = [.width]
        let paragraph = NSMutableParagraphStyle()
        let lineHeight = CommitMetrics.messageLineHeight
        paragraph.minimumLineHeight = lineHeight
        paragraph.maximumLineHeight = lineHeight
        messageView.defaultParagraphStyle = paragraph
        messageView.typingAttributes = [
            .font: font, .foregroundColor: Theme.Color.textPrimary.nsColor, .paragraphStyle: paragraph,
            .baselineOffset: (lineHeight - font.ascender + font.descender) / 2 - CommitMetrics.baselineNudge,
        ]
        messageView.string = store.message
        messageView.delegate = self
        messageScroll.drawsBackground = false
        messageScroll.hasVerticalScroller = true
        messageScroll.scrollerRoom = .always
        let inset = CommitMetrics.messageInset
        let border = messageBox.borderWidth
        messageScroll.clipInsets = NSEdgeInsets(
            top: inset.height - border,
            left: inset.width - border,
            bottom: inset.height - border,
            right: 0
        )
        messageScroll.documentView = messageView
    }

    /// The message field takes focus when the window opens.
    var firstField: NSView { messageView }

    private var splitHeight: CGFloat {
        store.isFirstCommit ? CommitMetrics.firstCommitSplitHeight : CommitMetrics.splitHeight
    }

    private var messageHeight: CGFloat {
        store.isFirstCommit ? CommitMetrics.firstCommitMessageHeight : CommitMetrics.messageHeight
    }

    private var showsAmendNote: Bool { store.isAmending }

    /// Room the bar of a stopped merge or rebase takes above the files at `width`.
    private func barHeight(forWidth width: CGFloat) -> CGFloat {
        store.operation == nil ? 0 : operationBar.height(forWidth: width)
    }

    private func render() {
        let unversioned = CheckTree.Section(
            title: "UNVERSIONED",
            files: store.unversioned.map(ReviewFile.init),
            isOpen: store.isUnversionedOpen
        )
        // A copy of several repositories lists each project's changes under the project, as CHANGED FILES does.
        let changes =
            store.projects.count > 1
            ? store.projects.map { project in
                CheckTree.Section(
                    title: project.name,
                    files: store.changes.filter { CopyProject.project(of: $0.path, in: store.projects) == project }
                        .map(ReviewFile.init),
                    project: project.prefix
                )
            }
            : [CheckTree.Section(title: "CHANGES", files: store.changes.map(ReviewFile.init))]
        list.show(
            changes + [unversioned],
            checked: store.checked,
            selected: store.selectedPath,
            conflicted: store.resolveHints
        )
        if let operation = store.operation {
            operationBar.show(operation, isBusy: store.phase != .ready || isCountingChanges)
        }
        operationBar.isHidden = store.operation == nil
        if let file = store.selected {
            let folder = file.folder.isEmpty ? "" : file.folder + "/"
            let text = NSMutableAttributedString(
                attributedString: GitFormat.text(folder, diffPath.font ?? Typography.monoRow, Theme.Color.textMuted)
            )
            text.append(GitFormat.text(file.name, diffPath.font ?? Typography.monoRow, Theme.Color.textPrimary))
            diffPath.attributedStringValue = text
            diffKind.stringValue = GitColors.word(file.kind)
            diffKind.color = GitColors.kind(file.kind)
        } else {
            diffPath.stringValue = ""
            diffKind.stringValue = ""
        }
        if let diff = store.selectedDiff {
            let document = DiffDocument(diff: diff, newFileLines: store.selectedLines)
            if diffView.document != document { diffView.document = document }
        } else if diffView.document != nil, store.selectedDiff == nil {
            diffView.document = nil
        }
        if messageView.string != store.message {
            messageView.string = store.message
        }
        amend?.isOn = store.isAmending
        if let last = store.lastCommit {
            let hash = GitText.short(last.hash)
            if store.lastCommitIsPushed {
                note.stringValue =
                    "\(hash) is already on \(store.upstream ?? "the remote"). Amending rewrites it, so the push has to "
                    + "be forced, and anyone who pulled it has to reset."
                note.color = Theme.Color.statusWaiting
                noteDot.style = .waiting
            } else {
                let ahead = store.ahead > 0 ? " (\(store.branch) ↑\(store.ahead))" : ""
                note.stringValue = "\(hash) is only on this Mac\(ahead), so a normal push is enough."
                note.color = Theme.Color.textMuted
                noteDot.style = .done
            }
        }
        note.isHidden = !showsAmendNote
        noteDot.isHidden = !showsAmendNote
        error.show(store.error ?? "", output: store.errorOutput)
        error.isHidden = store.error == nil
        onRender?()
        // The bar's text wraps at the window's width: a longer sentence can make it taller.
        let bar = barHeight(forWidth: bounds.width > 0 ? bounds.width : CommitMetrics.width)
        let errorAppeared = !shownError && store.error != nil
        if shownAmendNote != showsAmendNote || shownError != (store.error != nil) || shownBar != bar
            || shownErrorOutput != store.errorOutput.count
        {
            shownAmendNote = showsAmendNote
            shownError = store.error != nil
            shownErrorOutput = store.errorOutput.count
            shownBar = bar
            onResize?()
        }
        needsLayout = true
        if errorAppeared { enclosingDialog?.reveal(error) }
    }

    func textDidChange(_ notification: Notification) {
        store.message = messageView.string
    }

    // Tab and ⇧Tab go to the file tree: a commit message has no use for a tab character.
    func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(NSResponder.insertTab(_:)) || selector == #selector(NSResponder.insertBacktab(_:))
        else { return false }
        window?.makeFirstResponder(list)
        return true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // The window reports a new first responder on the main thread, as it changes it there.
        focusObservation = window?.observe(\.firstResponder) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.showFocus() }
        }
        showFocus()
    }

    /// The message's box has the accent border while it has the keyboard.
    private func showFocus() {
        messageBox.border = window?.firstResponder === messageView ? Theme.Color.accent : Theme.Color.borderControl
    }

    // MARK: - Layout

    private var innerWidth: CGFloat { bounds.width - DesignTokens.Space.s16 * 2 }

    func height(forWidth width: CGFloat) -> CGFloat {
        let inner = width - DesignTokens.Space.s16 * 2
        var height = barHeight(forWidth: width) + splitHeight + 1 + CommitMetrics.messageTop + messageHeight
        if amend != nil { height += CommitMetrics.gap + CommitMetrics.amendRow }
        if showsAmendNote {
            height +=
                CommitMetrics.gap - CommitMetrics.noteLift + note.fittingHeight(width: inner - CommitMetrics.noteIndent)
        }
        if store.error != nil { height += CommitMetrics.errorTop + error.height(forWidth: inner) }
        return height
    }

    // A short window shrinks the files, the diff and the message, which scroll on their own, not the whole body.
    var fitsShorterHeight: Bool { true }
    var opensAtFullHeight: Bool { true }

    func shortestHeight(forWidth width: CGFloat) -> CGFloat {
        let room = CommitLayout.shrinkRoom(isFirstCommit: store.isFirstCommit)
        return height(forWidth: width) - room.split - room.message
    }

    override func layout() {
        super.layout()
        let width = bounds.width
        let barHeight = barHeight(forWidth: width)
        let shares = CommitLayout(
            width: width,
            spare: bounds.height - height(forWidth: width),
            isFirstCommit: store.isFirstCommit
        )
        let splitHeight = shares.splitHeight
        let messageHeight = shares.messageHeight
        let listWidth = shares.listWidth
        operationBar.frame = NSRect(x: 0, y: 0, width: width, height: barHeight)
        split.frame = NSRect(x: 0, y: barHeight, width: width, height: splitHeight + 1)
        listScroll.frame = NSRect(x: 0, y: 0, width: listWidth - 1, height: splitHeight)
        listEdgeView?.frame = NSRect(x: listWidth - 1, y: 0, width: 1, height: splitHeight)
        list.frame = NSRect(
            x: 0,
            y: 0,
            width: listScroll.contentSize.width,
            height: max(splitHeight, list.fittingHeight)
        )
        diffPanel.frame = NSRect(x: listWidth, y: 0, width: width - listWidth, height: splitHeight)
        let header = CommitMetrics.diffHeader
        diffHeader.frame = NSRect(x: 0, y: 0, width: diffPanel.bounds.width, height: header)
        let kindWidth = diffKind.fittingWidth
        diffHeader.place(
            diffKind,
            x: diffPanel.bounds.width - DesignTokens.Space.s12 - kindWidth,
            height: header - 1,
            width: kindWidth
        )
        diffHeader.place(
            diffPath,
            x: DesignTokens.Space.s12,
            height: header - 1,
            width: max(0, diffPanel.bounds.width - DesignTokens.Space.s12 * 2 - kindWidth - DesignTokens.Space.s8)
        )
        diffView.frame = NSRect(x: 0, y: header, width: diffPanel.bounds.width, height: splitHeight - header)

        let x = DesignTokens.Space.s16
        var y = barHeight + splitHeight + 1 + CommitMetrics.messageTop
        messageBox.frame = NSRect(x: x, y: y, width: innerWidth, height: messageHeight)
        // The scroller lies at the box's edge, inside its border; the clip view keeps the text at the padding.
        messageScroll.frame = messageBox.bounds.insetBy(dx: messageBox.borderWidth, dy: messageBox.borderWidth)
        messageView.frame.size.width = messageScroll.contentSize.width
        messageView.textContainer?.containerSize = NSSize(
            width: messageScroll.contentSize.width,
            height: .greatestFiniteMagnitude
        )
        y += messageHeight
        if let amend {
            y += CommitMetrics.gap
            amend.frame = NSRect(
                x: x,
                y: y,
                width: min(innerWidth, amend.fittingSize.width),
                height: CommitMetrics.amendRow
            )
            y += CommitMetrics.amendRow
        }
        if showsAmendNote {
            y += CommitMetrics.gap - CommitMetrics.noteLift
            let noteX = x + CommitMetrics.noteIndent
            let noteWidth = innerWidth - CommitMetrics.noteIndent - DesignTokens.Space.s16
            noteDot.frame = NSRect(
                x: noteX,
                y: y + CommitMetrics.noteDotTop,
                width: CommitMetrics.noteDot,
                height: CommitMetrics.noteDot
            )
            let height = note.fittingHeight(width: noteWidth)
            note.frame = NSRect(
                x: noteX + CommitMetrics.noteDot + DesignTokens.Space.s8,
                y: y,
                width: noteWidth,
                height: height
            )
            y += height
        }
        if store.error != nil {
            y += CommitMetrics.errorTop
            error.frame = NSRect(x: x, y: y, width: innerWidth, height: error.height(forWidth: innerWidth))
        }
    }
}
