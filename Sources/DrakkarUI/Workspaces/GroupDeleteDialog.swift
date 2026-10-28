import AppKit
import DrakkarCore
import DrakkarState

/// Delete of a workspace of a folder of several repositories: every project's worktree by the rules of its
/// own repository, then the folder, all with one confirmation and one Undo.
///
/// Each project is listed under its name, the root's own worktree last; files in the folder that no project
/// holds keep the folder and are listed too. Nothing that loses work goes without a tick, as in Delete of
/// one workspace.
@MainActor
final class GroupDeleteDialog {
    private let view: DialogView
    private let facts: GroupDeleteFacts
    private weak var store: ReviewStore?
    /// What the removal needs with the dialog's defaults: the busy worktrees and the work it loses.
    private let summary: RemovalSummary?
    private let blocked: String?
    private var losesWork = false
    private var losesBranches = false
    private let body = StackBody()
    private let run: FilledButton
    /// The caller does not hold the dialog, yet its buttons run through it.
    private var openSelf: GroupDeleteDialog?

    init(_ facts: GroupDeleteFacts, store: ReviewStore) {
        self.facts = facts
        self.store = store
        switch facts.outcome(for: facts.defaultChoice) {
        case .ready:
            summary = nil
            blocked = nil
        case .needsConfirmation(let found):
            summary = found
            blocked = nil
        case .blocked(let reason):
            summary = nil
            blocked = reason
        }
        let title = facts.copyFolder == nil ? "Delete workspace" : "Delete agent worktree"
        run = FilledButton(summary?.isBusy == true ? "Delete anyway" : title, fill: Theme.Color.statusError)
        let cancel = ChromeButton("Cancel", style: .plain)
        let label = TextLabel(facts.workspace.name, font: Typography.monoRow, color: Theme.Color.textPrimary)
        view = DialogView(
            title: title,
            accessory: InlineRow([
                (TextLabel("✻", font: Typography.glyph, color: Theme.Color.accent), 0),
                (label, DesignTokens.Space.s6),
            ]),
            width: ReviewMetrics.dialogWidth,
            body: body,
            hint: "⌘↵ delete · Esc cancel",
            buttons: [cancel, run]
        )
        cancel.onPress = { [weak self] in self?.close() }
        run.onPress = { [weak self] in self?.delete() }
        view.onDefault = { [weak self] in self?.delete() }
        view.onCancel = { [weak self] in self?.close() }
        view.requiresCommandForDefault = true
        update()
    }

    func show(in window: NSWindow) {
        openSelf = self
        view.show(in: window)
    }

    private func close() {
        view.close()
        openSelf = nil
    }

    // MARK: - Choice

    /// Every project's worktree in the order Delete removes them: the root's own last.
    private var removals: [ProjectRemoval] {
        facts.members + (facts.root.map { [$0] } ?? [])
    }

    /// The work the user must agree to lose: uncommitted files and commits on no branch.
    private var lostEntries: [RemovalSummary.Entry] {
        summary?.entries.filter { $0.uncommittedFiles > 0 || $0.lostCommits > 0 } ?? []
    }

    /// The projects whose branch is not in their base.
    private var unmerged: [ProjectRemoval] {
        removals.filter { $0.removed.branch != nil && !$0.removed.mergedIntoBase }
    }

    /// Commits the branch tick loses, every project's together, with those of the agents' copies inside.
    private var lostWithBranches: Int {
        removals.reduce(0) { $0 + $1.lostWithBranch }
    }

    private var choice: RemovalChoice {
        var choice = facts.defaultChoice
        if losesBranches { choice.deleteBranch = .force }
        // The busy line asks, and the button says Delete anyway.
        choice.confirmedBusy = true
        choice.confirmedLosingWork = lostEntries.isEmpty || losesWork
        return choice
    }

    private var canDelete: Bool {
        guard blocked == nil, lostEntries.isEmpty || losesWork else { return false }
        return facts.outcome(for: choice) == .ready
    }

    // MARK: - Body

    private func update() {
        var items: [StackBody.Item] = []
        func add(_ view: NSView, gap: CGFloat = DesignTokens.Space.s12, height: CGFloat? = nil, indent: CGFloat = 0) {
            items.append(.init(view: view, gapBefore: gap, indent: indent, height: height))
        }
        if let blocked {
            add(DialogParts.note(blocked, color: Theme.Color.statusError))
        }
        if let busy = busyText() {
            add(DialogParts.note(busy, color: Theme.Color.statusWaiting))
        }
        add(DialogParts.note(intro(), color: Theme.Color.textBody))
        for removal in removals {
            add(DialogParts.caps(removal.repository.uppercased()), height: ReviewMetrics.sectionTitleHeight)
            add(box(rows(of: removal)), gap: DesignTokens.Space.s6)
        }
        if !facts.keptFiles.isEmpty {
            add(DialogParts.caps("THESE KEEP THE FOLDER"), height: ReviewMetrics.sectionTitleHeight)
            let files = facts.keptFiles.map { name in
                row(
                    IconView(.file, size: ReviewMetrics.dialogIcon, color: Theme.Color.textMuted),
                    name,
                    "in no project · stays",
                    color: Theme.Color.statusWaiting
                )
            }
            add(box(files), gap: DesignTokens.Space.s6)
        }
        let lost = lostRows()
        if !lost.isEmpty {
            add(DialogParts.caps("LOST WITH IT"), height: ReviewMetrics.sectionTitleHeight)
            let list = DialogBox(padding: NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0))
            list.background = nil
            list.border = nil
            list.set(lost.map { ($0, ReviewMetrics.lostRow) })
            add(list, gap: DesignTokens.Space.s6)
            let tick = Checkbox("Delete this work too", isOn: losesWork, font: Typography.row)
            tick.onChange = { [weak self] on in
                self?.losesWork = on
                self?.update()
            }
            add(tick, gap: DesignTokens.Space.s8, height: ReviewMetrics.checkboxRow)
            add(
                DialogParts.note("Without the tick nothing is deleted: Delete stays off."),
                gap: DesignTokens.Space.s2,
                indent: ReviewMetrics.checkboxHint
            )
        }
        if let first = unmerged.first?.removed.branch {
            let commits = lostWithBranches
            let title =
                commits > 0
                ? "Delete the branches too and lose " + ReviewNaming.plural(commits, "commit", "commits")
                : "Delete the branches too"
            let tick = Checkbox(title, note: first, isOn: losesBranches, font: Typography.row)
            tick.onChange = { [weak self] on in
                self?.losesBranches = on
                self?.update()
            }
            add(tick, height: ReviewMetrics.checkboxRow)
            add(
                DialogParts.note(
                    losesBranches
                        ? "git branch -D in every project."
                        : "Off: git branch -d only, which keeps a branch that is not merged."
                ),
                gap: DesignTokens.Space.s2,
                indent: ReviewMetrics.checkboxHint
            )
        }
        body.set(items)
        run.isEnabled = canDelete && store?.isRunning != true
        view.bodyDidResize()
    }

    /// The sentence over the lists.
    private func intro() -> String {
        if facts.copyFolder != nil {
            let projects = ReviewNaming.plural(removals.count, "project", "projects")
            return "\(facts.workspace.name) holds the copies of \(projects). Delete removes each, then the folder. "
                + "One Undo brings all of it back."
        }
        let count = facts.members.count
        let projects = ReviewNaming.plural(count, "project", "projects")
        let folder = facts.keptFiles.isEmpty ? "then the folder" : "then the links to the root; the folder stays"
        return "\(facts.workspace.name) holds \(projects). Delete removes each project's worktree, \(folder). "
            + "One Undo brings all of it back."
    }

    /// `web is open in a tab — Delete anyway?`, for the first project in use.
    private func busyText() -> String? {
        guard let summary, summary.isBusy,
            let first = summary.entries.first(where: { $0.busy.contains(where: \.needsConfirmation) })
        else { return nil }
        return "\(first.worktree.lastPathComponent) is in use — Delete anyway? Its programs stop first."
    }

    private func box(_ rows: [NSView]) -> DialogBox {
        let box = DialogBox(padding: ReviewMetrics.removedBoxInsets)
        box.set(rows.map { ($0, ReviewMetrics.boxRow) })
        return box
    }

    private func row(_ icon: NSView, _ name: String, _ detail: String, color: RGBA) -> NSView {
        let label = TextLabel(name, font: ReviewType.mono12, color: Theme.Color.textPrimary)
        label.lineBreakMode = .byTruncatingMiddle
        return BoxRow([
            .init(view: icon, width: ReviewMetrics.iconColumn),
            .init(view: label, stretches: true),
            .init(view: TextLabel(detail, style: DesignTokens.Text.small, color: color)),
        ])
    }

    /// One project's worktree: teardown, folder, branch, the agent's tab.
    private func rows(of removal: ProjectRemoval) -> [NSView] {
        var rows: [NSView] = removal.stoppedFirst.map { process in
            row(
                IconView(.terminal, size: ReviewMetrics.dialogIcon, color: Theme.Color.textMuted),
                process.name,
                "left by an agent · stopped first (pid \(process.pid))",
                color: Theme.Color.textMuted
            )
        }
        if let teardown = removal.teardown {
            rows.append(
                row(
                    IconView(.terminal, size: ReviewMetrics.dialogIcon, color: Theme.Color.textMuted),
                    teardown,
                    "teardown runs when Undo is over",
                    color: Theme.Color.textMuted
                )
            )
        }
        let folder = (removal.removed.path.path(percentEncoded: false) as NSString).abbreviatingWithTildeInPath
        rows.append(
            row(
                IconView(.folder, size: ReviewMetrics.dialogIcon, color: Theme.Color.textMuted),
                folder,
                removal.removed.isMissing ? "already gone · git's entry" : detail(of: removal),
                color: removal.removed.uncommitted.isEmpty ? Theme.Color.textMuted : Theme.Color.statusWaiting
            )
        )
        if let branch = removal.removed.branch {
            let (detail, color) = branchState(of: removal)
            rows.append(
                row(
                    IconView(.branch, size: ReviewMetrics.dialogIcon, color: Theme.Color.statusRemote),
                    branch,
                    detail,
                    color: color
                )
            )
        }
        if let agent = removal.agent {
            let claude = agent == .claude
            rows.append(
                row(
                    TextLabel(
                        claude ? "✻" : "❯",
                        font: Typography.glyph,
                        color: claude ? Theme.Color.accent : Theme.Color.textMuted
                    ),
                    facts.workspace.name,
                    claude ? "last screen stays" : "tab closes",
                    color: removal.agentBusy ? Theme.Color.statusWaiting : Theme.Color.textMuted
                )
            )
        }
        return rows
    }

    /// What the folder of a project's worktree holds besides its commits.
    private func detail(of removal: ProjectRemoval) -> String {
        let files = removal.removed.uncommitted.count
        return files == 0 ? "worktree" : ReviewNaming.plural(files, "uncommitted file", "uncommitted files")
    }

    /// What happens to a project's branch with the current ticks, against the base it was made from.
    private func branchState(of removal: ProjectRemoval) -> (String, RGBA) {
        if removal.removed.mergedIntoBase {
            return facts.defaultChoice.deleteBranch == .keep
                ? ("merged into \(removal.base) · kept", Theme.Color.textMuted)
                : ("merged into \(removal.base) · deleted", Theme.Color.statusDone)
        }
        if losesBranches { return ("deleted with its commits", Theme.Color.statusError) }
        return ("not merged into \(removal.base) · kept", Theme.Color.statusWaiting)
    }

    /// `⚠ 3 uncommitted files in web`, `⚠ 2 commits only in api — on no other branch`.
    private func lostRows() -> [NSView] {
        let font = DesignTokens.Text.body.nsFont
        func row(_ text: String) -> NSView {
            BoxRow([
                .init(
                    view: PathIcon(PathIcon.warning, size: ReviewMetrics.dialogIcon, color: Theme.Color.statusWaiting),
                    width: ReviewMetrics.iconColumn
                ),
                .init(view: RichText().add(text, font, Theme.Color.textBody).label(), stretches: true),
            ])
        }
        var rows: [NSView] = []
        for entry in lostEntries {
            let name = entry.worktree.lastPathComponent
            if entry.uncommittedFiles > 0 {
                rows.append(
                    row(
                        ReviewNaming.plural(entry.uncommittedFiles, "uncommitted file", "uncommitted files")
                            + " in \(name)"
                    )
                )
            }
            if entry.lostCommits > 0 {
                let place = entry.branch == nil ? " — detached, on no branch" : " — on no other branch"
                rows.append(
                    row(ReviewNaming.plural(entry.lostCommits, "commit", "commits") + " only in \(name)" + place)
                )
            }
        }
        return rows
    }

    // MARK: - Actions

    private func delete() {
        guard let store, !store.isRunning, canDelete else { return }
        let facts = facts
        let choice = choice
        close()
        Task { await store.runGroupDelete(facts, choice: choice) }
    }
}
