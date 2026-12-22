import DrakkarCore
import DrakkarModel
import Foundation

@MainActor
package protocol GitShownDialog: AnyObject {
    func close()
}

/// A Git dialog to show: its model and what its buttons run.
package enum GitDialog {
    case commit(CommitStore, onDone: (_ committed: Bool, _ push: Bool) -> Void)
    case push(PushStore, onPush: () -> Void, onCancel: () -> Void)
    case pushRejected(PushStore, onUpdate: (_ andPush: Bool) -> Void, onCancel: () -> Void)
    case update(UpdateStore, onUpdate: () -> Void, onCancel: () -> Void)
    /// `onCancel` also answers for the window when it closes: a window's close leaves its dialogs without their
    /// Cancel.
    case updateAll(DivergedUpdate, onUpdate: () -> Void, onCancel: () -> Void)
    case newBranch(NewBranchStore, onCreate: () -> Void, onCancel: () -> Void)
    case checkout(CheckoutStore, onCheckout: () -> Void, onCancel: () -> Void)
    case renameBranch(BranchRenameStore, onRename: () -> Void, onCancel: () -> Void)
    case deleteBranches(BranchDeletionQuestion, onDelete: () -> Void, onCancel: () -> Void)
}

/// What the window does for the git scenarios of the projects it shows.
@MainActor
package protocol GitFlowWindow: AnyObject {
    /// Shows `dialog` over the window that shows `project` and takes it as the project's open Git dialog.
    ///
    /// - Returns: The dialog shown; `nil` when no window shows the project.
    func show(_ dialog: GitDialog, for project: ProjectStore) -> (any GitShownDialog)?
    /// Forgets the open Git dialog of `project`, which closed.
    func dismissed(_ project: ProjectStore)
    /// Posts a notice of `project` to the window that shows it, else to the one that holds its tab.
    func post(_ content: NoticeContent, category: NoticeCategory?, for project: ProjectStore)
    /// Closes the notice `notice` of `project` as undone.
    ///
    /// - Returns: False when no window shows the project's notices.
    func noticeUndone(_ notice: UUID, for project: ProjectStore) -> Bool
    /// Reads again what the window shows of `copy` after a commit in it.
    func committed(in copy: WorkspaceModel, of project: ProjectStore)
    /// Starts the first push of the workspace `copy`.
    func pushWorkspace(_ copy: WorkspaceModel, of project: ProjectStore)
}

/// The git scenarios of one project window: what opens, what comes after git answered, and what is told.
///
/// A repository of a folder of several shares its folder's, so one Git dialog at a time opens in that window and
/// its Git log reads again.
@MainActor
package final class GitFlow {
    package let log: GitLogStore
    /// The project's git work that runs, and the last Update project choice.
    package let actions = GitActions()
    private let services: GitScreenServices
    private let dialogGrace: Duration
    private(set) weak var window: (any GitFlowWindow)?

    /// Creates the scenarios of the window of `project`.
    ///
    /// - Parameters:
    ///   - project: The project the window shows: the folder, for a folder of several.
    ///   - services: What the stores need beyond a project's `GitClient`, unless its place has its own.
    ///   - dialogGrace: How long a dialog that reads what it shows waits for it before it opens still reading.
    ///   - window: Shows the dialogs and the notices.
    package init(
        project: ProjectStore,
        services: GitScreenServices,
        dialogGrace: Duration = DialogOpening.grace,
        window: any GitFlowWindow
    ) {
        self.services = services
        self.dialogGrace = dialogGrace
        self.window = window
        log = GitLogStore(project: project, services: project.placeScreens?.git ?? services)
    }

    /// True while a Git dialog is open or git work runs: see ``GitActions/isBusy``.
    package var isBusy: Bool { actions.isBusy }

    /// False once the window's project is closed.
    package var isOpen: Bool { log.project != nil }

    func services(for project: ProjectStore) -> GitScreenServices {
        project.placeScreens?.git ?? services
    }

    /// Shows `dialog` unless another Git dialog of the window is open or git work runs.
    func present(_ dialog: GitDialog, for project: ProjectStore) -> (any GitShownDialog)? {
        guard !isBusy else { return nil }
        return window?.show(dialog, for: project)
    }

    func post(_ content: NoticeContent, category: NoticeCategory? = .gitReview, for project: ProjectStore) {
        window?.post(content, category: category, for: project)
    }

    func tell(_ report: GitActionReport, for project: ProjectStore) {
        post(.gitAction(report), for: project)
    }

    /// What closes the dialog a scenario showed: `shown` reads it once it is known.
    func closing(_ shown: @escaping () -> (any GitShownDialog)?, for project: ProjectStore) -> () -> Void {
        { [weak self, weak project] in
            shown()?.close()
            if let project { self?.window?.dismissed(project) }
        }
    }

    // MARK: - Git log

    /// Reads the Git log again for `focus`: a branch replaces the filters with that branch alone, a commit is
    /// selected, read back to and shown through any filter.
    package func showLog(_ focus: GitLogFocus?) {
        if case .commit(let hash, let name) = focus {
            log.reveal(hash, in: name)
            return
        }
        if case .branch(let branch) = focus {
            var filters = LogFilters()
            filters.branches = [LogBranch(ref: branch)]
            var gitSide = log.filters
            gitSide.text = ""
            log.filters = filters
            // Filters git applies read the log again by themselves; a cleared search text does not.
            if gitSide != filters { return }
        }
        Task { await log.reload() }
    }

    /// Filters the Git log by the branch `ref` of `project` alone: in a folder of several, not of each project
    /// that has it.
    package func filterLog(by ref: BranchRef, of project: ProjectStore) {
        var filters = log.filters
        filters.branches = [LogBranch(ref: ref.name, project: project.repositoryName)]
        log.filters = filters
    }

    /// The key of the branch `ref` of `project` in the window's Git log, which keys a folder of several's
    /// branches by project and a single repository's by none.
    package func key(of ref: BranchRef, in project: ProjectStore) -> BranchKey {
        BranchKey(project: log.isMultiRepo ? project.repositoryName : nil, ref: ref.fullName)
    }

    // MARK: - Commit

    /// Opens the Commit window; a copy with nothing to commit gets the notice Nothing to commit instead.
    ///
    /// - Parameters:
    ///   - project: The project committed in.
    ///   - copy: The copy whose changes are committed.
    ///   - allFiles: Every changed file checked, as for the first commit of a new repository.
    ///   - message: The message to prefill.
    ///   - completion: Runs after the commit was made (`true`), or the window closed or never opened (`false`).
    /// - Returns: The window's model once it is shown, `nil` when it is not.
    @discardableResult
    package func showCommit(
        _ project: ProjectStore,
        copy: WorkspaceModel,
        allFiles: Bool,
        message: String?,
        completion: @escaping (Bool) -> Void
    ) async -> CommitStore? {
        guard project.repository.hasRepositories, !isBusy else {
            completion(false)
            return nil
        }
        let store = CommitStore(
            project: project,
            copy: copy,
            services: services(for: project),
            allFiles: allFiles,
            message: message
        )
        // Opened once read, so it never shows empty lists that fill a moment later.
        await store.load()
        // Re-check after await: a commit, push or dialog that started meanwhile keeps the project; taking
        // `actions.commit` from a running commit would let the next git action race it.
        guard !isBusy else {
            completion(false)
            return nil
        }
        actions.commit = store
        guard !store.hasNothingToCommit else {
            completion(false)
            let nothing = NoticeMessage(.done, title: "Nothing to commit", detail: "No changes on \(store.branch)")
            post(.message(nothing), category: nil, for: project)
            return nil
        }
        let dialog = GitDialog.commit(store) { [weak self, weak project] committed, push in
            guard let self, let project else { return }
            self.window?.dismissed(project)
            completion(committed)
            guard committed else { return }
            self.committed(store, andPush: push, in: project)
        }
        guard present(dialog, for: project) != nil else {
            completion(false)
            return nil
        }
        return store
    }

    private func committed(_ store: CommitStore, andPush push: Bool, in project: ProjectStore) {
        // The window may have switched copies since it opened.
        let copy = store.copy
        Task { await log.reload() }
        window?.committed(in: copy, of: project)
        tellCommits(store.projectCommits, for: project)
        guard push else { return }
        switch store.pushAfterCommit {
        case .push(let force): Task { await showPush(project, copy: copy, force: force) }
        case .firstPushOfWorkspace: window?.pushWorkspace(copy, of: project)
        }
    }

    /// Tells what a commit across the projects of a folder of several made, a line per project:
    /// `api · 3 files · 4f2a91c`.
    private func tellCommits(_ commits: [ProjectCommit], for project: ProjectStore) {
        guard !commits.isEmpty else { return }
        let lines = commits.map { commit in
            ([commit.project, plural(commit.files, "file")] + (commit.hash.map { [GitText.short($0)] } ?? []))
                .joined(separator: " · ")
        }
        let message = NoticeMessage(
            .done,
            title: "Committed in \(plural(commits.count, "project"))",
            detail: lines.joined(separator: "\n")
        )
        post(.message(message), for: project)
    }

    // MARK: - Push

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
        guard project.repository.isGit, !isBusy else { return nil }
        let store = PushStore(
            project: project,
            copy: copy,
            details: services(for: project).details,
            force: force,
            updateMode: actions.updateMode
        )
        // Made once the commits are read: shown before, it would grow as they came in.
        await DialogOpening.wait(for: Task { await store.load() }, upTo: dialogGrace)
        weak var shown: (any GitShownDialog)?
        var closed = false
        let actions = actions
        // Esc while the push runs closes the window, and the push closes it again when it ends: `onEnd` runs once.
        let close = { [weak self, weak project] in
            guard !closed else { return }
            closed = true
            store.stopReadingSpans()
            shown?.close()
            if let project { self?.window?.dismissed(project) }
            actions.pushWindowClosed(store)
            onEnd?()
        }
        let dialog = GitDialog.push(
            store,
            onPush: { [weak self, weak project] in
                Task {
                    guard let self, let project, let end = await actions.push(store) else { return }
                    switch end {
                    case .pushed(let report):
                        close()
                        self.tell(report, for: project)
                        await self.log.reload()
                    case .rejected:
                        // The same window turns into Push rejected; closed with Esc, it already ran `onEnd`.
                        shown?.close()
                        self.showRejected(store, project: project, onEnd: closed ? nil : onEnd)
                    case .failed:
                        break
                    }
                }
            },
            onCancel: close
        )
        shown = present(dialog, for: project)
        guard shown != nil else { return nil }
        return store
    }

    private func showRejected(_ store: PushStore, project: ProjectStore, onEnd: (() -> Void)?) {
        weak var shown: (any GitShownDialog)?
        let dismiss = closing({ shown }, for: project)
        let close = {
            dismiss()
            onEnd?()
        }
        let dialog = GitDialog.pushRejected(
            store,
            onUpdate: { [weak self, weak project] andPush in
                Task {
                    guard let self, let project else { return }
                    guard let report = await self.actions.update(rejected: store, andPush: andPush) else { return }
                    close()
                    self.tell(report, for: project)
                    await self.log.reload()
                }
            },
            onCancel: close
        )
        // It stands in for Push, shown while git work may run: the project's other Git dialogs and actions wait
        // for it.
        shown = window?.show(dialog, for: project)
        guard shown == nil else { return }
        window?.dismissed(project)
        onEnd?()
    }

    /// Push… ⇧⌘K of a folder of several: the Push window of each project with commits to push, one after
    /// another; Cancel in one goes on to the next.
    package func pushAllProjects(_ root: ProjectStore) {
        let queue = PushQueue(root.rootRepositories.map(\.store))
        guard !queue.isEmpty else {
            let message = NoticeMessage(.done, title: "Nothing to push", detail: "No project is ahead of its upstream")
            post(.message(message), for: root)
            return
        }
        pushInTurn(queue)
    }

    /// Opens Push of the next project of `queue`, and of the one after once it closes; stops when one does not open.
    private func pushInTurn(_ queue: PushQueue) {
        var rest = queue
        guard let next = rest.next() else { return }
        let later = rest
        Task { [weak self] in
            await self?.showPush(next) { [weak self] in self?.pushInTurn(later) }
        }
    }
}
