import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// The confirmations of Review, centred over the window: Merge, Can't merge cleanly, Conflicts, Delete, Rollback.
@MainActor
enum ReviewDialogs {
    /// What the conflict dialog may open.
    struct Links {
        /// Opens Commit for the copy at a folder (the main checkout, a parent workspace or the workspace itself);
        /// the completion gets true once a commit was made.
        var commit: (URL, @escaping (Bool) -> Void) -> Void
    }

    /// The agent the words about `workspace` name: the one running in it, else the one it ran or would start.
    static func agent(of workspace: WorkspaceModel, in store: ReviewStore?) -> AgentKind {
        store?.agent(of: workspace)?.kind ?? store?.reviewedProject?.agent(of: workspace)
            ?? DrakkarCore.Settings().mainAgent
    }

    /// Builds the dialog for `dialog`; keep `owner` while it is shown, it holds the dialog's state.
    static func make(_ dialog: ReviewDialog, store: ReviewStore, links: Links) -> (view: DialogView, owner: AnyObject?)
    {
        switch dialog {
        case .merge(let facts):
            let owner = MergeDialog(facts, store: store)
            return (owner.view, owner)
        case .conflict(let facts):
            let owner = ConflictDialog(facts, store: store, links: links)
            return (owner.view, owner)
        case .conflicts(let facts):
            let owner = ConflictsDialog(facts, store: store)
            return (owner.view, owner)
        case .delete(let facts):
            let owner = DeleteDialog(facts, store: store)
            return (owner.view, owner)
        case .rollback(let facts):
            let owner = RollbackDialog(facts, store: store)
            return (owner.view, owner)
        case .trash(let facts):
            return (TrashFilesDialog.make(facts, store: store), nil)
        case .groupMerge(let facts):
            let owner = GroupMergeDialog(facts, store: store)
            return (owner.view, owner)
        }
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
        let body = StackBody(
            [
                .init(view: summary, gapBefore: 0),
                .init(view: wayRow, gapBefore: DesignTokens.Space.s12, height: ReviewMetrics.wayHeight),
                .init(view: wayHint, gapBefore: DesignTokens.Space.s8),
                .init(view: message, gapBefore: 0),
                .init(view: explanation, gapBefore: DesignTokens.Space.s12),
                .init(view: checkbox, gapBefore: DesignTokens.Space.s12, height: ReviewMetrics.checkboxRow),
                .init(view: afterHint, gapBefore: DesignTokens.Space.s2, indent: ReviewMetrics.checkboxHint),
            ]
        )
        view = DialogView(
            title: "Merge into",
            accessory: DialogParts.branch(facts.target),
            width: ReviewMetrics.dialogWidth,
            body: body,
            hint: [.confirm("merge"), .cancel],
            buttons: [DialogParts.cancel { store.closeDialog() }, run]
        )
        showCommits()
        for (choice, title) in titles {
            let button = ChromeButton(title, style: .plain) { [weak self] in self?.pick(choice) }
            if choice == .rebase, let reason = facts.into.rebaseRefusal {
                button.isEnabled = false
                button.toolTip = reason + "."
            }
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
                plural(facts.commits.count, "commit", "commits") + " · "
                    + plural(facts.fileCount, "file", "files") + " · ",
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
            ? plural(count, "commit", "commits")
            : plural(count - ReviewMetrics.foldedCommits, "more commit", "more commits")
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

    /// The parent's folder, where a merge into it runs, with its agent: `ws-3, where its Claude works`.
    private static func parentWords(of facts: MergeFacts, store: ReviewStore?) -> String {
        let parent = store?.reviewedProject?.workspace(at: facts.into.folder)
        let agent =
            parent.map { ReviewDialogs.agent(of: $0, in: store) } ?? store?.reviewedProject?.mainAgent
            ?? DrakkarCore.Settings().mainAgent
        return "\(parent?.folderName ?? facts.into.folder.lastPathComponent), where its \(agent.displayName) works"
    }

    /// The note under the message: why the merge cannot run, else what it does to the target.
    private static func explanation(of facts: MergeFacts, store: ReviewStore?) -> String {
        if let refusal = facts.refusal {
            refusal.reason + "."
        } else if facts.into.isParent {
            "Checked for conflicts first, \(facts.target) is not touched until it is clean. The merge "
                + "happens in \(parentWords(of: facts, store: store))."
        } else if facts.into.checkout == .nowhere {
            "Checked for conflicts first, \(facts.target) is not touched until it is clean. \(facts.target) is "
                + "not checked out anywhere, so the merge is written without a folder."
        } else if facts.uncommittedInTarget > 0 {
            "Checked for conflicts first, \(facts.target) is not touched until it is clean. Your uncommitted "
                + "changes in \(facts.target) stay in place. If the merge changes a file among them, or some are "
                + "staged, all of them are put aside and come back after it."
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
            losses.append(plural(facts.unsentNotes, "unsent note", "unsent notes"))
        }
        if !facts.unsavedInWorkspace.isEmpty {
            losses.append(facts.unsavedInWorkspace.map(\.path).joined(separator: ", ") + " (unsaved)")
        }
        if !facts.uncommittedInWorkspace.isEmpty {
            losses.append(facts.uncommittedInWorkspace.joined(separator: ", ") + " (uncommitted)")
        }
        let name = facts.workspace.name
        let agent = ReviewDialogs.agent(of: facts.workspace, in: store)
        if deleteAfter {
            guard let last = losses.last else {
                return (
                    "Removes the folder and the branch; \(agent.mark) \(name) keeps its last screen.",
                    Theme.Color.textMuted
                )
            }
            let listed = losses.count > 1 ? losses.dropLast().joined(separator: ", ") + " and " + last : last
            return ("Lost after the merge: " + listed + ".", Theme.Color.statusWaiting)
        }
        // Drakkar removes an agent's workspace whose branch is wholly merged once nothing there can be
        // lost (SEC-5); a squash leaves the branch's own commits outside the target.
        if facts.workspace.record.createdBy == .agent, way != .squash {
            let removal = "Off: Drakkar removes it once it is clean and its \(agent.displayName) is idle, with Undo."
            return (removal, Theme.Color.textMuted)
        }
        return ("Off: the workspace and \(agent.mark) \(name) stay; the branch is merged.", Theme.Color.textMuted)
    }

    private func update() {
        let commits = plural(facts.commits.count, "commit", "commits")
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
        afterHint.showMarked(after)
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
            await store.finish.runMerge(way, deleteAfter: deleteAfter)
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
final class WayLayout: FlippedView {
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
            shape.lineWidth = Metrics.borderWidth
            shape.stroke()
        }
    }
}
