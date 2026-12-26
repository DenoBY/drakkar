import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// Size of the Unlock… dialog.
private enum UnlockDialogMetrics {
    static let width = Scale.length(480)
}

/// One `⑂ N agent worktrees` row: the copies of a parent that one tab's agent asked for, or the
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
/// appears, the copies its agent asked for move out of the parent's row into it, and an open row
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

/// Which `⑂ agent worktrees` rows are open, by the store of their place: one for the sidebars of a window, so a
/// place's rows are open or closed alike in every place's sidebar that lists them, and showing another place opens or
/// closes none.
package final class CopyGroupStates {
    private struct Entry {
        // swiftlint:disable:previous ui_logic_whole_store - only tells whose rows are open
        weak var store: ProjectStore?
        var openness: CopyGroupOpenness
    }

    private var entries: [ObjectIdentifier: Entry] = [:]

    package init() {}

    /// The rows of `store` that are open; all closed for a store not seen before.
    subscript(store: ProjectStore) -> CopyGroupOpenness {
        get {
            // An identifier outlives its store: a new one at the same address starts with every row closed.
            guard let entry = entries[ObjectIdentifier(store)], entry.store === store else {
                return CopyGroupOpenness()
            }
            return entry.openness
        }
        set {
            entries = entries.filter { $0.value.store != nil }
            entries[ObjectIdentifier(store)] = Entry(store: store, openness: newValue)
        }
    }
}

/// The rows of agents' copies and external worktrees, kept between renders by path.
final class WorktreeRowCache {
    var groups: [CopyGroupKey: WorktreeGroupRow] = [:]
    var copies: [URL: AgentCopyRow] = [:]
    var actions: [URL: RowActionsView] = [:]
    var external: [URL: WorkspaceRowView] = [:]

    /// True when it keeps no row.
    var isEmpty: Bool {
        groups.isEmpty && copies.isEmpty && actions.isEmpty && external.isEmpty
    }

    /// Drops the rows the last render did not place.
    func prune(keeping shown: Set<ObjectIdentifier>) {
        groups = Self.pruned(groups, keeping: shown)
        copies = Self.pruned(copies, keeping: shown)
        actions = Self.pruned(actions, keeping: shown)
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
    /// agent asked for, and, while it is open, a row per copy, with Review · Send to the agent · Delete…
    /// under the selected one when it is abandoned.
    ///
    /// Under a tab the rows sit one step in. With tabs listed, the row without one holds the copies
    /// whose tab is closed and stands right under `parent`, before the tabs: after the last tab it read
    /// as one more tab's copies. The links show on the selected row only: under every abandoned copy
    /// they nearly doubled each row of a long list, and the right-click menu holds the same actions.
    func appendAgentCopies(
        of parent: WorkspaceModel,
        madeBy tab: TabModel?,
        project: ProjectStore,
        into order: inout [Slot]
    ) {
        let copies = project.agentCopies.agentWorktrees(under: parent.path, tab: tab?.id)
        guard !copies.isEmpty else { return }
        let key = CopyGroupKey(parentPath: parent.path, tab: tab?.id)
        let tabIndent = tab == nil ? 0 : SidebarGridMetrics.levelStep
        let isOpen = copyGroups[project].show(key)
        let rows = copyRows(of: project)
        let group = rows.groups[key] ?? makeGroupRow(for: key, of: project, in: rows)
        group.tabIndent = tabIndent
        group.toolTip = tab == nil && project.listsTabRows(at: parent.path) ? "Copies whose tab is closed" : nil
        // "N clean · Clean up" shows whenever there are clean copies, open or closed; a closed row
        // keeps telling first who works or what is left.
        group.show(
            count: copies.count,
            isOpen: isOpen,
            rollup: isOpen ? nil : Self.rollup(of: copies, in: project),
            clean: project.agentCopies.cleanCopyCount(under: parent.path, tab: tab?.id)
        )
        order.append(Slot(group, Metrics.subRowHeight, 0))
        guard isOpen else { return }
        let columns = CopyCountColumns(copies.map { CopyStateDisplay($0, in: project) })
        let front = frontTab(of: project)
        for copy in copies {
            let row = rows.copies[copy.path] ?? makeCopyRow(for: copy, of: project, in: rows)
            row.tabIndent = tabIndent
            let display = CopyStateDisplay(copy, in: project)
            let mergedHint = "Its changes are already in \(parent.branch ?? parent.name)"
            row.show(
                copy: copy,
                in: project,
                state: display,
                columns: columns,
                hint: copy.ownerName.map { "\($0)'s copy" },
                stateHint: display == .state(.merged) ? mergedHint : nil
            )
            let isSelected = front?.workspacePath == copy.path
            row.background = isSelected ? Theme.Color.surfaceSelected : nil
            order.append(Slot(row, Metrics.subRowHeight, 0))
            if isSelected, display == .state(.abandoned) {
                let actions = abandonedActions(for: copy, parent: parent, project: project, rows: rows)
                (actions.view as? RowActionsView)?.tabIndent = tabIndent
                order.append(actions)
            }
        }
    }

    /// The state a closed row shows: working first, then abandoned, then unmerged; `missing` when
    /// every copy is gone.
    private static func rollup(of copies: [WorkspaceModel], in project: ProjectStore) -> CopyStateDisplay {
        let present = copies.filter { $0.availability == .present }
        guard let state = AgentCopyState.rollup(present.compactMap(project.agentCopies.copyState(of:))) else {
            return .missing
        }
        return .state(state)
    }

    /// The rows of the agents' copies of `store`: this sidebar's place's, or another place's listed here.
    private func copyRows(of store: ProjectStore) -> WorktreeRowCache {
        store === project ? worktreeRows : placeRows.copyRows(of: store)
    }

    private func makeGroupRow(for key: CopyGroupKey, of store: ProjectStore, in rows: WorktreeRowCache)
        -> WorktreeGroupRow
    {
        let row = WorktreeGroupRow()
        row.onToggle = { [weak self, weak store] in
            guard let self, let store else { return }
            self.toggleGroup(key, of: store)
        }
        row.onCleanUp = { [weak self, weak store] in
            guard let self, let store else { return }
            self.confirmCleanup(under: key.parentPath, tab: key.tab, in: store)
        }
        row.onMenu = { [weak self, weak store] point in
            guard let self, let store else { return }
            self.showGroupMenu(for: key, of: store, at: point)
        }
        rows.groups[key] = row
        return row
    }

    /// A click on a copy's row opens its Review; on another place's, that place shown first.
    private func makeCopyRow(for copy: WorkspaceModel, of store: ProjectStore, in rows: WorktreeRowCache)
        -> AgentCopyRow
    {
        let row = AgentCopyRow()
        let hooks = self.hooks
        row.onOpen = { [weak self, weak store, weak copy] in
            guard let self, let store, let copy else { return }
            self.inPlace(of: store) { hooks.perform(.review(store, copy)) }()
        }
        row.onMenu = { [weak self, weak store, weak copy] point in
            guard let self, let store, let copy else { return }
            self.showWorktreeMenu(for: copy, of: store, at: point)
        }
        rows.copies[copy.path] = row
        return row
    }

    /// Opening a group checks who works in its copies: that walks the user's processes, so it is not
    /// done on every refresh.
    private func toggleGroup(_ key: CopyGroupKey, of store: ProjectStore) {
        if copyGroups[store].toggle(key) { refreshBusy(of: store) }
        renderObserved()
    }

    /// Opens every `⑂ agent worktrees` row of this sidebar's place and EXTERNAL.
    package func openWorktreeGroups() {
        guard let project else { return }
        copyGroups[project].open(
            only: project.agentWorktrees.keys.flatMap { parentPath in
                let tabs = project.tabs.filter { $0.workspacePath == parentPath }
                return [CopyGroupKey(parentPath: parentPath)]
                    + tabs.map { CopyGroupKey(parentPath: parentPath, tab: $0.id) }
            }
        )
        isExternalOpen = true
        refreshBusy(of: project)
        renderObserved()
    }

    func toggleExternal() {
        isExternalOpen.toggle()
        if isExternalOpen, let project { refreshBusy(of: project) }
        renderObserved()
    }

    private func refreshBusy(of store: ProjectStore) {
        Task { @MainActor [weak store] in await store?.worktrees.refreshBusy() }
    }

    // MARK: - Clean up

    /// The menu of `⑂ N agent worktrees` of `project`: Delete clean copies (N)…, Show folder in Finder.
    private func showGroupMenu(for key: CopyGroupKey, of project: ProjectStore, at point: NSPoint) {
        guard let window else { return }
        let copies = project.agentCopies.agentWorktrees(under: key.parentPath, tab: key.tab)
        let clean = project.agentCopies.cleanCopyCount(under: key.parentPath, tab: key.tab)
        var delete = MenuItem(
            clean.map { "Delete clean copies (\($0))…" } ?? "Delete clean copies…",
            hint: "The copies with no uncommitted changes whose commits are all in their parent; asks first"
        ) { [weak self, weak project] in
            guard let project else { return }
            self?.confirmCleanup(under: key.parentPath, tab: key.tab, in: project)
        }
        delete.isEnabled = clean != 0
        let folder = Self.copiesFolder(copies.map(\.path)).map(FinderPaths.nearestFolder(to:))
        var reveal = MenuItem(
            "Show folder in Finder",
            hint: folder.map(project.shownPath)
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

    /// Reads the copies of the row under `parentPath` (under its tab `tab`) of `store`, this sidebar's place by
    /// default, afresh and asks before Clean up removes the clean ones.
    ///
    /// One at a time: a second dialog would plan the same copies, and its Delete would find them gone.
    package func confirmCleanup(under parentPath: URL, tab: UUID? = nil, in store: ProjectStore? = nil) {
        guard let project = store ?? project, !isAskingCleanup else { return }
        isAskingCleanup = true
        Task { @MainActor [weak self, weak project] in
            // Without an overlay host the dialog would not show, and nothing would clear the flag.
            guard let project, let plan = await project.agentCopies.planCleanup(under: parentPath, tab: tab),
                !plan.going.isEmpty,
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
                Task { await project.agentCopies.runCleanup(plan) }
            }
            parts.cancel.onPress = close
            parts.confirm.onPress = run
            dialog.onCancel = close
            dialog.onDefault = run
            dialog.show(in: window)
        }
    }

    // MARK: - Abandoned copies

    private func abandonedActions(
        for copy: WorkspaceModel,
        parent: WorkspaceModel,
        project: ProjectStore,
        rows: WorktreeRowCache
    ) -> Slot {
        let row = rows.actions[copy.path] ?? makeActions(for: copy.path, in: rows)
        let hooks = self.hooks
        let target = agentPane(in: parent, project: project)
        let kind = target?.1.kind ?? project.agent(of: parent)
        let agent = kind.displayName
        let takesTyped = kind.definition?.takesTypedText != false
        let parentName = parent.isMain ? project.mainName : parent.name
        let delete: () -> Void = { [weak project, weak copy] in
            guard let project, let copy else { return }
            hooks.perform(.deleteWorkspace(project, copy))
        }
        row.show([
            RowAction(title: "Review") { [weak project, weak copy] in
                guard let project, let copy else { return }
                hooks.perform(.reviewChanges(project, copy))
            },
            RowAction(
                title: "Send to \(agent)",
                hint: target == nil
                    ? "No \(agent) tab in \(parentName): open one there first"
                    : takesTyped
                        ? "Types a request to pick up this work in the \(agent) of \(parentName); you press ↵"
                        : "Asks the \(agent) of \(parentName) to pick up this work",
                isEnabled: target != nil
            ) { [weak self, weak copy, weak parent] in
                guard let self, let copy, let parent else { return }
                self.sendToAgent(copy, parent: parent)
            },
            RowAction(title: "Delete…", run: delete),
        ])
        return Slot(row, row.height(forWidth: bounds.width), 0)
    }

    /// The agent pane of a copy's tabs: the last used tab's first, then any other.
    private func agentPane(in copy: WorkspaceModel, project: ProjectStore) -> (TabModel, PaneModel)? {
        let tabs = project.tabs(for: copy)
        let preferred = project.tabState.tab(for: copy).map { [$0] } ?? []
        for tab in preferred + tabs {
            if let pane = tab.agentPane { return (tab, pane) }
        }
        return nil
    }

    /// Brings the parent's agent tab forward and types a request to pick up the copy's work at its prompt, without
    /// sending it; an agent that takes no typed text gets it as a message.
    private func sendToAgent(_ copy: WorkspaceModel, parent: WorkspaceModel) {
        guard let project, let (tab, pane) = agentPane(in: parent, project: project) else { return }
        project.tabState.activate(tab)
        tab.focusedPaneID = pane.id
        let request = Self.pickUpRequest(for: copy, parent: parent, home: project.machineHome)
        hooks.perform(.typeInAgent(project, pane, text: request))
    }

    /// The request Send to Claude types: `Pick up the work left in .claude/worktrees/agent-e9b1
    /// (branch …, 2 commits, 3 files not committed). …`.
    private static func pickUpRequest(for copy: WorkspaceModel, parent: WorkspaceModel, home: URL?) -> String {
        let copyPath = PathKey.standard(copy.path)
        let inner = PathKey.relative(copyPath, to: PathKey.standard(parent.path))
        let location = inner.flatMap { $0.isEmpty ? nil : $0 } ?? PathKey.tilde(copyPath, home: home)
        var facts: [String] = []
        if let branch = copy.branch { facts.append("branch \(branch)") }
        if let commits = copy.uniqueCommits, commits > 0 {
            facts.append(plural(commits, "commit"))
        }
        if let files = copy.uncommittedCount, files > 0 {
            facts.append(plural(files, "file") + " not committed")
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
        missing.agentStatus = nil
        missing.ringColor = Theme.Color.statusError
        missing.note = "missing · folder not found"
        missing.noteColor = Theme.Color.statusError
        missing.diff = nil
        missing.context = nil
        return missing
    }

    /// Forget · Show where it was, on the third line of a missing workspace's block.
    func missingLinks(for workspace: WorkspaceModel, project: ProjectStore) -> [RowAction] {
        let shown = FinderPaths.nearestFolder(to: workspace.path)
        let display = project.shownPath(shown)
        return [
            RowAction(
                title: "Forget",
                run: inPlace(of: project) { [weak project, weak workspace] in
                    guard let project, let workspace else { return }
                    project.worktrees.requestForget(workspace)
                }
            ),
            RowAction(title: "Show where it was", hint: "The nearest folder still there: \(display)") {
                NSWorkspace.shared.activateFileViewerSelecting([shown])
            },
        ]
    }

    private func makeActions(for path: URL, in rows: WorktreeRowCache) -> RowActionsView {
        let row = RowActionsView(indent: WorktreeRowMetrics.copyActionIndent)
        rows.actions[path] = row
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
            let isCurrent = activeTab?.workspacePath == copy.path
            row.show(externalContent(copy, of: project, against: against, isCurrent: isCurrent))
            order.append(Slot(row, Metrics.workspaceRowHeight, 0))
        }
    }

    private func externalContent(
        _ copy: WorkspaceModel,
        of project: ProjectStore,
        against: String,
        isCurrent: Bool
    ) -> WorkspaceRowContent {
        let path = project.shownPath(copy.path)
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
            self.hooks.perform(.review(project, copy))
        }
        row.onOpen = review
        row.onReview = review
        row.onMenu = { [weak self, weak copy] point in
            guard let self, let project = self.project, let copy else { return }
            self.showWorktreeMenu(for: copy, of: project, at: point)
        }
        worktreeRows.external[copy.path] = row
        return row
    }

    // MARK: - Menu

    /// The menu of an agent's copy or an external worktree of `project`: Review, Open terminal here, Reveal in
    /// Finder, Copy path, Unlock… on a locked one, Delete… (Forget… once the folder is gone).
    ///
    /// The menu of another place's copy shows over this place; only an item that acts in that place shows it.
    private func showWorktreeMenu(for copy: WorkspaceModel, of project: ProjectStore, at point: NSPoint) {
        guard let window else { return }
        let hooks = self.hooks
        let isMissing = copy.availability == .missing
        // Menu actions hold the project and the copy weakly: the menu may outlive a refresh.
        func act(_ run: @escaping (ProjectStore, WorkspaceModel) -> Void) -> () -> Void {
            inPlace(of: project) { [weak project, weak copy] in
                guard let project, let copy else { return }
                run(project, copy)
            }
        }
        var terminal = MenuItem(
            "Open terminal here",
            icon: .terminal,
            action: act { project, copy in project.tabState.openShell(in: copy) }
        )
        terminal.isEnabled = !isMissing
        var entries: [MenuEntry] = [
            .item(
                MenuItem(
                    "Review",
                    icon: .review,
                    action: act { project, copy in hooks.perform(.reviewChanges(project, copy)) }
                )
            ),
            .item(terminal),
        ]
        entries += revealItems(
            for: copy.path,
            in: project,
            revealing: isMissing ? FinderPaths.nearestFolder(to: copy.path) : nil
        )
        entries.append(.divider)
        if copy.lock != nil, !isMissing {
            let unlock: () -> Void = { [weak self, weak project, weak copy] in
                guard let self, let project, let copy else { return }
                self.confirmUnlock(copy, of: project)
            }
            entries.append(
                .item(MenuItem("Unlock…", icon: .unlock, action: unlock))
            )
        }
        var last =
            isMissing
            ? MenuItem(
                "Forget…",
                icon: .trash,
                action: act { project, copy in project.worktrees.requestForget(copy) }
            )
            : MenuItem(
                "Delete…",
                icon: .trash,
                action: act { project, copy in hooks.perform(.deleteWorkspace(project, copy)) }
            )
        last.isDestructive = true
        entries.append(.item(last))
        let menu = PopupMenu(entries, width: Metrics.rowMenuWidth)
        menu.show(in: window, anchor: nil, placement: .at(point))
    }

    // MARK: - Unlock

    /// Asks before removing the lock of `copy`, one of `project`, naming who took it.
    private func confirmUnlock(_ copy: WorkspaceModel, of project: ProjectStore) {
        guard let window, let lock = copy.lock else { return }
        let reason = TextLabel(
            Self.describe(lock, agents: project.agents),
            style: DesignTokens.Text.body,
            color: Theme.Color.textBody
        ).wraps()
        let warning = TextLabel(
            "Git keeps a locked worktree from being pruned, moved or removed. Unlock it only when the program "
                + "that locked it no longer uses it.",
            style: DesignTokens.Text.small,
            color: Theme.Color.textMuted
        )
        .wraps()
        let cancel = ChromeButton("Cancel", style: .plain)
        let unlock = ChromeButton("Unlock", style: .destructive)
        let dialog = DialogView(
            title: "Unlock",
            accessory: TitleName(glyph: "⑂", name: (copy.branch ?? copy.folderName) + "?"),
            width: UnlockDialogMetrics.width,
            body: TextDialogBody([reason, warning]),
            hint: [.confirm("unlock"), .cancel],
            buttons: [cancel, unlock]
        )
        let run: () -> Void = { [weak dialog, weak project, weak copy] in
            dialog?.close()
            guard let project, let copy else { return }
            Task { await project.worktrees.unlock(copy) }
        }
        cancel.onPress = { [weak dialog] in dialog?.close() }
        unlock.onPress = run
        dialog.onCancel = { [weak dialog] in dialog?.close() }
        dialog.onDefault = run
        dialog.show(in: window)
    }

    private static func describe(_ lock: WorktreeLock, agents: AgentRegistry?) -> String {
        switch lock {
        case .agentLock(let held):
            let program = agents?[held.agent]?.files.reader ?? held.agent.displayName
            return "\(program) locked it for its \(held.holder.rawValue) \(held.name) (pid \(held.pid))."
        case .drakkar(let detail):
            return detail.isEmpty ? "Drakkar locked it." : "Drakkar locked it: \(detail)."
        case .other(let reason):
            return reason.isEmpty ? "It is locked without a reason." : "Locked: \(reason)"
        }
    }
}
