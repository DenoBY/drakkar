import AppKit
import DrakkarCore
import DrakkarState

/// The confirmations of Review, centred over the window: Merge, Can't merge cleanly, Delete, Rollback.
@MainActor
enum ReviewDialogs {
    /// What the conflict dialog may open.
    struct Links {
        /// Opens a file of the workspace in an editor tab.
        var openFile: (URL) -> Void
        /// Opens Commit for the copy at a folder: the main checkout or a parent workspace.
        var commit: (URL) -> Void
    }

    /// Builds the dialog for `dialog`; keep `owner` while it is shown, it holds the dialog's state.
    static func make(_ dialog: ReviewDialog, store: ReviewStore, links: Links) -> (view: DialogView, owner: AnyObject?)
    {
        switch dialog {
        case .merge(let facts):
            let owner = MergeDialog(facts, store: store)
            return (owner.view, owner)
        case .conflict(let facts):
            return (conflict(facts, store: store, links: links), nil)
        case .conflicts(let facts):
            return (conflicts(facts, store: store), nil)
        case .delete(let facts):
            let owner = DeleteDialog(facts, store: store)
            return (owner.view, owner)
        case .rollback(let facts):
            let owner = RollbackDialog(facts, store: store)
            return (owner.view, owner)
        case .trash(let facts):
            return (TrashFilesDialog.make(facts, store: store), nil)
        case .pullRequest(let facts):
            let owner = PullRequestDialog(facts, store: store)
            return (owner.view, owner)
        }
    }

    // MARK: - Conflicts

    /// The files still to resolve, listed with Close.
    private static func conflicts(_ facts: ConflictsFacts, store: ReviewStore) -> DialogView {
        let files = facts.open.map(\.path).joined(separator: "\n")
        let close = DialogParts.cancel { store.closeDialog() }
        let dialog = DialogView(
            title: "Conflicts",
            width: ReviewMetrics.conflictWidth,
            body: TextDialogBody(
                [TextLabel(files, style: DesignTokens.Text.body, color: Theme.Color.textBody).wraps()],
                spacing: DesignTokens.Space.s12
            ),
            hint: "Esc close",
            buttons: [close]
        )
        dialog.onCancel = { store.closeDialog() }
        return dialog
    }

    // MARK: - Conflict

    private static func conflict(_ facts: ConflictFacts, store: ReviewStore, links: Links) -> DialogView {
        let name = facts.workspace.name
        let files = facts.files.count
        let lead =
            facts.withUncommittedChanges
            ? "Your uncommitted changes in \(facts.target) touch the same lines as \(name) in "
                + ReviewNaming.plural(files, "file", "files") + ". Nothing was merged: \(facts.target) is untouched."
            : "\(facts.target) and \(name) changed the same lines in "
                + ReviewNaming.plural(files, "file", "files") + ". Nothing was merged: \(facts.target) is untouched."
        let box = DialogBox(padding: ReviewMetrics.conflictBoxInsets)
        box.set(
            facts.files.map { file in
                let url = facts.workspace.path.appending(path: file.path)
                let open = ChromeButton("Open in editor", style: .secondary) { links.openFile(url) }
                open.textFont = DesignTokens.Text.small.nsFont
                open.textColor = Theme.Color.textPrimary
                open.frame.size.height = ReviewMetrics.openEditorHeight
                let folder =
                    file.path.contains("/")
                    ? String(file.path[..<(file.path.lastIndex(of: "/") ?? file.path.endIndex)]) : ""
                let fileName = file.path.split(separator: "/").last.map(String.init) ?? file.path
                let count = file.conflicts.map { ReviewNaming.plural($0, "conflict", "conflicts") } ?? "conflict"
                // An agent file is not git's: the tag says Drakkar carries it.
                let tag: [BoxRow.Part] = file.isAgentFile ? [.init(view: AgentFileTag())] : []
                let name: [BoxRow.Part] = [
                    .init(view: TextLabel(fileName, font: Typography.row, color: Theme.Color.textPrimary)),
                    .init(view: TextLabel(folder, style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)),
                ]
                let row = BoxRow(
                    name + tag + [
                        .init(view: NSView(), stretches: true),
                        .init(
                            view: TextLabel(count, style: DesignTokens.Text.monoSmall, color: Theme.Color.statusError)
                        ),
                        .init(view: open, gapBefore: DesignTokens.Space.s12),
                    ]
                )
                return (row, ReviewMetrics.conflictRow)
            }
        )
        let followUp =
            facts.withUncommittedChanges
            ? "Commit or discard them in \(facts.target) first, then Merge into \(facts.target) goes through."
            : resolveNote(facts)
        let body = StackBody([
            .init(
                view: TextLabel(lead, style: DesignTokens.Text.body, color: Theme.Color.textBody).wraps(),
                gapBefore: 0
            ),
            .init(view: box, gapBefore: DesignTokens.Space.s12, stretches: true),
            .init(view: DialogParts.note(followUp), gapBefore: DesignTokens.Space.s12),
        ])
        let accessory = TextLabel(
            "\(facts.branch) → \(facts.target)",
            style: DesignTokens.Text.monoSmall,
            color: Theme.Color.textMuted
        )
        let primary: ChromeButton =
            facts.withUncommittedChanges
            ? ChromeButton("Commit…", style: .primary)
            : ChromeButton("Ask ✻ claude to resolve", style: .primary)
        let dialog = DialogView(
            title: "Can’t merge cleanly",
            accessory: accessory,
            width: ReviewMetrics.conflictWidth,
            body: body,
            hint: facts.withUncommittedChanges ? "⌘↵ commit · Esc close" : "⌘↵ ask claude · Esc close",
            buttons: [DialogParts.cancel { store.closeDialog() }, primary],
            sizeKey: .mergeConflicts
        )
        let run = {
            if facts.withUncommittedChanges {
                store.closeDialog()
                links.commit(facts.folder)
            } else {
                Task { await store.askAgentToResolve() }
            }
        }
        primary.onPress = run
        dialog.onDefault = run
        dialog.onCancel = { store.closeDialog() }
        dialog.requiresCommandForDefault = true
        return dialog
    }
}

/// What Ask claude to resolve does: claude merges the target in for code; synced files, which no merge
/// reaches, get the target's lines between conflict markers for it to settle.
private func resolveNote(_ facts: ConflictFacts) -> String {
    let (target, name) = (facts.target, facts.workspace.name)
    let code = facts.files.contains { !$0.isAgentFile }
    var note: [String] = []
    if code {
        note.append("✻ claude brings \(target) into \(name) inside its workspace and resolves the conflicts there.")
    }
    if facts.files.contains(where: \.isAgentFile) {
        let settler = code ? "it" : "✻ claude"
        note.append(
            "Drakkar writes \(target)'s lines into the synced files between conflict markers for \(settler) to settle."
        )
    }
    note.append("You check them in Review, then Merge into \(target) goes through cleanly.")
    return note.joined(separator: " ")
}

/// `synced file` beside a synced file in the conflict dialog: it is not git's, Drakkar carries it.
private final class AgentFileTag: Surface {
    private let label = TextLabel("synced file", style: DesignTokens.Text.caption, color: Theme.Color.textMuted)

    init() {
        super.init(border: Theme.Color.borderControl, cornerRadius: DesignTokens.Radius.xs)
        addSubview(label)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// `height: 18px; padding: 0 6px`.
    override var fittingSize: NSSize {
        NSSize(width: label.fittingWidth + DesignTokens.Space.s6 * 2, height: ReviewMetrics.agentFileTagHeight)
    }

    override func layout() {
        super.layout()
        place(label, x: DesignTokens.Space.s6, height: bounds.height, width: label.fittingWidth)
    }
}

// MARK: - Merge

/// Merge into main or a parent workspace: what goes in, how, with which message, and whether the
/// workspace stays.
@MainActor
private final class MergeDialog {
    let view: DialogView
    /// What the dialog shows; a merge the parent refused hands back its reason.
    private var facts: MergeFacts
    private weak var store: ReviewStore?
    private var way = MergeWay.mergeCommit
    private var deleteAfter = false
    private var ways: [ChromeButton] = []
    private let wayHint = DialogParts.note("")
    private let explanation = DialogParts.note("")
    private let afterHint = DialogParts.note("")
    /// The Message of the merge or squash commit; a rebase makes none.
    private let message = MergeMessageEditor()
    private var shownMessageWay: MergeWay?
    private let checkbox = Checkbox("Delete workspace after merge", isOn: false)
    private let run = ChromeButton("Merge", style: .primary)
    private let summary = DialogBox(
        padding: NSEdgeInsets(
            top: ReviewMetrics.boxPaddingTop,
            left: ReviewMetrics.boxPadding,
            bottom: ReviewMetrics.boxPaddingTop,
            right: ReviewMetrics.boxPadding
        )
    )
    /// Every commit is listed; folded, the first few and `N more commits · Show all`.
    private var showsAllCommits = false

    init(_ facts: MergeFacts, store: ReviewStore) {
        self.facts = facts
        self.store = store
        let wayRow = FlippedView()
        let titles: [(MergeWay, String)] = [(.mergeCommit, "Merge commit"), (.squash, "Squash"), (.rebase, "Rebase")]
        // The other worktrees of a linked workspace stay as they are: a yellow line says what they keep.
        let linked: [StackBody.Item] =
            facts.linkedWarning.map { warning in
                [
                    .init(
                        view: DialogParts.note(warning, color: Theme.Color.statusWaiting),
                        gapBefore: DesignTokens.Space.s6
                    )
                ]
            } ?? []
        let body = StackBody(
            [
                .init(view: summary, gapBefore: 0),
                .init(view: wayRow, gapBefore: DesignTokens.Space.s12, height: ReviewMetrics.wayHeight),
                .init(view: wayHint, gapBefore: DesignTokens.Space.s8),
                .init(view: message, gapBefore: 0),
                .init(view: explanation, gapBefore: DesignTokens.Space.s12),
            ] + linked + [
                .init(view: checkbox, gapBefore: DesignTokens.Space.s12, height: ReviewMetrics.checkboxRow),
                .init(view: afterHint, gapBefore: DesignTokens.Space.s2, indent: ReviewMetrics.checkboxHint),
            ]
        )
        view = DialogView(
            title: "Merge into",
            accessory: DialogParts.branch(facts.target),
            width: ReviewMetrics.dialogWidth,
            body: body,
            hint: "⌘↵ merge · Esc cancel",
            buttons: [DialogParts.cancel { store.closeDialog() }, run]
        )
        showCommits()
        for (choice, title) in titles {
            let button = ChromeButton(title, style: .plain) { [weak self] in self?.pick(choice) }
            ways.append(button)
            wayRow.addSubview(button)
        }
        message.onChange = { [weak self, weak store] text in
            guard let self, let store else { return }
            if self.way == .squash { store.squashMessage = text } else { store.mergeMessage = text }
        }
        checkbox.onChange = { [weak self] on in
            self?.deleteAfter = on
            self?.update()
        }
        run.onPress = { [weak self] in self?.merge() }
        view.onDefault = { [weak self] in self?.merge() }
        view.onCancel = { store.closeDialog() }
        view.requiresCommandForDefault = true
        WayLayout.attach(ways, to: wayRow)
        update()
    }

    /// Fills the summary box: the branches and counts, then the commits, folded when there are many.
    private func showCommits() {
        let mono = ReviewType.mono12
        let small = DesignTokens.Text.monoSmall.nsFont
        let line = RichText()
            .add("\(facts.branch) ", mono, Theme.Color.textPrimary)
            .add("→ ", mono, Theme.Color.textMuted)
            .add("\(facts.target)  ", mono, Theme.Color.textPrimary)
            .add(
                ReviewNaming.plural(facts.commits.count, "commit", "commits") + " · "
                    + ReviewNaming.plural(facts.fileCount, "file", "files") + " · ",
                small,
                Theme.Color.textMuted
            )
        let counts = RichText.counts(facts.additions, facts.deletions, font: small)
        line.value.append(counts.value)
        var rows: [(NSView, CGFloat)] = [(line.label(), ReviewMetrics.summaryRow)]
        let folds = facts.commits.count > ReviewMetrics.foldedCommits
        let shown = folds && !showsAllCommits ? Array(facts.commits.prefix(ReviewMetrics.foldedCommits)) : facts.commits
        for commit in shown {
            let row = BoxRow([
                .init(
                    view: TextLabel(
                        String(commit.hash.prefix(7)),
                        style: DesignTokens.Text.monoSmall,
                        color: Theme.Color.textMuted
                    )
                ),
                .init(
                    view: TextLabel(commit.subject, font: Typography.row, color: Theme.Color.textBody),
                    stretches: true,
                    gapBefore: DesignTokens.Space.s10
                ),
            ])
            rows.append((row, ReviewMetrics.commitRow))
        }
        if folds { rows.append((foldRow(), ReviewMetrics.commitRow)) }
        // Only the commits scroll when the dialog is short; the branches and Show fewer stay in place.
        summary.set(rows, list: (1..<1 + shown.count, ReviewMetrics.foldedCommits))
    }

    /// `35 more commits  Show all`, or `40 commits  Show fewer` once open.
    private func foldRow() -> NSView {
        let count = facts.commits.count
        let text =
            showsAllCommits
            ? ReviewNaming.plural(count, "commit", "commits")
            : ReviewNaming.plural(count - ReviewMetrics.foldedCommits, "more commit", "more commits")
        let toggle = ChromeButton(showsAllCommits ? "Show fewer" : "Show all", style: .link) { [weak self] in
            guard let self else { return }
            showsAllCommits.toggle()
            showCommits()
            view.bodyDidResize()
        }
        toggle.textFont = DesignTokens.Text.small.nsFont
        return BoxRow([
            .init(view: TextLabel(text, style: DesignTokens.Text.small, color: Theme.Color.textMuted)),
            .init(view: toggle, gapBefore: DesignTokens.Space.s10),
        ])
    }

    /// The parent's folder, `ws-3`, where a merge into it runs.
    private static func folderName(of facts: MergeFacts, store: ReviewStore?) -> String {
        store?.project?.workspace(at: facts.into.folder)?.folderName ?? facts.into.folder.lastPathComponent
    }

    /// The note under the message: why the merge cannot run, else what it does to the target.
    private static func explanation(of facts: MergeFacts, store: ReviewStore?) -> String {
        if let refusal = facts.refusal {
            refusal.reason + "."
        } else if facts.into.isParent {
            "Checked for conflicts first, \(facts.target) is not touched until it is clean. The merge "
                + "happens in \(folderName(of: facts, store: store)), where its claude works."
        } else if facts.uncommittedInTarget > 0 {
            "Checked for conflicts first, \(facts.target) is not touched until it is clean. Your "
                + ReviewNaming.plural(facts.uncommittedInTarget, "uncommitted change", "uncommitted changes")
                + " in \(facts.target) are put aside and come back after the merge."
        } else {
            "Checked for conflicts first, \(facts.target) is not touched until it is clean."
        }
    }

    /// Shows the message of the chosen way once it changes, so typing is not overwritten.
    private func showMessage() {
        message.isHidden = way == .rebase
        guard way != shownMessageWay, let store else { return }
        shownMessageWay = way
        switch way {
        case .mergeCommit: message.show(store.mergeMessage, purpose: "for the merge commit")
        case .squash: message.show(store.squashMessage, purpose: "for the squash commit")
        case .rebase: break
        }
    }

    private func pick(_ choice: MergeWay) {
        way = choice
        update()
    }

    /// The line under "Delete workspace after merge" with the current ticks.
    private func afterText() -> (String, RGBA) {
        var losses: [String] = []
        if facts.unsentNotes > 0 {
            losses.append(ReviewNaming.plural(facts.unsentNotes, "unsent note", "unsent notes"))
        }
        if !facts.uncommittedInWorkspace.isEmpty {
            losses.append(facts.uncommittedInWorkspace.joined(separator: ", ") + " (uncommitted)")
        }
        let name = facts.workspace.name
        if deleteAfter {
            return losses.isEmpty
                ? ("Removes the folder and the branch; ✻ \(name) keeps its last screen.", Theme.Color.textMuted)
                : ("Lost after the merge: " + losses.joined(separator: " and ") + ".", Theme.Color.statusWaiting)
        }
        // Drakkar removes an agent's workspace whose branch is wholly merged once nothing there can be
        // lost (SEC-5); a squash leaves the branch's own commits outside the target.
        if facts.workspace.createdBy == .agent, way != .squash {
            let removal = "Off: Drakkar removes it once it is clean and its claude is idle, with Undo."
            return (removal, Theme.Color.textMuted)
        }
        return ("Off: the workspace and ✻ \(name) stay; the branch is merged.", Theme.Color.textMuted)
    }

    private func update() {
        let commits = ReviewNaming.plural(facts.commits.count, "commit", "commits")
        for (index, button) in ways.enumerated() {
            let on = MergeWay.allCases[index] == way
            button.isOn = on
            button.textColor = on ? Theme.Color.textPrimary : Theme.Color.textBody
            (button.superview as? WayLayout)?.selected = ways.firstIndex { $0.isOn }
        }
        wayHint.stringValue =
            switch way {
            case .mergeCommit: "Keeps the \(commits) as they are and adds a merge commit on \(facts.target)."
            case .squash: "Turns the \(commits) into one new commit on \(facts.target), titled after the session."
            case .rebase: "Replays the \(commits) on top of \(facts.target): straight history, no merge commit."
            }
        explanation.stringValue = Self.explanation(of: facts, store: store)
        let (after, afterColor) = afterText()
        afterHint.stringValue = after
        afterHint.color = afterColor
        run.title =
            switch way {
            case .mergeCommit: "Merge"
            case .squash: "Squash and merge"
            case .rebase: "Rebase and merge"
            }
        run.toolTip = facts.refusal?.reason
        run.isEnabled = facts.refusal == nil
        showMessage()
        view.bodyDidResize()
    }

    private func merge() {
        guard let store, !store.isRunning else { return }
        run.isEnabled = false
        let way = way
        let deleteAfter = deleteAfter
        Task { [weak self] in
            await store.runMerge(way, deleteAfter: deleteAfter)
            self?.followRefusal()
        }
    }

    /// Shows why a merge that leaves this dialog up was refused, and gives Merge back when it can run.
    ///
    /// The parent got uncommitted changes, or another Merge or Delete of the workspace runs.
    private func followRefusal() {
        guard let store, case .merge(let current) = store.dialog else { return }
        facts = current
        update()
    }
}

/// Lays the three way buttons out in equal thirds, the chosen one with an accent border.
private final class WayLayout: FlippedView {
    var selected: Int? {
        didSet { needsDisplay = true }
    }
    private var buttons: [ChromeButton] = []

    static func attach(_ buttons: [ChromeButton], to row: FlippedView) {
        let layout = WayLayout()
        layout.buttons = buttons
        buttons.forEach(layout.addSubview)
        layout.autoresizingMask = [.width, .height]
        layout.frame = row.bounds
        row.addSubview(layout)
    }

    override func layout() {
        super.layout()
        let gap = ReviewMetrics.wayGap
        let width = (bounds.width - gap * CGFloat(max(0, buttons.count - 1))) / CGFloat(max(1, buttons.count))
        for (index, button) in buttons.enumerated() {
            button.frame = NSRect(x: CGFloat(index) * (width + gap), y: 0, width: width, height: bounds.height)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let radius = CGFloat(DesignTokens.Radius.sm)
        for (index, button) in buttons.enumerated() {
            let shape = NSBezierPath(
                roundedRect: button.frame.insetBy(dx: 0.5, dy: 0.5),
                xRadius: radius,
                yRadius: radius
            )
            if index == selected {
                Theme.Color.surfaceSelected.nsColor.setFill()
                shape.fill()
            }
            (index == selected ? Theme.Color.accent : Theme.Color.borderControl).nsColor.setStroke()
            shape.lineWidth = 1
            shape.stroke()
        }
    }
}
