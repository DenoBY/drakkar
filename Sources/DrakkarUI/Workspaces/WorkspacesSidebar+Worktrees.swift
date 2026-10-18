import AppKit
import DrakkarCore
import DrakkarState

/// Size of the Unlock… dialog.
private enum UnlockDialogMetrics {
    static let width: CGFloat = 480
}

/// One `⑂ N agent worktrees` row: the copies of a parent that one tab's claude asked for, or the
/// parent's own row with the others.
package struct CopyGroupKey: Hashable {
    /// The copy the agents' copies were made from: the main checkout or a workspace.
    package var parentPath: URL
    /// The tab the row stands under; `nil` for the row under the parent.
    package var tab: UUID?

    package init(parentPath: URL, tab: UUID? = nil) {
        self.parentPath = parentPath
        self.tab = tab
    }

    /// The row under the parent itself.
    var parentRow: CopyGroupKey { CopyGroupKey(parentPath: parentPath) }
}

/// Which `⑂ N agent worktrees` rows are open; all start closed.
///
/// A tab's row takes the state of its parent's own row the first time it shows: when a second tab
/// appears, the copies its claude asked for move out of the parent's row into it, and an open row
/// starting closed would look as if they vanished.
package struct CopyGroupOpenness {
    private var open: Set<CopyGroupKey> = []
    /// The tabs' rows shown at least once.
    private var seen: Set<CopyGroupKey> = []

    package init() {}

    /// Notes that the row `key` shows and returns whether it is open.
    package mutating func show(_ key: CopyGroupKey) -> Bool {
        if key.tab != nil, seen.insert(key).inserted, open.contains(key.parentRow) {
            open.insert(key)
        }
        return open.contains(key)
    }

    /// Opens a closed row or closes an open one; returns true when it opened.
    @discardableResult
    package mutating func toggle(_ key: CopyGroupKey) -> Bool {
        if open.remove(key) != nil { return false }
        open.insert(key)
        return true
    }

    /// Opens exactly the rows `keys`.
    package mutating func open(only keys: some Sequence<CopyGroupKey>) {
        open = Set(keys)
        seen.formUnion(open.filter { $0.tab != nil })
    }

    /// Forgets the rows of tabs other than `tabs`, which no longer exist.
    package mutating func keepTabs(_ tabs: Set<UUID>) {
        let gone: (CopyGroupKey) -> Bool = { key in key.tab.map { !tabs.contains($0) } ?? false }
        open = open.filter { !gone($0) }
        seen = seen.filter { !gone($0) }
    }
}

/// The rows of agents' copies and external worktrees, kept between renders by path.
final class WorktreeRowCache {
    var groups: [CopyGroupKey: WorktreeGroupRow] = [:]
    var copies: [URL: AgentCopyRow] = [:]
    var actions: [URL: RowActionsView] = [:]
    /// Show where it was · Dismiss under a linked workspace whose other copy is gone.
    var linkActions: [URL: RowActionsView] = [:]
    var external: [URL: WorkspaceRowView] = [:]

    /// Drops the rows the last render did not place.
    func prune(keeping shown: Set<ObjectIdentifier>) {
        groups = Self.pruned(groups, keeping: shown)
        copies = Self.pruned(copies, keeping: shown)
        actions = Self.pruned(actions, keeping: shown)
        linkActions = Self.pruned(linkActions, keeping: shown)
        external = Self.pruned(external, keeping: shown)
    }

    private static func pruned<Key: Hashable, View: NSView>(
        _ rows: [Key: View],
        keeping shown: Set<ObjectIdentifier>
    ) -> [Key: View] {
        rows.filter { _, row in
            if shown.contains(ObjectIdentifier(row)) { return true }
            row.removeFromSuperview()
            return false
        }
    }
}

extension WorkspacesSidebar {
    // MARK: - Agents' copies

    /// Appends `⑂ N agent worktrees` under `parent`, or under its tab `tab` with the copies that tab's
    /// claude asked for, and, while it is open, a row per copy, with Review · Send to claude · Delete…
    /// under the selected one when it is abandoned.
    ///
    /// Under a tab the rows sit one step in (`Main.dc.html`, "Worktrees", copies under their tab). The
    /// board shows the links on the selected row only: under every abandoned copy they nearly doubled
    /// each row of a long list, and the right-click menu holds the same actions.
    func appendAgentCopies(
        of parent: WorkspaceModel,
        madeBy tab: TabModel?,
        project: ProjectStore,
        into order: inout [Slot]
    ) {
        let copies = project.agentWorktrees(under: parent.path, tab: tab?.id)
        guard !copies.isEmpty else { return }
        let key = CopyGroupKey(parentPath: parent.path, tab: tab?.id)
        let tabIndent = tab == nil ? 0 : SidebarGridMetrics.levelStep
        let isOpen = openGroups.show(key)
        let group = worktreeRows.groups[key] ?? makeGroupRow(for: key)
        group.tabIndent = tabIndent
        // "N clean · Clean up" shows whenever there are clean copies, open or closed (`Details.dc.html`,
        // clean copies at once); a closed row keeps telling first who works or what is left.
        group.show(
            count: copies.count,
            isOpen: isOpen,
            rollup: isOpen ? nil : Self.rollup(of: copies, in: project),
            clean: project.cleanCopyCount(under: parent.path, tab: tab?.id),
            unseen: !isOpen && project.hasUnseenCopy(under: parent.path, tab: tab?.id)
        )
        order.append(Slot(group, Metrics.subRowHeight, 0))
        guard isOpen else { return }
        for copy in copies {
            let row = worktreeRows.copies[copy.path] ?? makeCopyRow(for: copy)
            row.tabIndent = tabIndent
            let display = CopyStateDisplay(copy, in: project)
            let mergedHint = "Its changes are already in \(parent.branch ?? parent.name)"
            row.show(
                name: SubagentCopy.rowName(branch: copy.branch, madeOn: copy.markerBranch, folder: copy.folderName),
                state: display,
                hint: copyHint(copy, parent: parent),
                stateHint: display == .state(.merged) ? mergedHint : nil,
                unseen: project.isUnseen(copy: copy)
            )
            let isSelected = project.activeTab?.workspacePath == copy.path
            row.background = isSelected ? Theme.Color.surfaceSelected : nil
            order.append(Slot(row, Metrics.subRowHeight, 0))
            if isSelected, display == .state(.abandoned) {
                let actions = abandonedActions(for: copy, parent: parent, project: project)
                (actions.view as? RowActionsView)?.tabIndent = tabIndent
                order.append(actions)
            }
        }
    }

    /// The state a closed row shows: working first, then abandoned, then unmerged; `missing` when
    /// every copy is gone.
    private static func rollup(of copies: [WorkspaceModel], in project: ProjectStore) -> CopyStateDisplay {
        let present = copies.filter { $0.availability == .present }
        guard let state = AgentCopyState.rollup(present.compactMap(project.copyState(of:))) else { return .missing }
        return .state(state)
    }

    private func copyHint(_ copy: WorkspaceModel, parent: WorkspaceModel) -> String {
        let owner = copy.ownerName.map { "\($0)'s copy" } ?? "An agent's copy"
        let parentName = parent.isMain ? (project?.mainName ?? "your branch") : parent.name
        return "\(owner) · click to review it against \(parentName)"
    }

    private func makeGroupRow(for key: CopyGroupKey) -> WorktreeGroupRow {
        let row = WorktreeGroupRow()
        row.onToggle = { [weak self] in self?.toggleGroup(key) }
        row.onCleanUp = { [weak self] in self?.confirmCleanup(under: key.parentPath, tab: key.tab) }
        row.onMenu = { [weak self] point in self?.showGroupMenu(for: key, at: point) }
        worktreeRows.groups[key] = row
        return row
    }

    private func makeCopyRow(for copy: WorkspaceModel) -> AgentCopyRow {
        let row = AgentCopyRow()
        row.onOpen = { [weak self, weak copy] in
            guard let self, let project = self.project, let copy else { return }
            self.hooks.review?(project, copy)
        }
        row.onMenu = { [weak self, weak copy] point in
            guard let self, let copy else { return }
            self.showWorktreeMenu(for: copy, at: point)
        }
        worktreeRows.copies[copy.path] = row
        return row
    }

    /// Opening a group checks who works in its copies: that walks the user's processes, so it is not
    /// done on every refresh.
    private func toggleGroup(_ key: CopyGroupKey) {
        if openGroups.toggle(key) { refreshBusy() }
        render()
    }

    /// Opens every `⑂ agent worktrees` row and EXTERNAL, as the open pictures of the board show them.
    package func openWorktreeGroups() {
        guard let project else { return }
        openGroups.open(
            only: project.agentWorktrees.keys.flatMap { parentPath in
                let tabs = project.tabs.filter { $0.workspacePath == parentPath }
                return [CopyGroupKey(parentPath: parentPath)]
                    + tabs.map { CopyGroupKey(parentPath: parentPath, tab: $0.id) }
            }
        )
        isExternalOpen = true
        refreshBusy()
        render()
    }

    func toggleExternal() {
        isExternalOpen.toggle()
        if isExternalOpen { refreshBusy() }
        render()
    }

    private func refreshBusy() {
        Task { @MainActor [weak project] in await project?.refreshBusy() }
    }

    // MARK: - Clean up

    /// The menu of `⑂ N agent worktrees`: Delete clean copies (N)…, Show folder in Finder.
    private func showGroupMenu(for key: CopyGroupKey, at point: NSPoint) {
        guard let window, let project else { return }
        let copies = project.agentWorktrees(under: key.parentPath, tab: key.tab)
        let clean = project.cleanCopyCount(under: key.parentPath, tab: key.tab)
        var delete = MenuItem(
            clean.map { "Delete clean copies (\($0))…" } ?? "Delete clean copies…",
            hint: "The copies with no uncommitted changes whose commits are all in their parent; asks first"
        ) { [weak self] in
            self?.confirmCleanup(under: key.parentPath, tab: key.tab)
        }
        delete.isEnabled = clean != 0
        let folder = Self.copiesFolder(copies.map(\.path)).map(project.nearestFolder(to:))
        var reveal = MenuItem(
            "Show folder in Finder",
            hint: folder.map { ($0.path(percentEncoded: false) as NSString).abbreviatingWithTildeInPath }
        ) {
            guard let folder else { return }
            NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: folder.path(percentEncoded: false))
        }
        reveal.isEnabled = folder != nil
        let menu = PopupMenu([.item(delete), .item(reveal)], width: Metrics.rowMenuWidth)
        menu.show(in: window, anchor: nil, placement: .at(point))
    }

    /// The folder that holds the copies, such as `.claude/worktrees`: an agent puts its copies side by
    /// side, so the first one's.
    private static func copiesFolder(_ paths: [URL]) -> URL? {
        paths.first?.deletingLastPathComponent()
    }

    /// Reads the copies of the row under `parentPath` (under its tab `tab`) afresh and asks before Clean
    /// up removes the clean ones.
    ///
    /// One at a time: a second dialog would plan the same copies, and its Delete would find them gone.
    package func confirmCleanup(under parentPath: URL, tab: UUID? = nil) {
        guard let project, !isAskingCleanup else { return }
        isAskingCleanup = true
        Task { @MainActor [weak self, weak project] in
            // Without an overlay host the dialog would not show, and nothing would clear the flag.
            guard let project, let plan = await project.planCleanup(under: parentPath, tab: tab), !plan.going.isEmpty,
                let self, let window = self.window, OverlayHost.of(window) != nil
            else {
                self?.isAskingCleanup = false
                return
            }
            let parts = CleanCopiesDialog(plan: plan)
            let dialog = parts.dialog
            let close: () -> Void = { [weak self, weak dialog] in
                dialog?.close()
                self?.isAskingCleanup = false
            }
            let run: () -> Void = { [weak project] in
                close()
                guard let project else { return }
                Task { await project.runCleanup(plan) }
            }
            parts.cancel.onPress = close
            parts.confirm.onPress = run
            dialog.onCancel = close
            dialog.onDefault = run
            dialog.show(in: window)
        }
    }

    // MARK: - Abandoned copies

    private func abandonedActions(for copy: WorkspaceModel, parent: WorkspaceModel, project: ProjectStore) -> Slot {
        let row = worktreeRows.actions[copy.path] ?? makeActions(for: copy.path)
        let hooks = self.hooks
        let target = claudePane(in: parent, project: project)
        let parentName = parent.isMain ? project.mainName : parent.name
        let delete: () -> Void = { [weak project, weak copy] in
            guard let project, let copy else { return }
            hooks.deleteWorkspace?(project, copy)
        }
        row.show([
            RowAction(title: "Review", hint: "What the copy holds against \(parentName)") { [weak project, weak copy] in
                guard let project, let copy else { return }
                hooks.review?(project, copy)
            },
            RowAction(
                title: "Send to claude",
                hint: target == nil
                    ? "No claude tab in \(parentName): open one there first"
                    : "Types a request to pick up this work in the claude of \(parentName); you press ↵",
                isEnabled: target != nil
            ) { [weak self, weak copy, weak parent] in
                guard let self, let copy, let parent else { return }
                self.sendToClaude(copy, parent: parent)
            },
            RowAction(title: "Delete…", hint: "Remove the copy; the dialog lists the work it holds", run: delete),
        ])
        return Slot(row, row.height(forWidth: bounds.width), 0)
    }

    /// The claude pane of a copy's tabs: the last used tab's first, then any other.
    private func claudePane(in copy: WorkspaceModel, project: ProjectStore) -> (TabModel, PaneModel)? {
        let tabs = project.tabs(for: copy)
        let preferred = project.tab(for: copy).map { [$0] } ?? []
        for tab in preferred + tabs {
            if let pane = tab.agentPane { return (tab, pane) }
        }
        return nil
    }

    /// Brings the parent's claude tab forward and types a request to pick up the copy's work at its
    /// prompt, without sending it.
    private func sendToClaude(_ copy: WorkspaceModel, parent: WorkspaceModel) {
        guard let project, let (tab, pane) = claudePane(in: parent, project: project) else { return }
        project.activate(tab)
        tab.focusedPaneID = pane.id
        hooks.typeInAgent?(project, pane, Self.pickUpRequest(for: copy, parent: parent))
    }

    /// `Pick up the work left in .claude/worktrees/agent-e9b1 (branch …, 2 commits, 3 files not
    /// committed). …`, as the board's Send to claude types it.
    private static func pickUpRequest(for copy: WorkspaceModel, parent: WorkspaceModel) -> String {
        let copyPath = copy.path.standardizedFileURL.path(percentEncoded: false)
        let parentPath = parent.path.standardizedFileURL.path(percentEncoded: false)
        let parentFolder = parentPath.hasSuffix("/") ? parentPath : parentPath + "/"
        var location =
            copyPath.hasPrefix(parentFolder)
            ? String(copyPath.dropFirst(parentFolder.count)) : (copyPath as NSString).abbreviatingWithTildeInPath
        if location.hasSuffix("/") { location.removeLast() }
        var facts: [String] = []
        if let branch = copy.branch { facts.append("branch \(branch)") }
        if let commits = copy.uniqueCommits, commits > 0 {
            facts.append(commits == 1 ? "1 commit" : "\(commits) commits")
        }
        if let files = copy.uncommittedCount, files > 0 {
            facts.append(files == 1 ? "1 file not committed" : "\(files) files not committed")
        }
        let details = facts.isEmpty ? "" : " (\(facts.joined(separator: ", ")))"
        let destination = parent.isMain ? "your branch" : "this workspace"
        return "Pick up the work left in \(location)\(details). Its agent stopped before it finished. "
            + "Check it, bring what is useful into \(destination), then say if the copy can be deleted."
    }

    // MARK: - Missing workspaces

    /// A workspace whose folder is gone: red ring, `missing · folder not found`, no ± chip and no
    /// context meter.
    func missingContent(_ content: WorkspaceRowContent) -> WorkspaceRowContent {
        var missing = content
        missing.status = .idle
        missing.ringColor = Theme.Color.statusError
        missing.note = "missing · folder not found"
        missing.noteColor = Theme.Color.statusError
        missing.diff = nil
        missing.context = nil
        return missing
    }

    /// Forget · Show where it was, on the third line of a missing workspace's block.
    func missingLinks(for workspace: WorkspaceModel, project: ProjectStore) -> [RowAction] {
        let shown = project.folderToReveal(of: workspace)
        let display = (shown.path(percentEncoded: false) as NSString).abbreviatingWithTildeInPath
        return [
            RowAction(
                title: "Forget",
                hint: "Close its tabs, drop git's record of the folder and remove the row"
            ) { [weak project, weak workspace] in
                guard let project, let workspace else { return }
                project.requestForget(workspace)
            },
            RowAction(title: "Show where it was", hint: "The nearest folder still there: \(display)") {
                NSWorkspace.shared.activateFileViewerSelecting([shown])
            },
        ]
    }

    private func makeActions(for path: URL) -> RowActionsView {
        let row = RowActionsView(indent: WorktreeRowMetrics.copyActionIndent)
        worktreeRows.actions[path] = row
        return row
    }

    // MARK: - External

    /// EXTERNAL under "+ New workspace": its header and, while open, a row per worktree.
    func appendExternal(project: ProjectStore, activeTab: TabModel?, into order: inout [Slot]) {
        let external = project.externalWorktrees
        externalHeader.isHidden = external.isEmpty
        guard !external.isEmpty else { return }
        externalHeader.show(count: external.count, isOpen: isExternalOpen)
        order.append(Slot(externalHeader, WorkspacesSidebarMetrics.labelHeight, WorkspacesSidebarMetrics.sectionGap))
        guard isExternalOpen else { return }
        for copy in external {
            let row = worktreeRows.external[copy.path] ?? makeExternalRow(for: copy)
            let against = project.mergeTarget(of: copy).name
            row.show(externalContent(copy, against: against, isCurrent: activeTab?.workspacePath == copy.path))
            order.append(Slot(row, Metrics.workspaceRowHeight, 0))
        }
    }

    private func externalContent(_ copy: WorkspaceModel, against: String, isCurrent: Bool) -> WorkspaceRowContent {
        let path = (copy.path.path(percentEncoded: false) as NSString).abbreviatingWithTildeInPath
        let owner = copy.ownerName.map { "\($0.lowercased()) · \(path)" } ?? path
        let isMissing = copy.availability == .missing
        let hasLines = copy.additions != 0 || copy.deletions != 0
        var content = WorkspaceRowContent(
            name: copy.branch ?? copy.folderName,
            note: owner,
            status: .idle,
            noteColor: isCurrent ? Theme.Color.textBody : Theme.Color.textMuted,
            isCurrent: isCurrent,
            diff: hasLines ? (copy.additions, copy.deletions) : nil,
            hint: "Not made by Drakkar · click to review it against \(against)"
        )
        content.isLocked = copy.lock != nil
        return isMissing ? missingContent(content) : content
    }

    private func makeExternalRow(for copy: WorkspaceModel) -> WorkspaceRowView {
        let row = WorkspaceRowView()
        // A path tells worktrees apart by its end, so the middle goes first.
        row.truncatesNoteInMiddle()
        let review: () -> Void = { [weak self, weak copy] in
            guard let self, let project = self.project, let copy else { return }
            self.hooks.review?(project, copy)
        }
        row.onOpen = review
        row.onReview = review
        row.onMenu = { [weak self, weak copy] point in
            guard let self, let copy else { return }
            self.showWorktreeMenu(for: copy, at: point)
        }
        worktreeRows.external[copy.path] = row
        return row
    }

    // MARK: - Menu

    /// The menu of an agent's copy or an external worktree: Review, Open terminal here, Reveal in
    /// Finder, Copy path, Unlock… on a locked one, Delete… (Forget… once the folder is gone).
    private func showWorktreeMenu(for copy: WorkspaceModel, at point: NSPoint) {
        guard let window, let project else { return }
        let hooks = self.hooks
        let isMissing = copy.availability == .missing
        let against =
            copy.parentPath.flatMap(project.workspace(at:)).map { $0.isMain ? project.mainName : $0.name }
            ?? project.mainName
        // Menu actions hold the project and the copy weakly: the menu may outlive a refresh.
        func act(_ run: @escaping (ProjectStore, WorkspaceModel) -> Void) -> () -> Void {
            { [weak project, weak copy] in
                guard let project, let copy else { return }
                run(project, copy)
            }
        }
        var terminal = MenuItem(
            "Open terminal here",
            icon: .terminal,
            hint: "A shell tab in this folder",
            action: act { project, copy in project.openShell(in: copy) }
        )
        terminal.isEnabled = !isMissing
        var entries: [MenuEntry] = [
            .item(
                MenuItem(
                    "Review",
                    icon: .review,
                    hint: "Changes against \(against)",
                    action: act { project, copy in hooks.review?(project, copy) }
                )
            ),
            .item(terminal),
        ]
        entries += revealItems(for: copy.path, revealing: isMissing ? project.folderToReveal(of: copy) : nil)
        entries.append(.divider)
        if copy.lock != nil, !isMissing {
            let unlock: () -> Void = { [weak self, weak copy] in
                guard let self, let copy else { return }
                self.confirmUnlock(copy)
            }
            entries.append(
                .item(MenuItem("Unlock…", icon: .unlock, hint: "Remove the lock git keeps on it", action: unlock))
            )
        }
        var last =
            isMissing
            ? MenuItem(
                "Forget…",
                icon: .trash,
                hint: "Close its tabs and remove the row",
                action: act { project, copy in project.requestForget(copy) }
            )
            : MenuItem(
                "Delete…",
                icon: .trash,
                hint: "Remove it; the dialog lists the work it holds",
                action: act { project, copy in hooks.deleteWorkspace?(project, copy) }
            )
        last.isDestructive = true
        entries.append(.item(last))
        let menu = PopupMenu(entries, width: Metrics.rowMenuWidth)
        menu.show(in: window, anchor: nil, placement: .at(point))
    }

    // MARK: - Unlock

    /// Asks before removing the lock, naming who took it.
    private func confirmUnlock(_ copy: WorkspaceModel) {
        guard let window, let lock = copy.lock else { return }
        let reason = TextLabel(Self.describe(lock), style: DesignTokens.Text.body, color: Theme.Color.textBody).wraps()
        let warning = TextLabel(
            "Git keeps a locked worktree from being pruned, moved or removed. Unlock it only when the program "
                + "that locked it no longer uses it.",
            style: DesignTokens.Text.small,
            color: Theme.Color.textMuted
        )
        .wraps()
        let cancel = ChromeButton("Cancel", style: .plain)
        let unlock = ChromeButton("Unlock", style: .destructive)
        unlock.toolTip = "git worktree unlock"
        let dialog = DialogView(
            title: "Unlock",
            accessory: TitleName(glyph: "⑂", name: (copy.branch ?? copy.folderName) + "?"),
            width: UnlockDialogMetrics.width,
            body: TextDialogBody([reason, warning]),
            hint: "↵ unlock · Esc cancel",
            buttons: [cancel, unlock]
        )
        let run: () -> Void = { [weak dialog, weak project, weak copy] in
            dialog?.close()
            guard let project, let copy else { return }
            Task { await project.unlock(copy) }
        }
        cancel.onPress = { [weak dialog] in dialog?.close() }
        unlock.onPress = run
        dialog.onCancel = { [weak dialog] in dialog?.close() }
        dialog.onDefault = run
        dialog.show(in: window)
    }

    private static func describe(_ lock: WorktreeLock) -> String {
        switch lock {
        case .claude(let holder, let name, let pid, _):
            let what = holder == .agent ? "subagent" : "session"
            return "Claude Code locked it for its \(what) \(name) (pid \(pid))."
        case .drakkar(let detail):
            return detail.isEmpty ? "Drakkar locked it." : "Drakkar locked it: \(detail)."
        case .other(let reason):
            return reason.isEmpty ? "It is locked without a reason." : "Locked: \(reason)"
        }
    }
}
