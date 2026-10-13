import AppKit
import DrakkarCore
import DrakkarState

/// Sizes of the Commit window, from `Commit.dc.html` and its first-commit variant in `NoGit.dc.html`.
private enum CommitMetrics {
    static let width: CGFloat = 920
    static let firstCommitWidth: CGFloat = 820
    /// Files and diff side by side; 1 more for the divider under them.
    static let splitHeight: CGFloat = 300
    static let firstCommitSplitHeight: CGFloat = 240
    static let listWidth: CGFloat = 320
    static let diffHeader: CGFloat = 30
    static let diffHeaderFont: Double = 11.5
    /// The message box: `padding: 12px 16px 0`, text inset `8px 10px`, 100 tall (72 for a first commit).
    static let messageTop: CGFloat = 12
    static let messageHeight: CGFloat = 100
    static let firstCommitMessageHeight: CGFloat = 72
    static let messageInset = NSSize(width: 10, height: 8)
    static let messageLineHeight: CGFloat = 20
    /// Text sits a point higher in its 20-point line than centring puts it, as the board's does.
    static let baselineNudge: CGFloat = 1
    static let gap: CGFloat = 6
    static let amendRow: CGFloat = 26
    /// The note under Amend: `margin: -2px 0 0 22px`, a 7-point dot 5 down, 18-point lines.
    static let noteIndent: CGFloat = 22
    static let noteLift: CGFloat = 2
    static let noteDot: CGFloat = 7
    static let noteDotTop: CGFloat = 5
    static let noteLine: CGFloat = 18
    static let errorTop: CGFloat = 6
}

/// The Commit window ⌘K: files with checkboxes, the selected file's diff, the message and Amend.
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
        push.toolTip = "Commit, then push \(store.branch)"
        let commit = DimmablePrimaryButton("Commit")
        let canPush = store.canPush && !store.isFirstCommit
        let hint = canPush ? "⌘↵ commit · ⌥⌘↵ commit and push · Esc close" : "⌘↵ commit · Esc close"
        let dialog = DialogView(
            title: "Commit to",
            accessory: title,
            width: store.isFirstCommit ? CommitMetrics.firstCommitWidth : CommitMetrics.width,
            body: body,
            hint: hint,
            buttons: canPush ? [cancel, push, commit] : [cancel, commit]
        )
        dialog.requiresCommandForDefault = true
        if !store.isFirstCommit, !store.project.workspaces.isEmpty {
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
        let run: (Bool) -> Void = { andPush in
            guard store.canCommit else { return }
            Task {
                if await store.commit() { finish(true, andPush) }
            }
        }
        cancel.onPress = { finish(false, false) }
        dialog.onCancel = { finish(false, false) }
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
            push.toolTip = "Commit, then push \(store.branch)"
            commit.title = commitTitle(store, files: files)
            commit.isEnabled = store.canCommit
            push.title =
                store.isAmending
                ? (store.lastCommitIsPushed ? "Amend and force push…" : "Amend and push…") : "Commit and push…"
            push.isEnabled = store.canCommit
            dialog?.needsLayout = true
        }
        return (dialog, body.firstField)
    }

    /// The copies to commit in, under the branch in the title; picking one reads its changes.
    private static func showCopyMenu(store: CommitStore, from title: BranchTitle) {
        guard let window = title.window else { return }
        let project = store.project
        let entries: [MenuEntry] = store.copies.map { copy in
            var item = MenuItem(copy.isMain ? project.mainName : copy.name, icon: .branch) { [weak store] in
                guard let store else { return }
                Task { await store.pick(copy) }
            }
            item.iconColor = Theme.Color.statusRemote
            item.monoTitle = true
            item.note = copy.isMain ? "your branch" : "workspace"
            item.hint = copy.branch
            item.isSelected = copy === store.copy
            return .item(item)
        }
        let menu = PopupMenu(entries, width: GitMetrics.copyMenuWidth)
        title.isPickOn = true
        let anchor = title.convert(title.pickFrame, to: nil)
        menu.show(in: window, anchor: anchor, placement: .belowLeading) { [weak title] in title?.isPickOn = false }
    }

    private static func commitTitle(_ store: CommitStore, files: String) -> String {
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
    private let store: CommitStore
    private let split = Surface()
    private let list: CommitFileList
    private let listScroll = NSScrollView()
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
    private let messageScroll = NSScrollView()
    private let messageView = NSTextView()
    private let amend: Checkbox?
    private let noteDot = StatusDotView(.done, diameter: CommitMetrics.noteDot)
    private let note = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textMuted).wraps()
    private let error = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.statusError).wraps()
    private var loop: ObservationLoop?
    private var shownAmendNote = false
    private var shownError = false

    init(store: CommitStore) {
        self.store = store
        list = CommitFileList(store: store)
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
        split.dividers = [.bottom]
        listScroll.drawsBackground = true
        listScroll.backgroundColor = Theme.Color.surfaceSidebar.nsColor
        listScroll.hasVerticalScroller = true
        listScroll.autohidesScrollers = true
        listScroll.scrollerStyle = .overlay
        listScroll.documentView = list
        diffHeader.dividers = [.bottom]
        diffPath.font = DesignTokens.Text.monoSmall.resized(to: CommitMetrics.diffHeaderFont)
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
            amend.toolTip = "Add these changes to the last commit and edit its message"
            amend.onChange = { [weak store] on in store?.setAmending(on) }
            addSubview(amend)
        }
        [noteDot, note, error].forEach(addSubview)
        listEdgeView = listEdge
        loop = ObservationLoop { [weak self] in self?.render() }
    }

    private var listEdgeView: Surface?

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
        messageScroll.autohidesScrollers = true
        messageScroll.scrollerStyle = .overlay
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

    private func render() {
        list.reload()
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
        error.stringValue = store.error ?? ""
        error.isHidden = store.error == nil
        onRender?()
        if shownAmendNote != showsAmendNote || shownError != (store.error != nil) {
            shownAmendNote = showsAmendNote
            shownError = store.error != nil
            onResize?()
        }
        needsLayout = true
    }

    func textDidChange(_ notification: Notification) {
        store.message = messageView.string
    }

    // MARK: - Layout

    private var innerWidth: CGFloat { bounds.width - DesignTokens.Space.s16 * 2 }

    func height(forWidth width: CGFloat) -> CGFloat {
        let inner = width - DesignTokens.Space.s16 * 2
        var height = splitHeight + 1 + CommitMetrics.messageTop + messageHeight
        if amend != nil { height += CommitMetrics.gap + CommitMetrics.amendRow }
        if showsAmendNote {
            height +=
                CommitMetrics.gap - CommitMetrics.noteLift + note.fittingHeight(width: inner - CommitMetrics.noteIndent)
        }
        if store.error != nil { height += CommitMetrics.errorTop + error.fittingHeight(width: inner) }
        return height
    }

    override func layout() {
        super.layout()
        let width = bounds.width
        split.frame = NSRect(x: 0, y: 0, width: width, height: splitHeight + 1)
        let listWidth = CommitMetrics.listWidth
        listScroll.frame = NSRect(x: 0, y: 0, width: listWidth - 1, height: splitHeight)
        listEdgeView?.frame = NSRect(x: listWidth - 1, y: 0, width: 1, height: splitHeight)
        list.layoutRows(width: listWidth - 1, minimumHeight: splitHeight)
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
        var y = splitHeight + 1 + CommitMetrics.messageTop
        messageBox.frame = NSRect(x: x, y: y, width: innerWidth, height: messageHeight)
        let inset = CommitMetrics.messageInset
        messageScroll.frame = messageBox.bounds.insetBy(dx: inset.width, dy: inset.height)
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
            error.frame = NSRect(x: x, y: y, width: innerWidth, height: error.fittingHeight(width: innerWidth))
        }
    }
}

/// The CHANGES and UNVERSIONED groups of the Commit window.
private final class CommitFileList: FlippedView {
    private let store: CommitStore
    private var rows: [NSView] = []
    private var width: CGFloat = 0
    private var minimumHeight: CGFloat = 0

    /// Rows: `padding: 6px`, 28 tall, 8 above a later group, files indented 14.
    private enum Dims {
        static let padding: CGFloat = 6
        static let groupGap: CGFloat = 8
    }

    init(store: CommitStore) {
        self.store = store
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func reload() {
        rows.forEach { $0.removeFromSuperview() }
        rows = []
        for unversioned in [false, true] {
            let files = unversioned ? store.unversioned : store.changes
            let title = unversioned ? "UNVERSIONED" : "CHANGES"
            guard !files.isEmpty else { continue }
            let group = CommitGroupRow(title: title, count: files.count, check: store.check(ofUnversioned: unversioned))
            group.onClick = { [weak store] in store?.toggleGroup(unversioned: unversioned) }
            rows.append(group)
            for file in files {
                let row = CommitFileRow(
                    file: file,
                    isChecked: !store.unchecked.contains(file.path),
                    isSelected: store.selectedPath == file.path
                )
                row.onToggle = { [weak store] in store?.toggle(file.path) }
                row.onClick = { [weak store] in store?.select(file.path) }
                rows.append(row)
            }
        }
        rows.forEach(addSubview)
        layoutRows(width: width, minimumHeight: minimumHeight)
    }

    func layoutRows(width: CGFloat, minimumHeight: CGFloat) {
        self.width = width
        self.minimumHeight = minimumHeight
        var y = Dims.padding
        for (index, row) in rows.enumerated() {
            if row is CommitGroupRow, index > 0 { y += Dims.groupGap }
            row.frame = NSRect(x: Dims.padding, y: y, width: width - Dims.padding * 2, height: GitMetrics.fileRow)
            y += GitMetrics.fileRow
        }
        frame = NSRect(x: 0, y: 0, width: width, height: max(minimumHeight, y + Dims.padding))
    }
}

/// `☑ CHANGES 4`: checks or unchecks the whole group.
private final class CommitGroupRow: ClickableSurface {
    private let box = GitTickBox()
    private let label = TextLabel("", style: DesignTokens.Text.labelCaps, color: Theme.Color.textMuted)
    private let count: TextLabel

    init(title: String, count: Int, check: GroupCheck) {
        self.count = TextLabel("\(count)", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
        super.init(cornerRadius: DesignTokens.Radius.sm)
        label.attributedStringValue = GitFormat.caps(title)
        box.state = check
        [box, label, self.count].forEach(addSubview)
        setAccessibilityRole(.checkBox)
        setAccessibilityLabel(title)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layout() {
        super.layout()
        let side = GitMetrics.tickBox
        var x = DesignTokens.Space.s8
        box.frame = NSRect(x: x, y: (bounds.height - side) / 2, width: side, height: side)
        x += side + DesignTokens.Space.s8
        place(label, x: x, height: bounds.height, width: label.fittingWidth)
        x += label.fittingWidth + DesignTokens.Space.s8 - DesignTokens.Space.s4
        place(count, x: x, height: bounds.height, width: count.fittingWidth)
    }
}

/// `☑ session.py daemon  +86`: the box puts the file in the commit, the rest shows its diff.
private final class CommitFileRow: ClickableSurface {
    var onToggle: (() -> Void)?
    private let box = GitTickBox()
    private let name: TextLabel
    private let folder: TextLabel
    private let counts = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)

    /// File rows: `padding: 0 8px 0 14px`, name 6 points before its folder.
    private static let leftPadding: CGFloat = 14

    init(file: GitFileEntry, isChecked: Bool, isSelected: Bool) {
        name = TextLabel(file.name, font: Typography.row, color: GitColors.kind(file.kind))
        folder = TextLabel(
            file.folder,
            style: DesignTokens.Text.monoSmall,
            color: isSelected ? Theme.Color.textBody : Theme.Color.textMuted
        )
        super.init(background: isSelected ? Theme.Color.surfaceSelected : nil, cornerRadius: DesignTokens.Radius.sm)
        box.state = isChecked ? .all : .none
        counts.attributedStringValue = GitFormat.counts(
            additions: file.additions,
            deletions: file.deletions,
            muted: isSelected,
            font: DesignTokens.Text.monoSmall.nsFont
        )
        toolTip = file.oldPath.map { "\($0) → \(file.path)" } ?? file.path
        [box, name, folder, counts].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layout() {
        super.layout()
        let side = GitMetrics.tickBox
        var x = Self.leftPadding
        box.frame = NSRect(x: x, y: (bounds.height - side) / 2, width: side, height: side)
        x += side + DesignTokens.Space.s8
        let countsWidth = counts.fittingWidth
        let right = bounds.width - DesignTokens.Space.s8
        place(counts, x: right - countsWidth, height: bounds.height, width: countsWidth)
        let room = right - countsWidth - DesignTokens.Space.s8 - x
        let nameWidth = min(name.fittingWidth, room)
        place(name, x: x, height: bounds.height, width: nameWidth)
        x += nameWidth + DesignTokens.Space.s6 - DesignTokens.Space.s4
        place(folder, x: x, height: bounds.height, width: max(0, min(folder.fittingWidth, right - countsWidth - x)))
    }

    override func mouseUp(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard bounds.contains(point) else { return }
        // The box and the space around it toggle; the rest of the row shows the diff.
        if point.x < Self.leftPadding + GitMetrics.tickBox + DesignTokens.Space.s4 {
            onToggle?()
        } else {
            onClick?()
        }
    }
}

/// The primary button that turns grey with muted text while it cannot run, as the boards draw it.
package final class DimmablePrimaryButton: ChromeButton {
    init(_ title: String) {
        super.init(title, style: .primary)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override package func draw(_ dirtyRect: NSRect) {
        guard !isEnabled else {
            super.draw(dirtyRect)
            return
        }
        let radius = DesignTokens.Radius.sm
        Theme.Color.surfacePressed.nsColor.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
        let attributes: [NSAttributedString.Key: Any] = [
            .font: Typography.button, .foregroundColor: Theme.Color.textMuted.nsColor,
        ]
        let size = (title as NSString).size(withAttributes: attributes)
        (title as NSString).draw(
            at: NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2),
            withAttributes: attributes
        )
    }
}
