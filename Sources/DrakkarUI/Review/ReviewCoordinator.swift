import AppKit
import DrakkarModel
import DrakkarState

/// Plugs Review into the project window: the Changes panel (View › Review) and the tabs of diffs, the workspace row's
/// Merge, Push and Delete, and the dialogs and notices of each project's ``ReviewStore``.
@MainActor
package final class ReviewCoordinator {
    private let center: ReviewCenter
    private let pool: TerminalPool
    private weak var hooks: WindowHooks?
    private var presenters: [ObjectIdentifier: Presenter] = [:]
    private var screens: [ObjectIdentifier: ReviewScreen] = [:]
    /// The open Push branch dialog of a `ws-N` workspace; held here, as Review's store does not show it.
    private var pushDialog: PushBranchDialog?

    /// Creates the coordinator; `hooks` lead to the window's other parts.
    package init(center: ReviewCenter, pool: TerminalPool, hooks: WindowHooks) {
        self.center = center
        self.pool = pool
        self.hooks = hooks
        center.delegate = self
    }

    /// Opens Delete of a workspace of several repositories, or of a subagent's copy of one, once its projects
    /// are read: one dialog for all.
    private static func beginGroupDelete(_ workspace: WorkspaceModel, store: ReviewStore, in window: NSWindow?) {
        Task { [weak window] in
            let isCopy = store.isGroupCopy(workspace)
            let facts =
                isCopy
                ? await store.groupFinish.freshGroupCopyDeleteFacts(of: workspace)
                : await store.groupFinish.freshGroupDeleteFacts(of: workspace)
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
        guard !isPushed, let proposal = store.finish.proposedBranchName(for: workspace), let window else {
            Task { await store.finish.push(workspace) }
            return
        }
        showPushDialog(workspace, proposal: proposal, store: store, in: window)
    }

    /// Pushes every project's branch of a workspace of several repositories; a `ws-N` branch no project
    /// pushed yet is named in Push branch first, for all of them.
    private func pushGroup(_ workspace: WorkspaceModel, store: ReviewStore, in window: NSWindow?) {
        Task { [weak self, weak window] in
            let proposal = await store.groupFinish.groupBranchProposal(of: workspace)
            // Re-check after await: the window may have closed meanwhile.
            guard let self, let proposal, let window else {
                await store.groupFinish.pushGroup(workspace)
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

    /// The Changes panel and the tabs of diffs of `project`, which share it.
    private func screen(of project: ProjectStore) -> ReviewScreen {
        let store = store(for: project)
        screens = screens.filter { $0.value.project != nil }
        if let known = screens[ObjectIdentifier(store)] { return known }
        let made = ReviewScreen(store: store, project: project, actions: actions(for: project))
        screens[ObjectIdentifier(store)] = made
        return made
    }

    /// The views of the tabs of diffs.
    package var tabContent: [String: (ProjectStore, TabModel) -> NSView] {
        [
            ReviewDiffTab.kind: { [weak self] project, tab in
                self.map { ReviewDiffTabView(tab: tab, screen: $0.screen(of: project)) } ?? NSView()
            }
        ]
    }

    private func actions(for project: ProjectStore) -> ReviewActions {
        ReviewActions(
            finishItems: { [weak self, weak project] store, workspace in
                let window = project.flatMap(Self.window(of:))
                return self?.finishItems(store: store, workspace: workspace, window: window)
                    ?? (MenuItem("Merge"), MenuItem("Push branch"))
            },
            delete: { [weak self, weak project] workspace in
                guard let project else { return }
                self?.perform(.deleteWorkspace(project, workspace))
            },
            openFile: { [weak self, weak project] url, line in
                guard let project else { return }
                self?.hooks?.perform(.openFileInEditor(project, url, line: line))
            },
            machines: { [weak self] in self?.hooks?.machines },
            files: { [weak self, weak project] in
                guard let project else { return nil }
                return self?.hooks?.files?.store(for: project)
            }
        )
    }

    /// Commit… of the conflict dialog: uncommitted changes stand in the way of the merge, in the folder it ran
    /// in (the main checkout's or a parent workspace's) or in the workspace Resolve myself starts in.
    fileprivate func commit(_ project: ProjectStore, folder: URL, completion: @escaping (Bool) -> Void) {
        let copy = project.workspace(at: folder) ?? project.main
        guard let git = hooks?.git else { return completion(false) }
        git.perform(.commit(project, CommitRequest(copy: copy, allFiles: false, message: nil, completion: completion)))
    }

    /// Merge into main… and Push branch of a workspace, each with why it is off.
    private func finishItems(
        store: ReviewStore,
        workspace: WorkspaceModel,
        window: NSWindow?
    ) -> (merge: MenuItem, push: MenuItem) {
        if store.isGroup(workspace) { return groupFinishItems(store: store, workspace: workspace, window: window) }
        let main = store.mergeTarget(of: workspace).name
        var merge = MenuItem("Merge into \(main)…", icon: .merge) {
            Task { await store.finish.beginMerge(workspace) }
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
        return (merge, push)
    }

    /// Merge N projects… and Push branch of a workspace of several repositories; the hint of Merge names each
    /// project's branches.
    private func groupFinishItems(
        store: ReviewStore,
        workspace: WorkspaceModel,
        window: NSWindow?
    ) -> (merge: MenuItem, push: MenuItem) {
        let ahead = store.target === workspace ? store.projectsWithCommits : []
        let count = store.groupFinishCount
        let single = store.targetProjects.count == 1
        let mergeTitle =
            single ? "Merge into \(ahead.first?.mergeBranch ?? store.mainBranch)…" : GroupFinishTitle.merge(count)
        var merge = MenuItem(mergeTitle, icon: .merge) { Task { await store.groupFinish.beginGroupMerge(workspace) } }
        merge.note =
            ahead.isEmpty ? "local" : ahead.map { "\($0.project.name) → \($0.mergeBranch)" }.joined(separator: " · ")
        if !single, !ahead.isEmpty {
            merge.hint =
                ahead.map { "Merge \($0.facts.branch ?? "") into \($0.mergeBranch) in \($0.project.name)" }
                .joined(separator: "; ")
        }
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
        return (merge, push)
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

/// Shows the dialogs and notices of one project's review in its window.
@MainActor
private final class Presenter {
    // swiftlint:disable:previous ui_logic_whole_store - opens the dialogs of the project its window holds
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

extension ReviewCoordinator: ReviewPerformer {
    package func changesPanel(for project: ProjectStore) -> NSView {
        ReviewPanelView(screen: screen(of: project))
    }

    package func showLine(_ line: Int?, of path: String, in copy: URL, of project: ProjectStore) -> Bool {
        screen(of: project).diffInFront?.showLine(line, of: path, in: copy) == true
    }

    // swiftlint:disable:next cyclomatic_complexity
    package func perform(_ action: ReviewAction) {
        switch action {
        case .review(let project, let workspace):
            store(for: project).review(workspace)
        case .reviewChanges(let project, let workspace):
            let store = store(for: project)
            store.review(workspace)
            store.showOwnChanges()
        case .reviewAgainst(let repository, let branch):
            // A project of a folder of several shows in the folder's Review.
            store(for: repository.owner ?? repository).review(against: branch, in: repository)
        case .reviewFile(let project, let workspace, let path):
            store(for: project).review(workspace, file: path)
        case .reviewCommit(let project, let commit, let file, let parent):
            guard let hooks else { return }
            // The copy in front, as View › Review picks it.
            store(for: project).review(hooks.currentCopy(of: project), commit: commit, file: file, parent: parent)
        case .rollback(let project, let workspace, let scope):
            let store = store(for: project)
            Task { await store.beginRollback(scope, in: workspace) }
        case .committed(let project, let copy):
            let store = store(for: project)
            guard store.target === copy else { return }
            store.reload()
        case .merge(let project, let workspace):
            let store = store(for: project)
            Task { await store.finish.beginMerge(workspace) }
        case .pushWorkspace(let project, let workspace):
            push(workspace, store: store(for: project), in: Self.window(of: project))
        case .deleteWorkspace(let project, let workspace):
            let store = store(for: project)
            if project.groups.workspaceGroup(of: workspace) != nil || project.agentCopies.isGroupCopy(workspace) {
                Self.beginGroupDelete(workspace, store: store, in: Self.window(of: project))
                return
            }
            Task { await store.finish.beginDelete(workspace) }
        }
    }
}

extension ReviewCoordinator: ReviewCenterDelegate {
    package func sendToAgent(_ text: String, in pane: PaneModel, of project: ProjectStore) -> Bool {
        guard let terminal = pool.terminal(for: pane, in: project) else { return false }
        terminal.sendText(text, submit: true)
        return true
    }

    package func present(_ project: ProjectStore) {
        _ = store(for: project)
    }

    package func endAgent(in pane: PaneModel, of project: ProjectStore) {
        pool.existingTerminal(for: pane.id)?.hangUp()
    }

    package func foregrounds(in tabs: [TabModel]) -> [UUID: PaneForeground] {
        // A server's session not asked about yet keeps its workspace: what runs there is not known.
        pool.foregrounds.known(in: tabs, unasked: .serverProgram(nil))
    }
}
