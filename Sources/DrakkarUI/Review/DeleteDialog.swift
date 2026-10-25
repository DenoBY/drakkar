import AppKit
import DrakkarCore
import DrakkarState

/// Delete of a workspace, an agent's copy or an external worktree: the removal plan in order, what is
/// busy, the work lost with it and what happens to the branch.
///
/// Nothing that loses work goes without a tick: Delete stays off until "Delete this work too" is
/// checked, and an unmerged branch goes only with "Delete the branch too and lose N commits".
///
/// A linked workspace offers Delete both and Unlink instead: each member is listed under its project,
/// by the rules of its own repository, and the confirmations of all of them are one. It always goes through ``ReviewStore/runLinkedDelete(_:choice:)``: the ordinary
/// Delete would remove one half.
@MainActor
final class DeleteDialog {
    let view: DialogView
    private let facts: DeleteFacts
    private weak var store: ReviewStore?
    /// What the removal needs with the dialog's defaults: the busy worktrees and the work it loses.
    private let summary: RemovalSummary?
    private let blocked: String?
    private var losesWork = false
    private var losesBranch = false
    private let body = StackBody()
    private let run: FilledButton
    private let unlink = ChromeButton("Unlink", style: .secondary)

    init(_ facts: DeleteFacts, store: ReviewStore) {
        self.facts = facts
        self.store = store
        let isLinked = facts.link != nil
        switch isLinked ? facts.outcomeDeletingBoth(for: facts.defaultChoice) : facts.outcome {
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
        let kind = Self.kind(of: facts.removed.kind)
        let runTitle =
            isLinked
            ? "Delete both" : (summary?.isBusy == true ? "Delete anyway" : "Delete \(kind.noun)")
        run = FilledButton(runTitle, fill: Theme.Color.statusError)
        let cancel = DialogParts.cancel { store.closeDialog() }
        view = DialogView(
            title: "Delete \(kind.noun)",
            accessory: Self.accessory(kind, name: facts.workspace.name, link: Self.otherProject(of: facts)),
            width: ReviewMetrics.dialogWidth,
            body: body,
            hint: isLinked ? "Esc cancel" : "⌘↵ delete · Esc cancel",
            buttons: isLinked ? [cancel, unlink, run] : [cancel, run]
        )
        unlink.onPress = { [weak self] in self?.unlinkWorkspaces() }
        run.onPress = { [weak self] in self?.delete() }
        // Two ways out of a linked workspace, so neither is the default and ⌘↵ does nothing.
        if !isLinked { view.onDefault = { [weak self] in self?.delete() } }
        view.onCancel = { store.closeDialog() }
        view.requiresCommandForDefault = true
        update()
    }

    // MARK: - Choice

    /// The work the user must agree to lose: uncommitted files and commits on no branch, in removal order.
    private var lostEntries: [RemovalSummary.Entry] {
        summary?.entries.filter { $0.uncommittedFiles > 0 || $0.lostCommits > 0 } ?? []
    }

    /// True when Delete loses work only "Delete this work too" agrees to: the lost entries, or the
    /// agent-file edits of any worktree it removes, which git does not see.
    private var needsWorkTick: Bool {
        !lostEntries.isEmpty || !facts.lostAgentFiles.isEmpty
    }

    private var isLinked: Bool { facts.link != nil }

    /// True when the branch is in the main branch, or at the tip a squash merge took: it goes as Settings say.
    private var isBranchMerged: Bool {
        facts.removed.mergedIntoBase || facts.isSquashedAtTip
    }

    /// The other members of a linked workspace whose branch is not in their base.
    private var unmergedMembers: [LinkedRemoval] {
        facts.linkedMembers.filter { $0.removed.branch != nil && !$0.removed.mergedIntoBase }
    }

    private var offersBranchTick: Bool {
        (facts.removed.branch != nil && !isBranchMerged) || !unmergedMembers.isEmpty
    }

    /// Commits the branch tick loses, every member's together.
    private var lostWithBranches: Int {
        (facts.removed.branch != nil && !isBranchMerged ? facts.lostWithBranch : 0)
            + unmergedMembers.reduce(0) { $0 + $1.removed.uniqueCommits }
    }

    /// The branch the tick names: this workspace's, or the first unmerged member's.
    private var tickBranch: String? {
        facts.removed.branch != nil && !isBranchMerged ? facts.removed.branch : unmergedMembers.first?.removed.branch
    }

    private func outcome(for choice: RemovalChoice) -> DeleteOutcome {
        isLinked ? facts.outcomeDeletingBoth(for: choice) : facts.outcome(for: choice)
    }

    private var choice: RemovalChoice {
        var choice = facts.defaultChoice
        if losesBranch { choice.deleteBranch = .force }
        // The busy banner asks, and the button says Delete anyway.
        choice.confirmedBusy = true
        // The commits of the branch are agreed to with its own tick, the rest with "Delete this work too".
        choice.confirmedLosingWork = !needsWorkTick || losesWork
        return choice
    }

    private var canDelete: Bool {
        guard blocked == nil, !needsWorkTick || losesWork else { return false }
        return outcome(for: choice) == .ready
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
        if let banner = busyBanner() {
            add(banner)
        }
        let kind = Self.kind(of: facts.removed.kind)
        if let link = facts.link {
            add(DialogParts.note(linkIntro(link), color: Theme.Color.textBody))
            let here = store?.project.map { LinkNames.repository($0.project.root) } ?? ""
            add(DialogParts.caps("IN \(here.uppercased())"), height: ReviewMetrics.sectionTitleHeight)
            add(box(facts.children.map(childRow) + targetRows()), gap: DesignTokens.Space.s6)
            for member in facts.linkedMembers {
                add(DialogParts.caps("IN \(member.repository.uppercased())"), height: ReviewMetrics.sectionTitleHeight)
                add(box(member.children.map(childRow) + memberRows(member)), gap: DesignTokens.Space.s6)
            }
        } else {
            addPlan(kind, add)
        }
        if !isLinked { add(box(targetRows()), gap: DesignTokens.Space.s6) }
        let lost = lostRows()
        if !lost.isEmpty {
            add(DialogParts.caps("LOST WITH IT"), height: ReviewMetrics.sectionTitleHeight)
            let list = DialogBox(padding: NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0))
            list.background = nil
            list.border = nil
            list.set(lost.map { ($0, ReviewMetrics.lostRow) })
            add(list, gap: DesignTokens.Space.s6)
        }
        if needsWorkTick {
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
        if offersBranchTick, let branch = tickBranch {
            let commits = lostWithBranches
            let title =
                commits > 0
                ? "Delete the branch too and lose " + ReviewNaming.plural(commits, "commit", "commits")
                : "Delete the branch too"
            let tick = Checkbox(title, note: branch, isOn: losesBranch, font: Typography.row)
            tick.onChange = { [weak self] on in
                self?.losesBranch = on
                self?.update()
            }
            let hint =
                !losesBranch
                ? "Off: git branch -d only, which keeps a branch that is not merged."
                : commits > 0
                    ? "git branch -D: the " + ReviewNaming.plural(commits, "commit is", "commits are")
                        + " on no other branch and not on origin."
                    : "git branch -D: its commits stay on other branches or on origin."
            add(tick, height: ReviewMetrics.checkboxRow)
            add(DialogParts.note(hint), gap: DesignTokens.Space.s2, indent: ReviewMetrics.checkboxHint)
        }
        body.set(items)
        enableButtons()
        view.bodyDidResize()
    }

    private func enableButtons() {
        run.isEnabled = canDelete && store?.isRunning != true
        unlink.isEnabled = store?.isRunning != true
    }

    /// Returns the yellow box over the plan when a worktree is in use, `nil` when none is.
    private func busyBanner() -> NSView? {
        guard let summary, summary.isBusy else { return nil }
        let busy = summary.entries.filter { $0.busy.contains(where: \.needsConfirmation) }
        guard let first = busy.first else { return nil }
        let font = DesignTokens.Text.body.nsFont
        let mono = ReviewType.mono12
        let text = RichText()
        if busy.count > 1 {
            text.add(
                "\(busy.count) worktrees are in use — Delete anyway? Their programs stop and locks are cleared first.",
                font,
                Theme.Color.textBody
            )
        } else {
            let name = first.worktree.lastPathComponent
            let reason = first.busy.first(where: \.needsConfirmation)
            switch reason {
            // Delete stops no program outside Drakkar's tabs, a claude among them.
            case .process(_, let process):
                text.add(process, mono, Theme.Color.textPrimary)
                    .add(" runs in ", font, Theme.Color.textBody)
                    .add(name, mono, Theme.Color.textPrimary)
                    .add(" — Delete anyway? Its folder goes while it runs.", font, Theme.Color.textBody)
            case .foreignLock(let why):
                text.add(name, mono, Theme.Color.textPrimary)
                    .add(" is locked (\(why)) — Delete anyway? The lock is cleared first.", font, Theme.Color.textBody)
            case .drakkarTab:
                text.add(name, mono, Theme.Color.textPrimary)
                    .add(" is open in a tab — Delete anyway? Its programs stop first.", font, Theme.Color.textBody)
            case .setup(_, isFull: true):
                text.add("Full setup runs in ", font, Theme.Color.textBody)
                    .add(name, mono, Theme.Color.textPrimary)
                    .add(" — Delete anyway? It is stopped first.", font, Theme.Color.textBody)
            case .setup(let command, isFull: false):
                text.add("Setup ", font, Theme.Color.textBody)
                if !command.isEmpty {
                    text.add(command, mono, Theme.Color.textPrimary).add(" ", font, Theme.Color.textBody)
                }
                text.add("runs in ", font, Theme.Color.textBody)
                    .add(name, mono, Theme.Color.textPrimary)
                    .add(" — Delete anyway? It is stopped first.", font, Theme.Color.textBody)
            default:
                text.add("An agent is working in ", font, Theme.Color.textBody)
                    .add(name, mono, Theme.Color.textPrimary)
                    .add(" — Delete anyway? It is stopped first.", font, Theme.Color.textBody)
            }
        }
        return BusyBanner(text: text.value)
    }

    // MARK: - Rows

    /// What goes for a worktree that is not linked: the child workspaces that stay, the worktrees inside
    /// it first, then the worktree, or just REMOVED.
    private func addPlan(_ kind: Kind, _ add: (NSView, CGFloat, CGFloat?, CGFloat) -> Void) {
        let title = ReviewMetrics.sectionTitleHeight
        guard !facts.children.isEmpty || !keptChildren.isEmpty else {
            add(DialogParts.caps("REMOVED"), DesignTokens.Space.s12, title, 0)
            return
        }
        addKeptChildren(add)
        if !facts.children.isEmpty {
            let agents = facts.children.allSatisfy { if case .agent = $0.kind { true } else { false } }
            add(
                Self.sectionTitle(
                    agents ? "FIRST, THE AGENT WORKTREES IN IT" : "FIRST, THE WORKTREES IN IT",
                    count: facts.children.count
                ),
                DesignTokens.Space.s12,
                title,
                0
            )
            add(box(facts.children.map(childRow)), DesignTokens.Space.s6, nil, 0)
        }
        add(DialogParts.caps("THEN THE \(kind.noun.uppercased())"), DesignTokens.Space.s12, title, 0)
    }

    /// The child workspaces of the one deleted: they stay and become top-level.
    private var keptChildren: [WorkspaceModel] {
        guard facts.workspace.isWorkspace else { return [] }
        return store?.project?.children(of: facts.workspace) ?? []
    }

    /// THESE STAY: the child workspaces with their agents, each now merging into main.
    private func addKeptChildren(_ add: (NSView, CGFloat, CGFloat?, CGFloat) -> Void) {
        let kept = keptChildren
        guard !kept.isEmpty, let project = store?.project else { return }
        let main = project.main.branch ?? "main"
        let count = ReviewNaming.plural(kept.count, "child workspace", "child workspaces")
        let intro =
            "\(facts.workspace.folderName) has \(count). They stay: "
            + (kept.count == 1 ? "it becomes a workspace of its own" : "each becomes a workspace of its own")
            + " and merges into \(main)."
        add(DialogParts.note(intro, color: Theme.Color.textBody), DesignTokens.Space.s12, nil, 0)
        let title = Self.sectionTitle("THESE STAY", count: kept.count)
        add(title, DesignTokens.Space.s12, ReviewMetrics.sectionTitleHeight, 0)
        let rows: [NSView] = kept.map { child in
            let status = project.status(of: child)
            let dot = StatusDotView(
                project.tab(for: child) == nil ? .idle : status.dotStyle,
                diameter: Metrics.dotMedium
            )
            let detail = project.note(for: child) + " · merges into \(main)"
            return row(
                dot,
                child.branch ?? child.name,
                detail,
                color: status == .needsYou ? Theme.Color.statusWaiting : Theme.Color.textMuted
            )
        }
        add(box(rows), DesignTokens.Space.s6, nil, 0)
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

    /// An agent's copy inside: `⑂ agent-7c02   +2 commits · unmerged`.
    private func childRow(_ child: RemovedWorktree) -> NSView {
        let entry = summary?.entries.first { Self.same($0.worktree, child.path) }
        let busy = (entry?.busy ?? child.busy).first(where: \.needsConfirmation)
        let detail: String
        let color: RGBA
        if let busy {
            detail = Self.describe(busy)
            color = Theme.Color.statusWaiting
        } else if child.isMissing {
            detail = "folder missing"
            color = Theme.Color.textMuted
        } else if !child.uncommitted.isEmpty || (child.uniqueCommits > 0 && !child.mergedIntoBase) {
            var parts: [String] = []
            if !child.uncommitted.isEmpty {
                parts.append(ReviewNaming.plural(child.uncommitted.count, "uncommitted file", "uncommitted files"))
            }
            if child.uniqueCommits > 0 && !child.mergedIntoBase {
                parts.append(ReviewNaming.plural(child.uniqueCommits, "commit", "commits"))
            }
            detail = parts.joined(separator: " · ") + " · unmerged"
            color = Theme.Color.statusWaiting
        } else if child.mergedIntoBase, child.branch != nil {
            detail = "merged into \(facts.target)"
            color = Theme.Color.textMuted
        } else {
            detail = "clean"
            color = Theme.Color.textMuted
        }
        let icon: NSView =
            if case .agent = child.kind {
                PathIcon(PathIcon.fork, size: ReviewMetrics.forkIcon, color: Theme.Color.textMuted)
            } else {
                IconView(.folder, size: ReviewMetrics.dialogIcon, color: Theme.Color.textMuted)
            }
        return row(icon, child.name, detail, color: color)
    }

    /// The worktree itself: what agents left running there, teardown, folder, branch, tab.
    private func targetRows() -> [NSView] {
        var rows = facts.stoppedFirst.map(stoppedRow)
        if let teardown = facts.teardown {
            rows.append(
                row(
                    IconView(.terminal, size: ReviewMetrics.dialogIcon, color: Theme.Color.textMuted),
                    teardown,
                    "teardown runs when Undo is over",
                    color: Theme.Color.textMuted
                )
            )
        }
        rows.append(
            row(
                IconView(.folder, size: ReviewMetrics.dialogIcon, color: Theme.Color.textMuted),
                Self.shown(folder: facts.folder),
                facts.removed.isMissing
                    ? "already gone · git's entry" : (isLinked ? "folder" : "folder, all files in it"),
                color: Theme.Color.textMuted
            )
        )
        if let branch = facts.removed.branch {
            let (detail, color) = branchState()
            rows.append(
                row(
                    IconView(.branch, size: ReviewMetrics.dialogIcon, color: Theme.Color.statusRemote),
                    branch,
                    detail,
                    color: color
                )
            )
        }
        if let agent = facts.agent {
            let claude = agent == .claude
            rows.append(
                row(
                    TextLabel(
                        claude ? "✻" : "❯",
                        font: Typography.glyph,
                        color: claude ? Theme.Color.accent : Theme.Color.textMuted
                    ),
                    facts.workspace.name,
                    Self.note(claude: claude, busy: facts.agentBusy),
                    color: facts.agentBusy ? Theme.Color.statusWaiting : Theme.Color.textMuted
                )
            )
        }
        return rows
    }

    /// What happens to the agent's tab: claude keeps its last screen, a shell's tab closes.
    private static func note(claude: Bool, busy: Bool) -> String {
        switch (claude, busy) {
        case (true, true): "claude stops · last screen stays"
        case (true, false): "last screen stays"
        case (false, true): "tab closes, shell stops"
        case (false, false): "tab closes"
        }
    }

    /// What happens to the branch with the current ticks.
    ///
    /// A branch that stays under children that stay is no lost work: its commits are in theirs.
    private func branchState() -> (String, RGBA) {
        let kept = keptChildren
        if !kept.isEmpty, !isBranchMerged, !losesBranch {
            return ("kept · in " + kept.map(\.name).joined(separator: ", "), Theme.Color.textMuted)
        }
        return branchState(merged: isBranchMerged, base: facts.target)
    }

    /// What happens to a branch measured against `base`; a linked workspace names the base of each.
    private func branchState(merged: Bool, base: String) -> (String, RGBA) {
        if merged {
            return facts.defaultChoice.deleteBranch == .keep
                ? ("merged into \(base) · kept", Theme.Color.textMuted)
                : ("merged into \(base) · deleted", Theme.Color.statusDone)
        }
        if losesBranch { return ("deleted with its commits", Theme.Color.statusError) }
        return (isLinked ? "not merged into \(base) · kept" : "not merged · kept", Theme.Color.statusWaiting)
    }

    /// A program an agent left running in a worktree removed: Delete stops it first, unasked.
    private func stoppedRow(_ process: (pid: Int32, name: String)) -> NSView {
        row(
            IconView(.terminal, size: ReviewMetrics.dialogIcon, color: Theme.Color.textMuted),
            process.name,
            "left by an agent · stopped first (pid \(process.pid))",
            color: Theme.Color.textMuted
        )
    }

    /// Another project's member of a linked workspace: what agents left running there, teardown, folder,
    /// branch, tab.
    private func memberRows(_ member: LinkedRemoval) -> [NSView] {
        var rows = member.stoppedFirst.map(stoppedRow)
        if let teardown = member.teardown {
            rows.append(
                row(
                    IconView(.terminal, size: ReviewMetrics.dialogIcon, color: Theme.Color.textMuted),
                    teardown,
                    "teardown runs when Undo is over",
                    color: Theme.Color.textMuted
                )
            )
        }
        let folder = (member.removed.path.path(percentEncoded: false) as NSString).abbreviatingWithTildeInPath
        rows.append(
            row(
                IconView(.folder, size: ReviewMetrics.dialogIcon, color: Theme.Color.textMuted),
                folder,
                member.removed.isMissing ? "already gone · git's entry" : "folder",
                color: Theme.Color.textMuted
            )
        )
        if let branch = member.removed.branch {
            let (detail, color) = branchState(merged: member.removed.mergedIntoBase, base: member.base)
            rows.append(
                row(
                    IconView(.branch, size: ReviewMetrics.dialogIcon, color: Theme.Color.statusRemote),
                    branch,
                    detail,
                    color: color
                )
            )
        }
        if let agent = member.agent {
            let claude = agent == .claude
            rows.append(
                row(
                    TextLabel(
                        claude ? "✻" : "❯",
                        font: Typography.glyph,
                        color: claude ? Theme.Color.accent : Theme.Color.textMuted
                    ),
                    member.removed.name,
                    Self.note(claude: claude, busy: member.agentBusy),
                    color: member.agentBusy ? Theme.Color.statusWaiting : Theme.Color.textMuted
                )
            )
        }
        return rows
    }

    /// The sentence over a linked workspace's lists.
    private func linkIntro(_ link: WorkspaceLink) -> String {
        let name = facts.workspace.name
        guard !facts.linkedMembers.isEmpty else {
            return "The other copies of \(name) are gone. Delete this one and the link, "
                + "or unlink it and keep it as an ordinary workspace."
        }
        let count = facts.linkedMembers.count + 1
        let projects = count == 2 ? "two projects" : "\(count) projects"
        let copies = count == 2 ? "both copies" : "every copy"
        let kept = count == 2 ? "both" : "all of them"
        return "\(name) lives in \(projects). Delete \(copies), or unlink them and keep \(kept) as ordinary workspaces."
    }

    /// `⚠ 3 uncommitted files in ws-4: app/Auth.php, …   Review`, unsent notes first, agent-file edits
    /// last: `⚠ 2 synced files in agent-7c02 not carried to ws-4: CLAUDE.md, .claude/skills/…   Review`.
    private func lostRows() -> [NSView] {
        var rows: [NSView] = []
        let font = DesignTokens.Text.body.nsFont
        func row(_ text: RichText, review path: URL? = nil) -> NSView {
            var parts: [BoxRow.Part] = [
                .init(
                    view: PathIcon(PathIcon.warning, size: ReviewMetrics.dialogIcon, color: Theme.Color.statusWaiting),
                    width: ReviewMetrics.iconColumn
                ),
                .init(view: text.label(), stretches: true),
            ]
            if let path, let copy = copy(at: path) {
                let review = ChromeButton("Review", style: .link) { [weak self] in self?.review(copy) }
                review.textFont = DesignTokens.Text.small.nsFont
                parts.append(.init(view: review))
            }
            return BoxRow(parts)
        }
        if facts.unsentNotes > 0 {
            rows.append(
                row(
                    RichText()
                        .add(
                            ReviewNaming.plural(facts.unsentNotes, "note", "notes") + " not sent to ",
                            font,
                            Theme.Color.textBody
                        )
                        .add("✻ ", font, Theme.Color.accent)
                        .add("claude", font, Theme.Color.textBody)
                )
            )
        }
        for entry in lostEntries {
            let name = entry.worktree.lastPathComponent
            if entry.uncommittedFiles > 0 {
                let files = removedWorktree(at: entry.worktree)?.uncommitted ?? []
                let shown = files.prefix(2).joined(separator: ", ") + (files.count > 2 ? ", …" : "")
                let text = RichText().add(
                    ReviewNaming.plural(entry.uncommittedFiles, "uncommitted file", "uncommitted files")
                        + " in \(name)" + (shown.isEmpty ? "" : ": "),
                    font,
                    Theme.Color.textBody
                )
                if !shown.isEmpty { text.add(shown, DesignTokens.Text.monoSmall.nsFont, Theme.Color.textMuted) }
                rows.append(row(text, review: entry.worktree))
            }
            if entry.lostCommits > 0 {
                let place = entry.branch == nil ? " — detached, on no branch" : " — on no other branch"
                rows.append(
                    row(
                        RichText().add(
                            ReviewNaming.plural(entry.lostCommits, "commit", "commits") + " only in \(name)" + place,
                            font,
                            Theme.Color.textBody
                        ),
                        review: entry.worktree
                    )
                )
            }
        }
        for lost in facts.lostAgentFiles {
            rows.append(row(agentFilesText(lost, font: font), review: lost.worktree))
        }
        return rows
    }

    private func agentFilesText(_ lost: LostAgentFiles, font: NSFont) -> RichText {
        let shown = lost.paths.prefix(2).joined(separator: ", ") + (lost.paths.count > 2 ? ", …" : "")
        let text = RichText().add(lost.summary + (shown.isEmpty ? "" : ": "), font, Theme.Color.textBody)
        if !shown.isEmpty { text.add(shown, DesignTokens.Text.monoSmall.nsFont, Theme.Color.textMuted) }
        return text
    }

    // MARK: - Actions

    private func review(_ copy: WorkspaceModel) {
        guard let store else { return }
        store.closeDialog()
        store.review(copy)
    }

    private func delete() {
        guard let store, !store.isRunning, canDelete else { return }
        run.isEnabled = false
        let choice = choice
        let isLinked = isLinked
        Task { [weak self] in
            if isLinked {
                await store.runLinkedDelete(.deleteBoth, choice: choice)
            } else {
                await store.runDelete(choice: choice)
            }
            // A refusal that leaves this dialog up, such as a Merge of it still running, gives Delete back;
            // a dialog with the new state replaces this one.
            self?.enableButtons()
        }
    }

    private func unlinkWorkspaces() {
        guard let store, !store.isRunning, isLinked else { return }
        let choice = choice
        Task { await store.runLinkedDelete(.unlink, choice: choice) }
    }

    // MARK: - Lookups

    private func removedWorktree(at path: URL) -> RemovedWorktree? {
        let members = facts.linkedMembers.flatMap { [$0.removed] + $0.children }
        return ([facts.removed] + facts.children + members).first { Self.same($0.path, path) }
    }

    /// The project the `⇄` chip names: the first other member's.
    private static func otherProject(of facts: DeleteFacts) -> String? {
        facts.link.flatMap { LinkNames.otherProject(of: $0, besides: facts.workspace) }
    }

    private func copy(at path: URL) -> WorkspaceModel? {
        guard let project = store?.project else { return nil }
        if let found = project.workspace(at: path) { return found }
        return
            ([project.main] + project.workspaces + project.agentWorktrees.values.flatMap(\.self)
            + project.externalWorktrees)
            .first { Self.same($0.path, path) }
    }

    private static func same(_ one: URL, _ other: URL) -> Bool {
        func key(_ url: URL) -> String {
            let path = url.standardizedFileURL.path(percentEncoded: false)
            return path.hasSuffix("/") && path.count > 1 ? String(path.dropLast()) : path
        }
        return key(one) == key(other)
    }

    /// An absolute folder with the home folder as `~`.
    private static func shown(folder: String) -> String {
        folder.hasPrefix("/") ? (folder as NSString).abbreviatingWithTildeInPath : folder
    }

    /// True when a busy process is an agent outside Drakkar's tabs, by the command it was started as.
    private static func runsAgent(_ program: String) -> Bool {
        program == AgentKind.claude.name
    }

    private static func describe(_ reason: BusyReason) -> String {
        switch reason {
        case .process(let pid, let name) where runsAgent(name): "\(name) · working (pid \(pid))"
        case .process(let pid, let name): "\(name) · running (pid \(pid))"
        case .drakkarTab: "open in a tab"
        case .claudeLock: "claude · working"
        case .foreignLock(let why): "locked: \(why)"
        case .setup(_, isFull: true): "full setup · running"
        case .setup(let command, isFull: false): command.isEmpty ? "setup · running" : "setup \(command) · running"
        case .leftBehind(let pid, let name): "\(name) · stopped first (pid \(pid))"
        }
    }

    // MARK: - Kind

    private enum Kind {
        case workspace, agent, external

        var noun: String {
            switch self {
            case .workspace: "workspace"
            case .agent: "agent worktree"
            case .external: "worktree"
            }
        }
    }

    private static func kind(of kind: WorktreeKind) -> Kind {
        switch kind {
        case .agent: .agent
        case .external: .external
        case .main, .workspace, .legacyWorkspace: .workspace
        }
    }

    /// `✻ ws-4` for a workspace (`✻ ws-3 ⇄ frontend` when linked), `⑂ agent-7c02` for an agent's copy,
    /// the name alone otherwise.
    private static func accessory(_ kind: Kind, name: String, link: String?) -> NSView {
        let label = TextLabel(name, font: Typography.monoRow, color: Theme.Color.textPrimary)
        switch kind {
        case .workspace:
            var parts: [(NSView, CGFloat)] = [
                (TextLabel("✻", font: Typography.glyph, color: Theme.Color.accent), 0),
                (label, DesignTokens.Space.s6),
            ]
            if let link {
                let chip = LinkChip()
                chip.show(project: link, pressable: false)
                parts.append((chip, LinkChipMetrics.nameGap))
            }
            return InlineRow(parts)
        case .agent:
            return InlineRow([
                (PathIcon(PathIcon.fork, size: ReviewMetrics.forkIcon, color: Theme.Color.textMuted), 0),
                (label, DesignTokens.Space.s6),
            ])
        case .external:
            return label
        }
    }

    /// A caps title with a count at the right: `FIRST, THE AGENT WORKTREES IN IT   2`.
    private static func sectionTitle(_ title: String, count: Int) -> NSView {
        BoxRow([
            .init(view: DialogParts.caps(title), stretches: true),
            .init(view: TextLabel("\(count)", style: DesignTokens.Text.caption, color: Theme.Color.textMuted)),
        ])
    }
}

/// The yellow box over the plan when a worktree of the removal is in use.
private final class BusyBanner: FlippedView, DialogBody {
    private let icon = PathIcon(PathIcon.warning, size: ReviewMetrics.dialogIcon, color: Theme.Color.statusWaiting)
    private let label: TextLabel

    init(text: NSAttributedString) {
        label = TextLabel("", style: DesignTokens.Text.body, color: Theme.Color.textBody).wraps()
        label.attributedStringValue = text
        super.init(frame: .zero)
        addSubview(icon)
        addSubview(label)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private var textX: CGFloat {
        ReviewMetrics.bannerInsets.left + ReviewMetrics.dialogIcon + ReviewMetrics.bannerIconGap
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        let insets = ReviewMetrics.bannerInsets
        return insets.top + label.fittingHeight(width: width - textX - insets.right) + insets.bottom
    }

    override func layout() {
        super.layout()
        let insets = ReviewMetrics.bannerInsets
        let line = DesignTokens.Text.body.lineHeight
        icon.frame = NSRect(
            x: insets.left,
            y: insets.top + (line - ReviewMetrics.dialogIcon) / 2,
            width: ReviewMetrics.dialogIcon,
            height: ReviewMetrics.dialogIcon
        )
        let width = bounds.width - textX - insets.right
        label.frame = NSRect(x: textX, y: insets.top, width: width, height: label.fittingHeight(width: width))
    }

    override func draw(_ dirtyRect: NSRect) {
        let radius = CGFloat(DesignTokens.Radius.md)
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
        let color = Theme.Color.statusWaiting.nsColor
        color.withAlphaComponent(ReviewMetrics.bannerFillAlpha).setFill()
        shape.fill()
        color.withAlphaComponent(ReviewMetrics.bannerBorderAlpha).setStroke()
        shape.lineWidth = 1
        shape.stroke()
    }
}
