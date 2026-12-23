import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// The Git screens: Commit, the branch menu's actions and the Git log panel, whose commits open in Review and whose
/// commits' files open in the preview tab of diffs.
///
/// The composition root creates one and installs it as ``WindowParts/git``; each project gets
/// its own scenarios and log model, made when first needed.
@MainActor
package final class GitFeature {
    private let services: GitScreenServices
    /// How long a dialog waits for what it reads before it opens still reading.
    private let dialogGrace: Duration
    private var projects: [ObjectIdentifier: ProjectGit] = [:]
    /// What runs after a commit or pushes a workspace.
    private(set) weak var hooks: WindowHooks?

    /// Creates the feature on the services the stores need beyond the project's `GitClient`.
    ///
    /// - Parameters:
    ///   - services: What the stores need beyond the project's `GitClient`.
    ///   - hooks: The window's other parts, such as Review.
    ///   - dialogGrace: How long a dialog that reads what it shows waits for it before it opens still reading.
    package init(services: GitScreenServices, hooks: WindowHooks, dialogGrace: Duration = DialogOpening.grace) {
        self.services = services
        self.hooks = hooks
        self.dialogGrace = dialogGrace
    }

    /// The views of the tabs of commits' files.
    package var tabContent: [String: (ProjectStore, TabModel) -> NSView] {
        [
            CommitFileTab.kind: { [weak self] project, tab in
                guard case .custom(let content) = tab.content, let file = CommitFileTab(content) else {
                    return NSView()
                }
                return CommitDiffTabView(file, tab: tab, project: project) { [weak self, weak project] commit, file in
                    guard let project else { return }
                    self?.openInReview(project, commit: commit, path: file.path, parent: file.parent)
                }
            }
        ]
    }

    // MARK: - Per project

    /// The project whose window shows the git windows of `project`: its folder of several for a repository
    /// of one, else itself.
    private func host(of project: ProjectStore) -> ProjectStore {
        project.owner ?? project
    }

    /// True while one of the Git dialogs of the window of `project` is open or its update runs.
    func isPresenting(_ project: ProjectStore) -> Bool {
        state(of: project).isBusy
    }

    /// The Git screens of the window of `project`: a repository of a folder of several shares its folder's,
    /// so one Git dialog at a time opens in that window and its Git log reads again.
    func state(of project: ProjectStore) -> ProjectGit {
        let project = host(of: project)
        projects = projects.filter { $0.value.flow.isOpen }
        if let known = projects[ObjectIdentifier(project)] { return known }
        let flow = GitFlow(project: project, services: services, dialogGrace: dialogGrace, window: self)
        let made = ProjectGit(flow: flow)
        projects[ObjectIdentifier(project)] = made
        return made
    }

    /// The git scenarios of the window of `project`.
    package func flow(of project: ProjectStore) -> GitFlow {
        state(of: project).flow
    }

    /// The window that shows `project`, the key one first.
    private func window(for project: ProjectStore) -> NSWindow? {
        let project = host(of: project)
        return candidateWindows.first { ($0.windowController as? ProjectWindowController)?.project === project }
    }

    /// The window for the notice of `project`: the one that shows it, else the one that holds its tab, as after a
    /// switch to another project or place while a push ran.
    func noticeWindow(for project: ProjectStore) -> NSWindow? {
        window(for: project) ?? ProjectWindowController.holding(project)?.window
    }

    private var candidateWindows: [NSWindow] {
        [NSApp.keyWindow].compactMap(\.self) + NSApp.windows
    }

    /// Shows `dialog` with the window key and `focus` (the dialog itself by default) first responder.
    ///
    /// A dialog opened right after another one closed, or from a menu, can lose focus to the control that
    /// regained it on that dismissal; focus is taken again once the current event settles.
    private func focusDialog(_ dialog: DialogView, focus: NSView?, in window: NSWindow) {
        if !window.isKeyWindow { window.makeKeyAndOrderFront(nil) }
        dialog.show(in: window, focus: focus)
        let target = focus ?? dialog
        DispatchQueue.main.async { [weak dialog, weak target, weak window] in
            guard let dialog, dialog.superview != nil, let target, let window else { return }
            if !window.isKeyWindow { window.makeKeyAndOrderFront(nil) }
            if let responder = window.firstResponder as? NSView,
                responder === dialog || responder.isDescendant(of: dialog)
            {
                return
            }
            window.makeFirstResponder(target)
        }
    }

    /// Opens `commit` in the Review of the copy in front, at `path` when given, and keeps the Git log open.
    ///
    /// `path` is in the commit's repository; a merge commit shows against `parent`, its first when `nil`.
    package func openInReview(_ project: ProjectStore, commit: Commit, path: String? = nil, parent: String? = nil) {
        hooks?.perform(.reviewCommit(host(of: project), commit, file: path, parent: parent))
    }

    /// Opens a file of a commit of the Git log in the preview tab of diffs, the keyboard going to it; the Changes panel
    /// stays on what it shows.
    ///
    /// - Parameters:
    ///   - project: The project of the Git log.
    ///   - commit: The commit.
    ///   - path: The file's path in the commit's repository.
    ///   - parent: The parent of a merge commit to show it against; `nil` for its first parent.
    ///   - keeps: Keeps its tab: the next file opens in another one.
    package func openFile(
        _ project: ProjectStore,
        commit: Commit,
        path: String,
        parent: String? = nil,
        keeps: Bool = false
    ) {
        let window = host(of: project)
        window.tabState.openCommitFile(CommitFileTab(commit: commit, path: path, parent: parent), keeps: keeps)
        // The preview tab in front already takes the next file without coming forward.
        DispatchQueue.main.async { [weak window] in
            guard let window else { return }
            ProjectWindowController.holding(window)?.focusTab(of: window)
        }
    }

    /// The Git log of a project, for the harness and the panel.
    package func log(of project: ProjectStore) -> GitLogStore {
        state(of: project).log
    }

    /// Opens the Git log panel and reads it again; a branch replaces the filters with that branch alone, a
    /// commit is selected, read back to and shown through any filter.
    func showLog(_ project: ProjectStore, focus: GitLogFocus? = nil) {
        let window = host(of: project)
        if !window.viewState.isGitLogOpen { window.viewState.toggleGitLog() }
        focusCommits(of: project)
        flow(of: project).showLog(focus)
    }

    /// Gives the keyboard to the commit list of the Git log of `project`, now or once its panel is in the window.
    private func focusCommits(of project: ProjectStore) {
        let state = state(of: project)
        if let panel = state.logPanel, panel.window != nil {
            if !panel.isHiddenOrHasHiddenAncestor { panel.focusCommits() }
        } else if host(of: project).repository.hasRepositories {
            state.focusesCommitsWhenShown = true
        }
    }

    /// True once after ``showLog(_:focus:)`` asked for the commit list of `project` before its panel was shown.
    func takeCommitsFocus(of project: ProjectStore) -> Bool {
        let state = state(of: project)
        defer { state.focusesCommitsWhenShown = false }
        return state.focusesCommitsWhenShown
    }

    // MARK: - Windows

    /// Opens the Commit window; resolves to its model once it is shown, `nil` when it is not.
    ///
    /// A copy with nothing to commit gets the notice Nothing to commit instead of the window.
    @discardableResult
    package func showCommit(_ project: ProjectStore, request: CommitRequest) async -> CommitStore? {
        await flow(of: project).showCommit(
            project,
            copy: request.copy,
            allFiles: request.allFiles,
            message: request.message,
            completion: request.completion
        )
    }

    /// Opens Push….
    ///
    /// - Parameters:
    ///   - project: The project pushed from.
    ///   - copy: The copy whose branch is pushed; the main checkout when `nil`.
    ///   - force: Pushes with `--force-with-lease`, after an amend of a pushed commit.
    ///   - onEnd: Runs once the window, or Push rejected after it, closes, whether it pushed or not.
    /// - Returns: The window's model once it is shown, loaded or still loading, `nil` when it was not shown.
    @discardableResult
    package func showPush(
        _ project: ProjectStore,
        copy: WorkspaceModel? = nil,
        force: Bool = false,
        onEnd: (() -> Void)? = nil
    ) async -> PushStore? {
        await flow(of: project).showPush(project, copy: copy, force: force, onEnd: onEnd)
    }

    /// Update project ⌥⌘T: updates at once, or opens the window to choose Merge or Rebase or to say why Update
    /// cannot run.
    ///
    /// - Returns: The window's model once it is shown, `nil` when the update ran without it or nothing was shown.
    @discardableResult
    package func showUpdate(_ project: ProjectStore) async -> UpdateStore? {
        await flow(of: project).showUpdate(project)
    }

    /// Opens New branch…, starting from `base` when given.
    @discardableResult
    package func showNewBranch(_ project: ProjectStore, base: String? = nil) async -> NewBranchStore? {
        await flow(of: project).showNewBranch(project, base: base)
    }

    /// Opens New branch in all projects… of a folder of several repositories.
    @discardableResult
    package func showNewBranchInAllProjects(_ root: ProjectStore) async -> NewBranchStore? {
        await flow(of: root).showNewBranchInAllProjects(root)
    }

    /// Opens Checkout tag or revision….
    ///
    /// - Parameter project: The project whose main checkout changes.
    /// - Returns: The window's model once it is shown and loading, `nil` when it was not shown.
    @discardableResult
    package func showCheckout(_ project: ProjectStore) async -> CheckoutStore? {
        await flow(of: project).showCheckout(project)
    }

    /// Update all projects ⌥⌘T of a folder of several, then a notice with a line per project.
    package func updateAllProjects(_ root: ProjectStore) async {
        await flow(of: root).updateAllProjects(root)
    }

    // MARK: - Branch menu

    /// The menu of one branch: Checkout, New branch from it, Show in Git log, Diff with it, Add to favourites,
    /// Rename… and Delete; the `›` of a branch row in the branch menu and the right click on a branch in the Git
    /// log.
    ///
    /// Checkout switches the main checkout at once: the branch is already picked, so the Checkout tag or
    /// revision window would only ask again. It is off for the current branch and for one a workspace holds.
    /// In the branch menu it opens as the row's submenu beside the branch menu, which stays open; Add to
    /// favourites leaves the branch menu open, every other item closes both.
    ///
    /// - Parameters:
    ///   - project: The branch's repository: a project of a folder of several for its own branch.
    ///   - ref: The branch.
    ///   - place: Where the menu opens.
    /// - Returns: The menu.
    func branchActions(_ project: ProjectStore, ref: BranchRef, in place: BranchMenuPlace = .branchMenu)
        -> PopupMenu
    {
        let entries = branchEntries(project, ref: ref, in: place)
        guard case .branchMenu = place else { return PopupMenu(entries, width: Metrics.rowMenuWidth) }
        // The title bar's menu fits its longest row, as Merge 'feature/login' into 'main'.
        let items = entries.compactMap { entry -> MenuItem? in
            if case .item(let item) = entry { return item }
            return nil
        }
        return PopupMenu(entries, width: PopupMenu.width(fitting: items, in: Self.branchMenuWidths))
    }

    /// The rows of ``branchActions(_:ref:in:)``.
    func branchEntries(_ project: ProjectStore, ref: BranchRef, in place: BranchMenuPlace) -> [MenuEntry] {
        let holder = ref.kind == .local ? project.branchHolders[ref.name] : nil
        let hint = holder == nil ? "Switch your main checkout to \(ref.name)" : GitText.heldByAnotherWorktree
        var checkout = MenuItem("Checkout", icon: .branch, hint: hint) { [weak self, weak project] in
            guard let self, let project else { return }
            Task { await self.flow(of: project).checkOut(ref, in: project) }
        }
        let git = state(of: project)
        checkout.isEnabled = !ref.isCurrent && holder == nil && !git.isBusy
        checkout.note = holder.map { project.checkedOutNote(holder: $0) }
        let newBranch = MenuItem("New branch from \(ref.name)…", icon: .plus) { [weak self, weak project] in
            guard let self, let project else { return }
            Task { await self.showNewBranch(project, base: ref.name) }
        }
        var favourite = Self.favouriteItem(project, ref: ref)
        var entries: [MenuEntry] = [
            .header(ref.kind == .remote ? "REMOTE BRANCH" : "BRANCH", trailing: ref.name), .item(checkout),
            .item(newBranch),
        ]
        let delete: MenuItem
        switch place {
        case .branchMenu:
            entries.append(.item(showInLog(project, ref: ref)))
            if let diff = diffWith(project, ref: ref, menuWidth: Self.branchMenuWidths.upperBound) {
                entries.append(.item(diff))
            }
            let integration = integrationItems(project, ref: ref)
            if !integration.isEmpty { entries += [.divider] + integration.map(MenuEntry.item) }
            // The branch menu stays open, so the star changes in place and the next one can be set.
            favourite.keepsParentMenuOpen = true
            delete = deleteItem(project, ref: ref, holder: holder)
        case .gitLog(let log, let key):
            if let diff = diffWith(project, ref: ref, menuWidth: Metrics.rowMenuWidth) { entries.append(.item(diff)) }
            // The log shows its branches and their state already: Delete plans from that, without reading
            // the log again on every right click.
            delete = deleteItem(log.deletionPlan(for: [key]), picked: 1, of: project)
        }
        entries += [.divider, .item(favourite), .divider]
        if ref.kind == .local { entries.append(.item(renameItem(project, ref: ref))) }
        entries.append(.item(delete))
        return entries
    }

    /// The right-click menu of the branches `keys` picked in the Git log `log`: the menu of the branch alone
    /// (``branchEntries(_:ref:in:)``), or Delete N branches alone for several.
    ///
    /// - Parameters:
    ///   - log: The Git log panel's store, which plans the deletion.
    ///   - keys: The branches picked, the one right-clicked among them.
    ///   - branch: The branch right-clicked.
    ///   - owner: Its repository's store.
    /// - Returns: The menu's rows.
    func logBranchEntries(
        _ log: GitLogStore,
        keys: Set<BranchKey>,
        branch: BranchRef,
        owner: ProjectStore
    ) -> [MenuEntry] {
        if keys.count == 1, let key = keys.first {
            return branchEntries(owner, ref: branch, in: .gitLog(log, key))
        }
        return [.item(deleteItem(log.deletionPlan(for: keys), picked: keys.count, of: owner))]
    }

    /// Diff with '<branch>': Review of your branch compared with the branch, as picking it in the base list.
    ///
    /// None for the current branch. The name is cut in the middle to fit a menu `menuWidth` wide.
    private func diffWith(_ project: ProjectStore, ref: BranchRef, menuWidth: CGFloat) -> MenuItem? {
        guard !ref.isCurrent else { return nil }
        let title = { (name: String) in "Diff with '\(name)'" }
        let shown = title(Self.middleCut(ref.name, toFit: PopupMenu.titleRoom(inWidth: menuWidth), in: title))
        var item = MenuItem(shown, icon: .review) { [weak self, weak project] in
            guard let project else { return }
            self?.hooks?.perform(.reviewAgainst(project, branch: ref.name))
        }
        if shown != title(ref.name) { item.hint = title(ref.name) }
        return item
    }

    /// Show in Git log: filters the Git log by the branch of this repository and opens it.
    private func showInLog(_ project: ProjectStore, ref: BranchRef) -> MenuItem {
        MenuItem("Show in Git log", icon: .commit) { [weak self, weak project] in
            guard let self, let project else { return }
            self.flow(of: project).filterLog(by: ref, of: project)
            self.showLog(project)
        }
    }

    /// Rename… of a local branch: off while it must keep its name, the short reason as its note and the
    /// sentence as its tooltip.
    private func renameItem(_ project: ProjectStore, ref: BranchRef) -> MenuItem {
        var item = MenuItem("Rename…", icon: .pencil) { [weak self, weak project] in
            guard let self, let project else { return }
            Task { await self.showRenameBranch(project, ref: ref) }
        }
        let refusal = project.renameRefusal(ofBranch: ref.name)
        item.isEnabled = refusal == nil
        item.note = refusal?.note
        item.hint = refusal?.sentence
        return item
    }

    /// Delete in a branch row's `›` menu, by what the Git log read of the branch.
    ///
    /// The log reads its branches only once it opens; until then the branch is taken to need the question,
    /// and Delete reads the log before it plans and asks, as its `…` promised. The current branch and one a
    /// worktree holds stay, as the plan would say.
    private func deleteItem(_ project: ProjectStore, ref: BranchRef, holder: String?) -> MenuItem {
        let flow = flow(of: project)
        let plan = flow.log.deletionPlan(for: [flow.key(of: ref, in: project)])
        guard plan.going.isEmpty, plan.kept.isEmpty else { return deleteItem(plan, picked: 1, of: project) }
        Task { await flow.log.reload() }
        let kept: BranchKeptReason? = ref.isCurrent ? .current : holder.map { .checkedOut(in: $0) }
        var item = MenuItem(kept == nil ? "Delete…" : "Delete", icon: .trash) { [weak flow, weak project] in
            Task {
                guard let flow, let project else { return }
                await flow.deleteBranchOnceRead(ref, of: project)
            }
        }
        item.isDestructive = true
        item.isEnabled = kept == nil
        item.note = kept?.text
        return item
    }

    /// Delete of the branches of `plan`, picked in the window of `project`.
    private func deleteItem(_ plan: BranchDeletionPlan, picked: Int, of project: ProjectStore) -> MenuItem {
        Self.deleteItem(plan, picked: picked) { [weak self, weak project] plan in
            guard let self, let project else { return }
            self.flow(of: project).deleteBranches(plan, of: project)
        }
    }

    /// Delete for one branch, `Delete N branches` for several, red with the trash icon: with `…` when it asks
    /// first, as work or a remote branch would be lost; off, with the reason as its note, when nothing goes.
    ///
    /// - Parameters:
    ///   - plan: What Delete would do with the branches picked.
    ///   - picked: How many branches are picked: N when none goes.
    ///   - delete: Runs with `plan` when the item is picked.
    /// - Returns: The item, enabled when a branch goes.
    static func deleteItem(
        _ plan: BranchDeletionPlan,
        picked: Int,
        delete: @escaping (BranchDeletionPlan) -> Void
    ) -> MenuItem {
        let goes = plan.going.isEmpty ? picked : plan.count
        let title = picked == 1 ? "Delete" : "Delete \(plural(goes, "branch", "branches"))"
        var item = MenuItem(title + (!plan.going.isEmpty && plan.asks ? "…" : ""), icon: .trash) { delete(plan) }
        item.isDestructive = true
        item.isEnabled = !plan.going.isEmpty
        item.note = plan.note
        return item
    }

    /// Add to favourites or Remove from favourites, the star from the keyboard and the right click.
    static func favouriteItem(_ project: ProjectStore, ref: BranchRef) -> MenuItem {
        let title = project.gitState.isFavourite(ref) ? "Remove from favourites" : "Add to favourites"
        return MenuItem(title, icon: .star) { [weak project] in project?.gitState.toggleFavourite(ref) }
    }
}

/// The Git screens of one project window: its scenarios and what the window shows of them.
@MainActor
final class ProjectGit {
    let flow: GitFlow
    weak var logPanel: GitLogPanel?
    var focusesCommitsWhenShown = false
    /// The Git dialog open for the project.
    weak var presented: DialogView?
    /// True while one of the Git dialogs is open.
    ///
    /// A dialog whose window closed, or that left its window, counts as closed: its dismissal, which
    /// clears ``presented``, never runs then, and the project would refuse every Git dialog and Checkout.
    var isPresenting: Bool {
        guard let presented, presented.superview != nil, let window = presented.window else { return false }
        return window.isVisible
    }
    var log: GitLogStore { flow.log }
    var actions: GitActions { flow.actions }
    var isBusy: Bool { flow.isBusy }

    init(flow: GitFlow) {
        self.flow = flow
        flow.actions.dialogs = self
    }
}

extension ProjectGit: GitDialogs {}

extension DialogView: GitShownDialog {}

extension GitFeature: GitFlowWindow {
    package func show(_ dialog: GitDialog, for project: ProjectStore) -> (any GitShownDialog)? {
        guard let window = window(for: project) else { return nil }
        let (view, focus) = view(of: dialog, in: window)
        state(of: project).presented = view
        focusDialog(view, focus: focus, in: window)
        return view
    }

    private func view(of dialog: GitDialog, in window: NSWindow) -> (DialogView, focus: NSView?) {
        switch dialog {
        case .commit(let store, let onDone):
            let made = CommitDialog.make(store: store, onDone: onDone)
            return (made.dialog, made.focus)
        case .push(let store, let onPush, let onCancel):
            let made = PushDialogs.push(store: store, onPush: onPush, onCancel: onCancel)
            return (made.dialog, made.focus)
        case .pushRejected(let store, let onUpdate, let onCancel):
            return (PushDialogs.rejected(store: store, onUpdate: onUpdate, onCancel: onCancel), nil)
        case .update(let store, let onUpdate, let onCancel):
            return (UpdateDialog.make(store: store, onUpdate: onUpdate, onCancel: onCancel), nil)
        case .updateAll(let question, let onUpdate, let onCancel):
            let windowClose = WindowCloseWatch(window, onClose: onCancel)
            let answering = { (answer: @escaping () -> Void) in
                {
                    windowClose.stop()
                    answer()
                }
            }
            let made = UpdateDialog.make(
                question: question,
                onUpdate: answering(onUpdate),
                onCancel: answering(onCancel)
            )
            return (made, nil)
        case .newBranch(let store, let onCreate, let onCancel):
            let made = NewBranchDialog.make(store: store, onCreate: onCreate, onCancel: onCancel)
            return (made.dialog, made.focus)
        case .checkout(let store, let onCheckout, let onCancel):
            let made = CheckoutDialog.make(store: store, onCheckout: onCheckout, onCancel: onCancel)
            return (made.dialog, made.focus)
        case .renameBranch(let store, let onRename, let onCancel):
            let made = RenameBranchDialog.make(store: store, onRename: onRename, onCancel: onCancel)
            return (made.dialog, made.focus)
        case .deleteBranches(let question, let onDelete, let onCancel):
            return (BranchDeletionDialog.make(question: question, onDelete: onDelete, onCancel: onCancel), nil)
        }
    }

    package func dismissed(_ project: ProjectStore) {
        state(of: project).presented = nil
    }

    package func post(_ content: NoticeContent, category: NoticeCategory?, for project: ProjectStore) {
        NoticeStack.of(noticeWindow(for: project))?
            .post(content, category: category, from: host(of: project).noticeSource)
    }

    package func noticeUndone(_ notice: UUID, for project: ProjectStore) -> Bool {
        guard let stack = NoticeStack.of(noticeWindow(for: project)) else { return false }
        stack.store.noticeCenter.acted(on: notice, undone: true)
        return true
    }

    package func committed(in copy: WorkspaceModel, of project: ProjectStore) {
        hooks?.perform(.committed(host(of: project), copy))
    }

    package func pushWorkspace(_ copy: WorkspaceModel, of project: ProjectStore) {
        hooks?.perform(.pushWorkspace(project, copy))
    }
}

/// Tells once that a window closes: its close leaves its dialogs without their Cancel.
final class WindowCloseWatch {
    private var observer: (any NSObjectProtocol)?
    private let onClose: () -> Void

    init(_ window: NSWindow, onClose: @escaping () -> Void) {
        self.onClose = onClose
        observer = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.observer != nil else { return }
                self.stop()
                self.onClose()
            }
        }
    }

    func stop() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
    }
}

extension GitFeature: GitPerformer {
    package func perform(_ action: GitAction) {
        switch action {
        case .commit(let project, let request):
            Task { [weak self] in await self?.showCommit(project, request: request) }
        case .push(let project):
            Task { [weak self] in await self?.showPush(project) }
        case .updateProject(let project):
            Task { [weak self] in await self?.showUpdate(project) }
        case .newBranch(let project):
            Task { [weak self] in await self?.showNewBranch(project) }
        case .checkoutRevision(let project):
            Task { [weak self] in await self?.showCheckout(project) }
        case .updateAllProjects(let project):
            Task { [weak self] in await self?.updateAllProjects(project) }
        case .pushAllProjects(let project):
            flow(of: project).pushAllProjects(project)
        case .newBranchInAllProjects(let project):
            Task { [weak self] in await self?.showNewBranchInAllProjects(project) }
        case .showGitLog(let project, let focus):
            showLog(project, focus: focus)
        case .undoBranchDeletion(let project, let undo, let notice):
            flow(of: project).undoBranchDeletion(undo, in: project, notice: notice)
        }
    }

    package func branchMenu(_ project: ProjectStore, ref: BranchRef) -> PopupMenu {
        branchActions(project, ref: ref)
    }

    package func gitLogPanel(for project: ProjectStore) -> NSView {
        let state = state(of: project)
        let panel = GitLogPanel(store: state.log, feature: self)
        state.logPanel = panel
        return panel
    }

    package func retryBranchRename(_ retry: BranchRenameRetry, in project: ProjectStore) async -> Bool {
        await flow(of: project).retryBranchRename(retry, in: project)
    }
}
