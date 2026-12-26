import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// Delete of a workspace, an agent's copy or an external worktree: the removal plan in order, what is
/// busy, the work lost with it and what happens to the branch.
@MainActor
final class DeleteDialog {
    let view: DialogView
    private let facts: DeleteFacts
    private weak var store: ReviewStore?
    private var consent: DeleteConsent
    private let body = StackBody()
    private let run: FilledButton

    init(_ facts: DeleteFacts, store: ReviewStore) {
        self.facts = facts
        self.store = store
        consent = DeleteConsent(facts)
        let kind = Self.kind(of: facts.removed.kind)
        let runTitle = consent.summary?.isBusy == true ? "Delete anyway" : "Delete \(kind.noun)"
        run = FilledButton(runTitle, fill: Theme.Color.statusError)
        let cancel = DialogParts.cancel { store.closeDialog() }
        view = Self.card(
            title: "Delete \(kind.noun)",
            accessory: Self.accessory(
                kind,
                name: facts.workspace.name,
                agent: ReviewDialogs.agent(of: facts.workspace, in: store)
            ),
            body: body,
            buttons: [cancel, run]
        )
        run.onPress = { [weak self] in self?.delete() }
        view.onDefault = { [weak self] in self?.delete() }
        view.onCancel = { store.closeDialog() }
        update()
    }

    /// The dialog's card, which deletes on ⌘↵ only, as every deletion does.
    static func card(title: String, accessory: NSView?, body: any DialogBody, buttons: [ChromeButton]) -> DialogView {
        let view = DialogView(
            title: title,
            accessory: accessory,
            width: ReviewMetrics.dialogWidth,
            body: body,
            hint: [.confirm("delete"), .cancel],
            buttons: buttons
        )
        view.requiresCommandForDefault = true
        return view
    }

    // MARK: - Body

    private func update() {
        var items: [StackBody.Item] = []
        func add(_ view: NSView, gap: CGFloat = DesignTokens.Space.s12, height: CGFloat? = nil, indent: CGFloat = 0) {
            items.append(.init(view: view, gapBefore: gap, indent: indent, height: height))
        }
        if let blocked = consent.blocked {
            add(DialogParts.note(blocked, color: Theme.Color.statusError))
        }
        if let banner = busyBanner() {
            add(banner)
        }
        let kind = Self.kind(of: facts.removed.kind)
        addPlan(kind, add)
        add(DeleteDialogParts.box(targetRows()), gap: DesignTokens.Space.s6)
        items += DeleteDialogParts.lostList(lostRows())
        items += DeleteDialogParts.ticks(of: consent, worktreeNoun: kind.noun) { [weak self] tick, isOn in
            self?.consent.set(tick, to: isOn)
            self?.update()
        }
        body.set(items)
        enableButtons()
        view.bodyDidResize()
    }

    private func enableButtons() {
        run.isEnabled = consent.canDelete && store?.isRunning != true
    }

    /// Returns the yellow box over the plan when a worktree is in use, `nil` when none is.
    private func busyBanner() -> NSView? {
        guard let summary = consent.summary, summary.isBusy else { return nil }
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
            // Delete stops no program outside Drakkar's tabs, an agent among them.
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

    /// What goes for a worktree: the child workspaces that stay, the worktrees inside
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
        return store?.reviewedProject?.children(of: facts.workspace) ?? []
    }

    /// THESE STAY: the child workspaces with their agents, each now merging into main.
    private func addKeptChildren(_ add: (NSView, CGFloat, CGFloat?, CGFloat) -> Void) {
        let kept = keptChildren
        guard !kept.isEmpty, let project = store?.reviewedProject else { return }
        let main = project.main.branch ?? "main"
        let count = plural(kept.count, "child workspace", "child workspaces")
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
                project.tabs(for: child).isEmpty ? .idle : status.dotStyle,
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
        DeleteDialogParts.box(rows)
    }

    private func row(_ icon: NSView, _ name: String, _ detail: String, color: RGBA) -> NSView {
        DeleteDialogParts.row(icon, name, detail, color: color)
    }

    /// An agent's copy inside: `⑂ agent-7c02   +2 commits · unmerged`.
    private func childRow(_ child: RemovedWorktree) -> NSView {
        let entry = consent.summary?.entries.first { Self.same($0.worktree, child.path) }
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
                parts.append(plural(child.uncommitted.count, "uncommitted file", "uncommitted files"))
            }
            if child.uniqueCommits > 0 && !child.mergedIntoBase {
                parts.append(plural(child.uniqueCommits, "commit", "commits"))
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
                IconView(.worktree, size: ReviewMetrics.forkIcon, color: Theme.Color.textMuted)
            } else {
                DeleteDialogParts.icon(.folder)
            }
        return row(icon, child.name, detail, color: color)
    }

    /// The worktree itself: what agents left running there, teardown, folder, branch, tab.
    private func targetRows() -> [NSView] {
        var rows = facts.stoppedFirst.map(DeleteDialogParts.stoppedRow)
        if let teardown = facts.teardown {
            rows.append(DeleteDialogParts.teardownRow(teardown))
        }
        rows.append(
            row(
                DeleteDialogParts.icon(.folder),
                shown(folder: facts.folder),
                facts.removed.isMissing ? DeleteDialogWords.missingFolder : "folder, all files in it",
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
            rows.append(
                row(
                    TextLabel(mark: agent, font: Typography.glyph),
                    facts.workspace.name,
                    Self.note(agent, busy: facts.agentBusy),
                    color: facts.agentBusy ? Theme.Color.statusWaiting : Theme.Color.textMuted
                )
            )
        }
        return rows
    }

    /// What happens to the agent's tab: it closes, its program stopped.
    private static func note(_ agent: AgentKind, busy: Bool) -> String {
        switch (agent.isAgent, busy) {
        case (true, true): "\(agent.displayName) stops · tab closes"
        case (true, false): "tab closes"
        case (false, true): "tab closes, shell stops"
        case (false, false): "tab closes"
        }
    }

    /// What happens to the branch with the current ticks.
    ///
    /// A branch that stays under children that stay is no lost work: its commits are in theirs.
    private func branchState() -> (String, RGBA) {
        let kept = keptChildren
        if !kept.isEmpty, !facts.isBranchMerged, !consent.losesBranch {
            return ("kept · in " + kept.map(\.name).joined(separator: ", "), Theme.Color.textMuted)
        }
        if facts.isBranchMerged {
            let isKept = facts.defaultChoice.deleteBranch == .keep
            return (
                DeleteDialogWords.mergedBranch(into: facts.target, isKept: isKept),
                isKept ? Theme.Color.textMuted : Theme.Color.statusDone
            )
        }
        if consent.losesBranch { return (DeleteDialogWords.branchDeletedWithCommits, Theme.Color.statusError) }
        return ("not merged · kept", Theme.Color.statusWaiting)
    }

    /// `⚠ 3 uncommitted files in ws-4: app/Auth.php, …   Review`, unsent notes first, agent-file edits
    /// last: `⚠ 2 synced files in agent-7c02 not carried to ws-4: CLAUDE.md, .claude/skills/…   Review`.
    private func lostRows() -> [NSView] {
        var rows: [NSView] = []
        let font = DesignTokens.Text.body.nsFont
        func row(_ text: RichText, review path: URL? = nil) -> NSView {
            var parts: [BoxRow.Part] = [
                DeleteDialogParts.warningPart(),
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
            let agent = ReviewDialogs.agent(of: facts.workspace, in: store)
            rows.append(
                row(
                    RichText()
                        .add(
                            plural(facts.unsentNotes, "note", "notes") + " not sent to ",
                            font,
                            Theme.Color.textBody
                        )
                        .add("\(agent.mark) ", font, agent.markColor)
                        .add(agent.displayName, font, Theme.Color.textBody)
                )
            )
        }
        rows += unsavedRows(font: font)
        for entry in consent.lostEntries {
            if entry.uncommittedFiles > 0 {
                let files = removedWorktree(at: entry.worktree)?.uncommitted ?? []
                let shown = files.prefix(2).joined(separator: ", ") + (files.count > 2 ? ", …" : "")
                let text = RichText().add(
                    DeleteDialogWords.uncommitted(in: entry) + (shown.isEmpty ? "" : ": "),
                    font,
                    Theme.Color.textBody
                )
                if !shown.isEmpty { text.add(shown, DesignTokens.Text.monoSmall.nsFont, Theme.Color.textMuted) }
                rows.append(row(text, review: entry.worktree))
            }
            if entry.lostCommits > 0 {
                rows.append(
                    row(
                        RichText().add(DeleteDialogWords.lostCommits(in: entry), font, Theme.Color.textBody),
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

    /// `⚠ 2 unsaved files in ws-4: app/Routes.php, README.md   Save`, one row a worktree, and under them why the last
    /// Save left some unsaved.
    private func unsavedRows(font: NSFont) -> [NSView] {
        var copies: [URL] = []
        for file in facts.unsavedFiles where !copies.contains(where: { Self.same($0, file.copy) }) {
            copies.append(file.copy)
        }
        var rows: [NSView] = copies.map { copy in
            let paths = facts.unsavedFiles.filter { Self.same($0.copy, copy) }.map(\.path)
            let shown = paths.prefix(2).joined(separator: ", ") + (paths.count > 2 ? ", …" : "")
            let text = RichText()
                .add(
                    plural(paths.count, "unsaved file", "unsaved files")
                        + " in \(copy.lastPathComponent): ",
                    font,
                    Theme.Color.textBody
                )
                .add(shown, DesignTokens.Text.monoSmall.nsFont, Theme.Color.textMuted)
            let save = ChromeButton("Save", style: .link) { [weak self] in self?.saveUnsaved() }
            save.textFont = DesignTokens.Text.small.nsFont
            save.toolTip = "Write the files: they become uncommitted files, which Undo brings back"
            return BoxRow([
                DeleteDialogParts.warningPart(),
                .init(view: text.label(), stretches: true),
                .init(view: save),
            ])
        }
        if let failure = facts.unsavedFailure {
            let label = TextLabel(failure, style: DesignTokens.Text.small, color: Theme.Color.statusError)
            label.lineBreakMode = .byTruncatingTail
            label.toolTip = failure
            rows.append(
                BoxRow([.init(view: NSView(), width: ReviewMetrics.iconColumn), .init(view: label, stretches: true)])
            )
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

    /// Save in the row of unsaved files: a dialog with what the host reads after it replaces this one.
    private func saveUnsaved() {
        guard let store, !store.isRunning else { return }
        run.isEnabled = false
        Task { [weak self] in
            await store.finish.saveUnsavedFiles()
            self?.enableButtons()
        }
    }

    private func delete() {
        guard let store, !store.isRunning, consent.canDelete else { return }
        run.isEnabled = false
        let choice = consent.choice
        Task { [weak self] in
            await store.finish.runDelete(choice: choice)
            // A refusal that leaves this dialog up, such as a Merge of it still running, gives Delete back;
            // a dialog with the new state replaces this one.
            self?.enableButtons()
        }
    }

    // MARK: - Lookups

    private func removedWorktree(at path: URL) -> RemovedWorktree? {
        return ([facts.removed] + facts.children).first { Self.same($0.path, path) }
    }

    private func copy(at path: URL) -> WorkspaceModel? {
        guard let project = store?.reviewedProject else { return nil }
        if let found = project.workspace(at: path) { return found }
        return
            ([project.main] + project.workspaces + project.agentWorktrees.values.flatMap(\.self)
            + project.externalWorktrees)
            .first { Self.same($0.path, path) }
    }

    private static func same(_ one: URL, _ other: URL) -> Bool {
        PathKey.standard(one) == PathKey.standard(other)
    }

    /// An absolute folder with the home folder of its machine as `~`.
    private func shown(folder: String) -> String {
        folder.hasPrefix("/") ? PathKey.tilde(PathKey.plain(folder), home: store?.reviewedProject?.machineHome) : folder
    }

    /// True when a busy process is an agent outside Drakkar's tabs, by the command it was started as.
    private static func runsAgent(_ program: String) -> Bool {
        AgentKind.agents.contains { $0.name == program }
    }

    private static func describe(_ reason: BusyReason) -> String {
        switch reason {
        case .process(let pid, let name) where runsAgent(name): "\(name) · working (pid \(pid))"
        case .process(let pid, let name): "\(name) · running (pid \(pid))"
        case .drakkarTab: "open in a tab"
        case .agentLock(let agent, _): "\(agent.displayName) · working"
        case .foreignLock(let why): "locked: \(why)"
        case .setup(_, isFull: true): "full setup · running"
        case .setup(let command, isFull: false): command.isEmpty ? "setup · running" : "setup \(command) · running"
        case .leftBehind(let pid, let name): "\(name) · stopped first (pid \(pid))"
        case .unchecked: "not connected · not checked"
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
        case .main, .workspace, .inRepositoryWorkspace: .workspace
        }
    }

    /// `✻ ws-4` for a workspace, `⑂ agent-7c02` for an agent's copy,
    /// the name alone otherwise.
    private static func accessory(_ kind: Kind, name: String, agent: AgentKind) -> NSView {
        let label = TextLabel(name, font: Typography.monoRow, color: Theme.Color.textPrimary)
        switch kind {
        case .workspace:
            return InlineRow([
                (TextLabel(mark: agent, font: Typography.glyph), 0),
                (label, DesignTokens.Space.s6),
            ])
        case .agent:
            return InlineRow([
                (IconView(.worktree, size: ReviewMetrics.forkIcon, color: Theme.Color.textMuted), 0),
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
    private let icon = IconView(
        .warning,
        size: ReviewMetrics.dialogIcon,
        color: Theme.Color.statusWaiting
    )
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
        Theme.Color.busyBannerFill.nsColor.setFill()
        shape.fill()
        Theme.Color.busyBannerBorder.nsColor.setStroke()
        shape.lineWidth = Metrics.borderWidth
        shape.stroke()
    }
}
