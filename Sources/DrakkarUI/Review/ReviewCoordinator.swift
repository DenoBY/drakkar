import AppKit
import DrakkarModel
import DrakkarState

/// Plugs Review into the project window: the Review mode (View › Review), the workspace row's Merge, Push and
/// Delete, and the dialogs and notices of each project's ``ReviewStore``.
@MainActor
package final class ReviewCoordinator {
    private let center: ReviewCenter
    private let pool: TerminalPool
    private weak var hooks: WindowHooks?
    /// What lives on which machine, for the labels of copies on servers.
    var machines: MachineMarks? { hooks?.machines }
    private var presenters: [ObjectIdentifier: Presenter] = [:]
    /// The open Push branch dialog of a `ws-N` workspace; held here, as Review's store does not show it.
    private var pushDialog: PushBranchDialog?
    private lazy var mode = ReviewModeProvider(coordinator: self)

    /// Creates the coordinator; ``install(in:)`` connects it to the window hooks.
    package init(center: ReviewCenter, pool: TerminalPool) {
        self.center = center
        self.pool = pool
    }

    /// Fills the Review hooks and registers the Review mode.
    package func install(in hooks: WindowHooks) {
        self.hooks = hooks
        center.sendToAgent = { [weak self] project, pane, text in
            guard let terminal = self?.pool.terminal(for: pane, in: project) else { return false }
            terminal.sendText(text, submit: true)
            return true
        }
        center.present = { [weak self] project in
            _ = self?.store(for: project)
        }
        center.endAgent = { [weak self] _, pane in
            self?.pool.existingTerminal(for: pane.id)?.hangUp()
        }
        center.foregrounds = { [weak self] tabs in
            // A server's session not asked about yet keeps its workspace: what runs there is not known.
            self?.pool.foregrounds(in: tabs, unasked: .serverProgram(nil)) ?? [:]
        }
        hooks.review = { [weak self] project, workspace in
            self?.store(for: project).review(workspace)
        }
        hooks.reviewChanges = { [weak self] project, workspace in
            guard let store = self?.store(for: project) else { return }
            store.review(workspace)
            store.closeCommit()
        }
        hooks.reviewAgainst = { [weak self] repository, branch in
            // A project of a folder of several shows in the folder's Review.
            self?.store(for: repository.owner ?? repository).review(against: branch, in: repository)
        }
        hooks.reviewFile = { [weak self] project, workspace, file in
            self?.store(for: project).review(workspace, file: file)
        }
        hooks.reviewCommit = { [weak self] project, commit, file, parent in
            guard let self, let hooks = self.hooks else { return }
            // The copy in front, as View › Review picks it: the shown one in Review.
            self.store(for: project).review(hooks.currentCopy(of: project), commit: commit, file: file, parent: parent)
        }
        hooks.rollback = { [weak self] project, workspace, scope in
            guard let store = self?.store(for: project) else { return }
            Task { await store.beginRollback(scope, in: workspace) }
        }
        hooks.reviewMode = mode
        hooks.committed = { [weak self] project, copy in
            guard let store = self?.store(for: project), store.target === copy else { return }
            store.reload()
        }
        hooks.merge = { [weak self] project, workspace in
            guard let store = self?.store(for: project) else { return }
            Task { await store.beginMerge(workspace) }
        }
        hooks.pushWorkspace = { [weak self] project, workspace in
            guard let self else { return }
            self.push(workspace, store: self.store(for: project), in: ReviewCoordinator.window(of: project))
        }
        hooks.deleteWorkspace = { [weak self] project, workspace in
            guard let store = self?.store(for: project) else { return }
            if project.workspaceGroup(of: workspace) != nil || project.isGroupCopy(workspace) {
                Self.beginGroupDelete(workspace, store: store, in: Self.window(of: project))
                return
            }
            Task { await store.beginDelete(workspace) }
        }
    }

    /// Opens Delete of a workspace of several repositories, or of a subagent's copy of one, once its projects
    /// are read: one dialog for all.
    private static func beginGroupDelete(_ workspace: WorkspaceModel, store: ReviewStore, in window: NSWindow?) {
        Task { [weak window] in
            let isCopy = store.project?.isGroupCopy(workspace) == true
            let facts =
                isCopy
                ? await store.freshGroupCopyDeleteFacts(of: workspace)
                : await store.freshGroupDeleteFacts(of: workspace)
            // Re-check after await: the window may have closed meanwhile.
            guard let facts, let window else { return }
            GroupDeleteDialog(facts, store: store).show(in: window)
        }
    }

    fileprivate func store(for project: ProjectStore) -> ReviewStore {
        let store = center.store(for: project)
        presenters = presenters.filter { $0.value.project != nil }
        if presenters[ObjectIdentifier(store)] == nil {
            presenters[ObjectIdentifier(store)] = Presenter(store: store, project: project, coordinator: self)
        }
        return store
    }

    /// Pushes a workspace branch; a `ws-N` branch that is not on origin yet is named in Push branch first.
    private func push(_ workspace: WorkspaceModel, store: ReviewStore, in window: NSWindow?) {
        if store.isGroup(workspace) {
            pushGroup(workspace, store: store, in: window)
            return
        }
        let isPushed = store.target === workspace && store.targetFacts?.status.upstream != nil
        guard !isPushed, let proposal = store.proposedBranchName(for: workspace), let window else {
            Task { await store.push(workspace) }
            return
        }
        showPushDialog(workspace, proposal: proposal, store: store, in: window)
    }

    /// Pushes every project's branch of a workspace of several repositories; a `ws-N` branch no project
    /// pushed yet is named in Push branch first, for all of them.
    private func pushGroup(_ workspace: WorkspaceModel, store: ReviewStore, in window: NSWindow?) {
        Task { [weak self, weak window] in
            let proposal = await store.groupBranchProposal(of: workspace)
            // Re-check after await: the window may have closed meanwhile.
            guard let self, let proposal, let window else {
                await store.pushGroup(workspace)
                return
            }
            self.showPushDialog(workspace, proposal: proposal, store: store, in: window)
        }
    }

    private func showPushDialog(
        _ workspace: WorkspaceModel,
        proposal: BranchProposal,
        store: ReviewStore,
        in window: NSWindow
    ) {
        let dialog = PushBranchDialog(workspace, proposal: proposal, store: store)
        dialog.onClose = { [weak self, weak dialog] in
            if self?.pushDialog === dialog { self?.pushDialog = nil }
        }
        pushDialog = dialog
        dialog.show(in: window)
    }

    fileprivate func actions(for project: ProjectStore) -> ReviewActions {
        ReviewActions(
            showEndMenu: { [weak self] store, workspace, anchor in
                self?.showEndMenu(store: store, workspace: workspace, anchor: anchor)
            },
            openFile: { [weak self, weak project] url, line in
                guard let project else { return }
                self?.hooks?.openFileInEditor?(project, url, line)
            },
            showLog: { [weak self, weak project] branch in
                guard let project else { return }
                self?.hooks?.showGitLog?(project, branch.map(GitLogFocus.branch))
            },
            machines: { [weak self] in self?.hooks?.machines },
            files: { [weak self, weak project] in
                guard let project else { return nil }
                return self?.hooks?.filesStore?(project)
            }
        )
    }

    /// Commit… of the conflict dialog: uncommitted changes stand in the way of the merge, in the folder it ran
    /// in (the main checkout's or a parent workspace's) or in the workspace Resolve myself starts in.
    fileprivate func commit(_ project: ProjectStore, folder: URL, completion: @escaping (Bool) -> Void) {
        let copy = project.workspace(at: folder) ?? project.main
        guard let commit = hooks?.commit else { return completion(false) }
        commit(project, CommitRequest(copy: copy, allFiles: false, message: nil, completion: completion))
    }

    /// Merge into main… / Push branch, opening upward from the split button.
    private func showEndMenu(store: ReviewStore, workspace: WorkspaceModel, anchor: NSView) {
        guard let window = anchor.window else { return }
        if store.isGroup(workspace) {
            showGroupEndMenu(store: store, workspace: workspace, anchor: anchor, in: window)
            return
        }
        let main = store.mergeTarget(of: workspace).name
        var merge = MenuItem("Merge into \(main)…", icon: .merge) {
            Task { await store.beginMerge(workspace) }
        }
        merge.note = "local"
        // The short reason on the right, the full one in the hint.
        if let block = workspace.mergeBlock {
            merge.isEnabled = false
            merge.note = block.note
            merge.hint = block.reason
        } else if let refusal = store.targetMergeRefusal {
            merge.isEnabled = false
            merge.note = refusal.note
            merge.hint = refusal.reason
        }
        let facts = store.targetFacts
        let upToDate = facts?.status.upstream != nil && facts?.status.ahead == 0
        var push = MenuItem("Push branch", icon: .push) { [weak self, weak window] in
            self?.push(workspace, store: store, in: window)
        }
        push.note = upToDate ? "Up to date" : "origin"
        if let block = workspace.pushBlock {
            push.isEnabled = false
            push.note = block.note
            push.hint = block.reason
        } else if upToDate {
            push.isEnabled = false
        }
        showEndMenu(merge: merge, push: push, anchor: anchor, window: window)
    }

    /// Merge N projects… / Push branch of a workspace of several repositories.
    private func showGroupEndMenu(store: ReviewStore, workspace: WorkspaceModel, anchor: NSView, in window: NSWindow) {
        let ahead = store.target === workspace ? store.projectsWithCommits : []
        let count = store.groupFinishCount
        let single = store.targetProjects.count == 1
        let mergeTitle =
            single ? "Merge into \(ahead.first?.mergeBranch ?? store.mainBranch)…" : GroupFinishTitle.merge(count)
        var merge = MenuItem(mergeTitle, icon: .merge) { Task { await store.beginGroupMerge(workspace) } }
        merge.note =
            ahead.isEmpty ? "local" : ahead.map { "\($0.project.name) → \($0.mergeBranch)" }.joined(separator: " · ")
        var push = MenuItem("Push branch", icon: .push) { [weak self, weak window] in
            self?.pushGroup(workspace, store: store, in: window)
        }
        push.note = ahead.isEmpty ? "origin" : "in " + ahead.map(\.project.name).joined(separator: ", ")
        if let block = store.groupMergeBlock(of: workspace) {
            merge.isEnabled = false
            merge.note = block.note
            merge.hint = block.reason
        }
        if let block = store.groupPushBlock(of: workspace) {
            push.isEnabled = false
            push.note = block.note
            push.hint = block.reason
        }
        showEndMenu(merge: merge, push: push, anchor: anchor, window: window)
    }

    /// Opens the end menu above `anchor`, its right edge on the anchor's.
    private func showEndMenu(merge: MenuItem, push: MenuItem, anchor: NSView, window: NSWindow) {
        let entries: [MenuEntry] = [.item(merge), .divider, .item(push)]
        let menu = PopupMenu(entries, width: ReviewMetrics.endMenuWidth)
        let rect = anchor.convert(anchor.bounds, to: nil)
        let height = ReviewMetrics.menuPadding * 2 + Metrics.menuRowHeight * 2 + ReviewMetrics.menuDivider
        let top = NSPoint(x: rect.maxX - ReviewMetrics.endMenuWidth, y: rect.maxY + ReviewMetrics.endMenuGap + height)
        if let split = anchor as? FooterSplitButton { split.more.isOn = true }
        menu.show(in: window, anchor: nil, placement: .at(top)) {
            (anchor as? FooterSplitButton)?.more.isOn = false
        }
    }

    /// The window that shows `project`: a server's place shows in its project's tab, a project of a folder of
    /// several in the folder's.
    fileprivate static func window(of project: ProjectStore) -> NSWindow? {
        ProjectWindowController.holding(project)?.window
    }
}

extension ReviewCoordinator {
    /// The tooltip of Undo after Delete while the project's teardown waits for the purge.
    static func undoHint(_ undo: DeleteUndo) -> String? {
        undo.teardownWaits ? "Brings the folder and the branch back; teardown has not run yet" : nil
    }
}

/// The Review mode of a project window: the target chip and CHANGED FILES in the sidebar, the diff
/// in the work area.
///
/// The window asks for the two halves one after the other when the mode first shows; the first
/// makes CHANGED FILES and parks it, the second takes it, so both halves share one tree.
@MainActor
private final class ReviewModeProvider: WorkAreaProvider {
    private weak var coordinator: ReviewCoordinator?
    private var parked: [ObjectIdentifier: (project: WeakProject, list: ReviewFileList)] = [:]

    struct WeakProject {
        weak var value: ProjectStore?
    }

    init(coordinator: ReviewCoordinator) {
        self.coordinator = coordinator
    }

    func makeSidebar(for project: ProjectStore) -> NSView? {
        guard let coordinator else { return nil }
        let store = coordinator.store(for: project)
        store.resume()
        return ReviewSidebarView(
            store: store,
            project: project,
            fileList: fileList(for: project),
            machines: { [weak coordinator] in coordinator?.machines }
        )
    }

    func makeWorkArea(for project: ProjectStore) -> NSView {
        guard let coordinator else { return EmptyStateView(title: "Review") }
        let store = coordinator.store(for: project)
        store.resume()
        return ReviewView(
            store: store,
            project: project,
            fileList: fileList(for: project),
            actions: coordinator.actions(for: project)
        )
    }

    func shownCopy(of project: ProjectStore) -> WorkspaceModel? {
        coordinator?.store(for: project).target
    }

    private func fileList(for project: ProjectStore) -> ReviewFileList {
        parked = parked.filter { $0.value.project.value != nil }
        if let waiting = parked.removeValue(forKey: ObjectIdentifier(project)) { return waiting.list }
        let list = ReviewFileList()
        parked[ObjectIdentifier(project)] = (WeakProject(value: project), list)
        return list
    }
}

/// Shows the dialogs and notices of one project's review in its window.
@MainActor
private final class Presenter {
    private static let log = DrakkarLog(.git)
    private(set) weak var project: ProjectStore?
    private weak var store: ReviewStore?
    private weak var coordinator: ReviewCoordinator?
    private var shownGeneration = 0
    private var shown: (view: DialogView, owner: AnyObject?)?
    private var loop: ObservationLoop?

    init(store: ReviewStore, project: ProjectStore, coordinator: ReviewCoordinator) {
        self.store = store
        self.project = project
        self.coordinator = coordinator
        loop = ObservationLoop { [weak self] in self?.render() }
    }

    private func render() {
        guard let store, let project else { return }
        let generation = store.dialogGeneration
        let dialog = store.dialog
        if generation != shownGeneration {
            shownGeneration = generation
            shown?.view.close()
            shown = nil
            guard let dialog else { return }
            guard let controller = ProjectWindowController.holding(project), let window = controller.window else {
                // A dialog no one sees would stay open for good, and keep its workspace from a Delete.
                Self.log.error("No window holds the project of a Review dialog; it is closed unshown")
                store.closeDialog()
                return
            }
            // Asked for a place the tab does not show: the dialog speaks of what is in front.
            let place = project.owner ?? project
            if controller.project !== place { place.tabStore.showPlace(place) }
            let made = ReviewDialogs.make(dialog, store: store, links: links(project))
            made.view.show(in: window, focus: Self.focus(of: made.owner))
            shown = made
        }
    }

    /// The view that takes the keyboard in a dialog: the Rollback tree; else the dialog.
    private static func focus(of owner: AnyObject?) -> NSView? {
        (owner as? RollbackDialog)?.tree
    }

    private func links(_ project: ProjectStore) -> ReviewDialogs.Links {
        ReviewDialogs.Links(
            commit: { [weak coordinator, weak project] folder, completion in
                guard let project, let coordinator else { return completion(false) }
                coordinator.commit(project, folder: folder, completion: completion)
            }
        )
    }
}
