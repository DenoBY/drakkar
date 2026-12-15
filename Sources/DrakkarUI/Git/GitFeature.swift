import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// The Git screens: Commit, the branch menu's actions and the Git log panel, whose commits open in Review and whose
/// commits' files open in tabs of their own.
///
/// The composition root creates one and installs it into the window hooks; each project gets
/// its own log model, made when first needed.
@MainActor
package final class GitFeature {
    private let services: GitScreenServices
    /// How long a dialog waits for what it reads before it opens still reading.
    private let dialogGrace: Duration
    private var projects: [ObjectIdentifier: ProjectGit] = [:]
    /// What runs after a commit or pushes a workspace; set by ``install(in:)``.
    weak var hooks: WindowHooks?

    /// Creates the feature on the services the stores need beyond the project's `GitClient`.
    ///
    /// - Parameters:
    ///   - services: What the stores need beyond the project's `GitClient`.
    ///   - dialogGrace: How long a dialog that reads what it shows waits for it before it opens still reading.
    package init(services: GitScreenServices, dialogGrace: Duration = DialogOpening.grace) {
        self.services = services
        self.dialogGrace = dialogGrace
    }

    /// Fills the Git hooks of the project window.
    package func install(in hooks: WindowHooks) {
        self.hooks = hooks
        hooks.commit = { [weak self] project, request in
            Task { await self?.showCommit(project, request: request) }
        }
        hooks.push = { [weak self] project in
            Task { await self?.showPush(project) }
        }
        hooks.updateProject = { [weak self] project in
            Task { await self?.showUpdate(project) }
        }
        hooks.newBranch = { [weak self] project in
            Task { await self?.showNewBranch(project) }
        }
        hooks.checkoutRevision = { [weak self] project in
            Task { await self?.showCheckout(project) }
        }
        hooks.updateAllProjects = { [weak self] project in
            Task { await self?.updateAllProjects(project) }
        }
        hooks.pushAllProjects = { [weak self] project in
            self?.pushAllProjects(project)
        }
        hooks.newBranchInAllProjects = { [weak self] project in
            Task { await self?.showNewBranchInAllProjects(project) }
        }
        hooks.branchActions = { [weak self] project, ref in
            self?.branchActions(project, ref: ref) ?? PopupMenu([], width: Metrics.rowMenuWidth)
        }
        hooks.gitLogPanel = { [weak self] project in
            guard let self else { return NSView() }
            let state = self.state(of: project)
            let panel = GitLogPanel(store: state.log, project: project, feature: self)
            state.logPanel = panel
            return panel
        }
        hooks.showGitLog = { [weak self] project, focus in
            self?.showLog(project, focus: focus)
        }
        hooks.tabContent[CommitFileTab.kind] = { [weak self] project, tab in
            guard case .custom(let content) = tab.content, let file = CommitFileTab(content) else {
                return NSView()
            }
            return CommitDiffTabView(file, tab: tab, project: project) { [weak self, weak project] commit, file in
                guard let project else { return }
                self?.openInReview(project, commit: commit, path: file.path, parent: file.parent)
            }
        }
        hooks.undoBranchDeletion = { [weak self] project, undo, notice in
            self?.undoBranchDeletion(undo, in: project, notice: notice)
        }
        hooks.retryBranchRename = { [weak self] project, retry in
            await self?.retryBranchRename(retry, in: project) ?? false
        }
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

    /// The Git models of the window of `project`: a repository of a folder of several shares its folder's,
    /// so one Git dialog at a time opens in that window and its Git log reads again.
    func state(of project: ProjectStore) -> ProjectGit {
        let project = host(of: project)
        projects = projects.filter { $0.value.project != nil }
        if let known = projects[ObjectIdentifier(project)] { return known }
        let made = ProjectGit(project: project, services: services(for: project))
        projects[ObjectIdentifier(project)] = made
        return made
    }

    /// What the Git windows of `project` call: its server's, for a place on a server.
    func services(for project: ProjectStore) -> GitScreenServices {
        project.placeScreens?.git ?? services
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

    /// Shows a dialog unless another Git dialog of the project is open; returns false when one is.
    func present(_ dialog: DialogView, for project: ProjectStore, focus: NSView? = nil) -> Bool {
        let state = state(of: project)
        guard let window = window(for: project), !state.isBusy else { return false }
        state.presented = dialog
        focusDialog(dialog, focus: focus, in: window)
        return true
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

    func dismissed(_ project: ProjectStore) {
        state(of: project).presented = nil
    }

    // MARK: - Notices

    /// Shows the outcome of a git action at the bottom right of the project's window; one that kept your
    /// changes in a stash is a yellow warning with Copy for the stash.
    func report(_ report: GitActionReport, for project: ProjectStore) {
        post(.gitAction(report), category: .gitReview, for: project)
    }

    /// Posts a notice of `project` to the stack of the window that shows it.
    ///
    /// - Returns: The stack and the notice; `nil` when no window shows the project.
    @discardableResult
    func post(
        _ content: NoticeContent,
        category: NoticeCategory?,
        for project: ProjectStore,
        lifetime: NoticeLifetime? = nil
    ) -> (stack: NoticeStack, id: UUID)? {
        guard let stack = NoticeStack.of(noticeWindow(for: project)) else { return nil }
        let id = stack.post(content, category: category, from: host(of: project).noticeSource, lifetime: lifetime)
        return (stack, id)
    }

    /// Undo on the notice of deleted branches: brings the local ones back and closes the notice.
    ///
    /// What git refused gets a notice of its own. An Undo while another deletion runs is ignored, and the
    /// notice stays.
    private func undoBranchDeletion(_ undo: BranchDeletionUndo, in project: ProjectStore, notice: UUID) {
        let log = state(of: project).log
        Task { [weak self] in
            guard let restored = await log.undoDeletion(undo) else { return }
            guard let self, let stack = NoticeStack.of(self.noticeWindow(for: project)) else { return }
            stack.store.noticeCenter.acted(on: notice, undone: true)
            guard !restored.failureLines.isEmpty else { return }
            stack.post(.branchesRestored(restored), category: nil, from: self.host(of: project).noticeSource)
        }
    }

    /// Opens `commit` in the Review of the copy in front, at `path` when given, and keeps the Git log open.
    ///
    /// `path` is in the commit's repository; a merge commit shows against `parent`, its first when `nil`.
    package func openInReview(_ project: ProjectStore, commit: Commit, path: String? = nil, parent: String? = nil) {
        hooks?.reviewCommit?(host(of: project), commit, path, parent)
    }

    /// Opens a file of a commit of the Git log: in a tab of its own, or in Review of the commit while the window shows
    /// Review.
    ///
    /// - Parameters:
    ///   - project: The project of the Git log.
    ///   - commit: The commit.
    ///   - path: The file's path in the commit's repository.
    ///   - parent: The parent of a merge commit to show it against; `nil` for its first parent.
    package func openFile(_ project: ProjectStore, commit: Commit, path: String, parent: String? = nil) {
        let window = host(of: project)
        if window.mode == .review {
            openInReview(project, commit: commit, path: path, parent: parent)
            return
        }
        window.openCommitFile(CommitFileTab(commit: commit, path: path, parent: parent))
    }

    /// The Git log of a project, for the harness and the panel.
    package func log(of project: ProjectStore) -> GitLogStore {
        state(of: project).log
    }

    /// Opens the Git log panel and reads it again; a branch replaces the filters with that branch alone, a
    /// commit is selected, read back to and shown through any filter.
    func showLog(_ project: ProjectStore, focus: GitLogFocus? = nil) {
        let window = host(of: project)
        if !window.isGitLogOpen { window.toggleGitLog() }
        focusCommits(of: project)
        let log = state(of: project).log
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

    // MARK: - Commit

    /// Opens the Commit window; resolves to its model once it is shown, `nil` when it is not.
    ///
    /// A copy with nothing to commit gets the notice Nothing to commit instead of the window.
    @discardableResult
    package func showCommit(_ project: ProjectStore, request: CommitRequest) async -> CommitStore? {
        guard project.repository.hasRepositories, !state(of: project).isBusy else {
            request.completion(false)
            return nil
        }
        let store = CommitStore(
            project: project,
            copy: request.copy,
            services: services(for: project),
            allFiles: request.allFiles,
            message: request.message
        )
        // Opened once read, so it never shows empty lists that fill a moment later.
        await store.load()
        state(of: project).commit = store
        guard !store.hasNothingToCommit else {
            request.completion(false)
            let message = NoticeMessage(.done, title: "Nothing to commit", detail: "No changes on \(store.branch)")
            post(.message(message), category: nil, for: project)
            return nil
        }
        let made = CommitDialog.make(store: store) { [weak self, weak project] committed, push in
            guard let self, let project else { return }
            self.dismissed(project)
            request.completion(committed)
            guard committed else { return }
            // The window may have switched copies since it opened.
            let copy = store.copy
            Task { await self.state(of: project).log.reload() }
            self.hooks?.committed?(self.host(of: project), copy)
            self.showCommits(store.projectCommits, for: project)
            guard push else { return }
            if copy.isMain || store.upstream != nil {
                Task { await self.showPush(project, copy: copy, force: store.isAmending && store.lastCommitIsPushed) }
            } else {
                // A workspace's first push goes out under its readable name, as its row's Push branch does.
                self.hooks?.pushWorkspace?(project, copy)
            }
        }
        guard present(made.dialog, for: project, focus: made.focus) else {
            request.completion(false)
            return nil
        }
        return store
    }

    /// Tells what a commit across the projects of a folder of several made, a line per project:
    /// `api · 3 files · 4f2a91c`.
    private func showCommits(_ commits: [ProjectCommit], for project: ProjectStore) {
        guard !commits.isEmpty else { return }
        let lines = commits.map { commit in
            ([commit.project, GitText.count(commit.files, "file")] + (commit.hash.map { [GitText.short($0)] } ?? []))
                .joined(separator: " · ")
        }
        let message = NoticeMessage(
            .done,
            title: "Committed in \(GitText.count(commits.count, "project"))",
            detail: lines.joined(separator: "\n")
        )
        post(.message(message), category: .gitReview, for: project)
    }

    // MARK: - Branch actions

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
        let state = state(of: project)
        guard project.repository.isGit, !state.isBusy else { return nil }
        let store = PushStore(
            project: project,
            copy: copy,
            details: services(for: project).details,
            force: force,
            updateMode: state.updateMode
        )
        // Made once the commits are read: shown before, it would grow as they came in.
        await DialogOpening.wait(for: Task { await store.load() }, upTo: dialogGrace)
        weak var shown: DialogView?
        // The push as the corner of the status bar shows it once the window closes before its end.
        var pushing: ActivityHandle?
        var closed = false
        // Esc while the push runs closes the window, and the push closes it again when it ends: `onEnd` runs once.
        let close = { [weak self, weak project] in
            guard !closed else { return }
            closed = true
            store.stopReadingSpans()
            shown?.close()
            if let project { self?.dismissed(project) }
            pushing?.update { $0.isShownElsewhere = false }
            onEnd?()
        }
        let (dialog, focus) = PushDialogs.push(
            store: store,
            onPush: { [weak self, weak project] in
                Task {
                    guard let self, let project, store.canPush, !state.isPushing else { return }
                    // Another Push of the project must wait for this one, its window closed or not.
                    state.isPushing = true
                    let activity = Self.begin(
                        "Pushing \(store.branch ?? "HEAD")",
                        of: project,
                        detail: store.target.map { "to \($0)" } ?? "",
                        isShownElsewhere: true
                    )
                    pushing = activity
                    let report = await store.push()
                    // Off before `close()`: its `onEnd` opens the next project's Push, which a running push refuses.
                    state.isPushing = false
                    activity?.end()
                    pushing = nil
                    if let report {
                        close()
                        self.report(report, for: project)
                        await self.state(of: project).log.reload()
                    } else if store.phase == .rejected {
                        // The same window turns into Push rejected; closed with Esc, it already ran `onEnd`.
                        shown?.close()
                        self.showRejected(store, project: project, onEnd: closed ? nil : onEnd)
                    }
                }
            },
            onCancel: close
        )
        shown = dialog
        guard present(dialog, for: project, focus: focus) else { return nil }
        return store
    }

    private func showRejected(_ store: PushStore, project: ProjectStore, onEnd: (() -> Void)?) {
        weak var shown: DialogView?
        let close = { [weak self, weak project] in
            shown?.close()
            if let project { self?.dismissed(project) }
            onEnd?()
        }
        let dialog = PushDialogs.rejected(
            store: store,
            onUpdate: { [weak self, weak project] andPush in
                Task {
                    guard let self, let project else { return }
                    let state = self.state(of: project)
                    // Cancel closes the window while git pulls: other Git actions wait for the update all the same.
                    state.isUpdating = true
                    let report = await store.update(andPush: andPush)
                    state.isUpdating = false
                    guard let report else { return }
                    state.updateMode = store.updateMode
                    close()
                    self.report(report, for: project)
                    await state.log.reload()
                }
            },
            onCancel: close
        )
        shown = dialog
        guard let window = window(for: project) else {
            dismissed(project)
            onEnd?()
            return
        }
        // It stands in for Push: the project's other Git dialogs and actions wait for it.
        state(of: project).presented = dialog
        focusDialog(dialog, focus: nil, in: window)
    }

    /// Update project ⌥⌘T: fetches, then moves a branch with no commits of its own to its upstream at once, or opens
    /// the window to choose Merge or Rebase when both sides have commits, a commit of its own came before the
    /// fast-forward, or to say why Update cannot run.
    ///
    /// The fetch, and the update with no window, run in the corner of the status bar and end in a notice. Update in
    /// the window closes it at once, and the update runs the same way. While one runs ⌥⌘T does nothing.
    /// - Returns: The window's model once it is shown, `nil` when the update ran without it or nothing was shown.
    @discardableResult
    package func showUpdate(_ project: ProjectStore) async -> UpdateStore? {
        let state = state(of: project)
        guard project.repository.isGit, !state.isBusy else { return nil }
        let store = UpdateStore(project: project, details: services(for: project).details, mode: state.updateMode)
        // Set before the fetch: ⌥⌘T pressed meanwhile must not start another.
        state.isUpdating = true
        let activity = Self.begin("Updating \(project.mainName)", of: project, detail: "fetching")
        switch await store.start() {
        case .failed:
            activity?.end()
            await finishUpdate(project, of: store, report: nil)
            return nil
        case .fastForward:
            activity?.update { $0.detail = store.upstream.map { "fast-forwarding to \($0)" } ?? "" }
            let outcome = await store.fastForward()
            activity?.end()
            switch outcome {
            case .updated(let report):
                await finishUpdate(project, of: store, report: report)
                return nil
            case .failed:
                await finishUpdate(project, of: store, report: nil)
                return nil
            case .diverged:
                // Commits of the branch's own came meanwhile: Merge or Rebase is the user's to choose.
                state.isUpdating = false
            }
        case .diverged, .cannotUpdate:
            activity?.end()
            state.isUpdating = false
        }
        weak var shown: DialogView?
        let close = { [weak self, weak project] in
            shown?.close()
            if let project { self?.dismissed(project) }
        }
        let dialog = UpdateDialog.make(
            store: store,
            onUpdate: { [weak self, weak project] in
                guard let self, let project, store.canUpdate, !state.isUpdating else { return }
                state.updateMode = store.mode
                // Set before the window closes: ⌥⌘T pressed before the update starts must not open another.
                state.isUpdating = true
                close()
                Task { await self.update(project, with: store) }
            },
            onCancel: close
        )
        shown = dialog
        guard present(dialog, for: project) else { return nil }
        return store
    }

    /// Runs the update of a closed Update project in the corner of the status bar, then tells its outcome; the caller
    /// set `isUpdating`, and this clears it.
    private func update(_ project: ProjectStore, with store: UpdateStore) async {
        let activity = Self.begin(
            "Updating \(store.branch ?? "HEAD")",
            of: project,
            detail: store.upstream.map { store.mode == .merge ? "merging \($0)" : "rebasing onto \($0)" } ?? ""
        )
        let report = await store.update()
        activity?.end()
        await finishUpdate(project, of: store, report: report)
    }

    /// Tells the outcome of an update, `report` or the failure ``UpdateStore/error`` says, and clears `isUpdating`.
    private func finishUpdate(_ project: ProjectStore, of store: UpdateStore, report: GitActionReport?) async {
        let state = state(of: project)
        state.isUpdating = false
        let outcome: NoticeContent =
            if let report {
                .gitAction(report)
            } else {
                .message(
                    NoticeMessage(
                        .error,
                        title: "Update failed",
                        // A long refusal of git stands whole in red lines; its first line would repeat it.
                        detail: store.errorOutput.isEmpty ? store.error : nil,
                        alert: store.errorOutput.isEmpty ? nil : store.errorOutput.joined(separator: "\n")
                    )
                )
            }
        post(outcome, category: .gitReview, for: project)
        await state.log.reload()
    }

    /// Shows git's work for `project` in the corner of the status bar while it runs.
    ///
    /// - Parameters:
    ///   - title: `Pushing main`.
    ///   - project: The project the work is on.
    ///   - detail: The activity's detail line.
    ///   - isShownElsewhere: True while a window of its own shows it, such as Push.
    /// - Returns: The activity; `nil` once the project is closed.
    static func begin(
        _ title: String,
        of project: ProjectStore,
        detail: String,
        isShownElsewhere: Bool = false
    ) -> ActivityHandle? {
        guard let app = project.app else { return nil }
        return app.activities.begin(
            title,
            on: app.activityMachine(of: project),
            place: project.project.name,
            detail: detail,
            by: .user,
            afterQuit: .startsOver,
            isShownElsewhere: isShownElsewhere
        )
    }

    /// Opens New branch…, starting from `base` when given.
    @discardableResult
    package func showNewBranch(_ project: ProjectStore, base: String? = nil) async -> NewBranchStore? {
        guard project.repository.isGit, !state(of: project).isBusy else { return nil }
        return await presentNewBranch(NewBranchStore(project: project, base: base))
    }

    /// Opens New branch in all projects… of a folder of several repositories.
    @discardableResult
    package func showNewBranchInAllProjects(_ root: ProjectStore) async -> NewBranchStore? {
        guard root.repository.isMultiRepo, !state(of: root).isBusy else { return nil }
        return await presentNewBranch(NewBranchStore(allProjectsOf: root))
    }

    /// Loads New branch and shows it over the window of the store's project.
    private func presentNewBranch(_ store: NewBranchStore) async -> NewBranchStore? {
        guard let project = store.project else { return nil }
        await store.load()
        weak var shown: DialogView?
        let close = { [weak self, weak project] in
            shown?.close()
            if let project { self?.dismissed(project) }
        }
        let (dialog, focus) = NewBranchDialog.make(
            store: store,
            onCreate: { [weak self, weak project] in
                Task {
                    guard let self, let project, let report = await store.create() else { return }
                    close()
                    self.report(report, for: project)
                    await self.state(of: project).log.reload()
                }
            },
            onCancel: close
        )
        shown = dialog
        guard present(dialog, for: project, focus: focus) else { return nil }
        return store
    }

    /// Opens Checkout tag or revision….
    ///
    /// - Parameter project: The project whose main checkout changes.
    /// - Returns: The window's model once it is shown and loading, `nil` when it was not shown.
    @discardableResult
    package func showCheckout(_ project: ProjectStore) async -> CheckoutStore? {
        guard project.repository.isGit, !state(of: project).isBusy else { return nil }
        let store = CheckoutStore(project: project, details: services(for: project).details)
        weak var shown: DialogView?
        let close = { [weak self, weak project] in
            shown?.close()
            if let project { self?.dismissed(project) }
        }
        let (dialog, focus) = CheckoutDialog.make(
            store: store,
            onCheckout: { [weak self, weak project] in
                Task {
                    guard let self, let project, let report = await store.checkout() else { return }
                    close()
                    self.report(report, for: project)
                    await self.state(of: project).log.reload()
                }
            },
            onCancel: close
        )
        shown = dialog
        guard present(dialog, for: project, focus: focus) else { return nil }
        Task { await store.load() }
        return store
    }

    // MARK: - All projects of a folder of several

    /// Update all projects ⌥⌘T: Update project in each repository, in the corner of the status bar while it runs, then
    /// a notice with a line per project.
    ///
    /// Branches with no commits of their own fast-forward at once; those with commits on both sides wait for one
    /// Update window that asks Merge or Rebase for all of them.
    package func updateAllProjects(_ root: ProjectStore) async {
        let git = state(of: root)
        guard root.repository.isMultiRepo, !git.isBusy else { return }
        git.isUpdatingAll = true
        let repositories = root.rootRepositories
        let activity = Self.begin(
            "Updating \(GitText.count(repositories.count, "project"))",
            of: root,
            detail: repositories.map(\.project.name).joined(separator: ", ")
        )
        let report = await ProjectsUpdate.run(repositories, details: services(for: root).details) { [weak self] in
            await self?.chooseMode(forDiverged: $0, of: root)
        }
        // Off before the notice: an action picked as soon as it shows would be refused while the log reloads.
        git.isUpdatingAll = false
        activity?.end()
        post(.projectsReport(report), category: .gitReview, for: root)
        await git.log.reload()
    }

    /// Asks in the Update window how to update the projects of `root` whose branch has diverged.
    ///
    /// - Returns: Merge or Rebase, kept as the last Update choice; `nil` on Cancel or with no window.
    private func chooseMode(forDiverged projects: [String], of root: ProjectStore) async -> UpdateMode? {
        let git = state(of: root)
        guard let window = window(for: root) else { return nil }
        let question = DivergedUpdate(projects: projects, mode: git.updateMode)
        let mode: UpdateMode? = await withCheckedContinuation { continuation in
            // Weak: the dialog holds the answer through its buttons.
            weak var shown: DialogView?
            let answer = DivergedAnswer(continuation, closingWith: window) { [weak self, weak root] in
                shown?.close()
                if let root { self?.dismissed(root) }
            }
            let dialog = UpdateDialog.make(
                question: question,
                onUpdate: { answer.give(question.mode) },
                onCancel: { answer.give(nil) }
            )
            shown = dialog
            // Shown while Update all projects runs, which ``present(_:for:focus:)`` refuses as busy.
            git.presented = dialog
            focusDialog(dialog, focus: nil, in: window)
        }
        if let mode { git.updateMode = mode }
        return mode
    }

    /// Push… ⇧⌘K of a folder of several: the Push window of each project with commits to push, one after
    /// another; Cancel in one goes on to the next.
    func pushAllProjects(_ root: ProjectStore) {
        let stores = root.rootRepositories.map(\.store).filter { $0.ahead > 0 }
        guard !stores.isEmpty else {
            let message = NoticeMessage(.done, title: "Nothing to push", detail: "No project is ahead of its upstream")
            post(.message(message), category: .gitReview, for: root)
            return
        }
        pushInTurn(stores[...])
    }

    /// Opens Push of the first of `stores`, and of the next once it closes; stops when one does not open.
    private func pushInTurn(_ stores: ArraySlice<ProjectStore>) {
        guard let first = stores.first else { return }
        let rest = stores.dropFirst()
        Task { [weak self] in
            await self?.showPush(first) { [weak self] in self?.pushInTurn(rest) }
        }
    }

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
            Task { await self.checkOut(ref, in: project) }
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
            delete = Self.deleteItem(log.deletionPlan(for: [key]), picked: 1) { [weak self] plan in
                self?.deleteBranches(plan, in: log)
            }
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
    ///   - log: The Git log panel's store, which deletes the branches.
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
        let delete = Self.deleteItem(log.deletionPlan(for: keys), picked: keys.count) { [weak self] plan in
            self?.deleteBranches(plan, in: log)
        }
        return [.item(delete)]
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
            self?.hooks?.reviewAgainst?(project, ref.name)
        }
        if shown != title(ref.name) { item.hint = title(ref.name) }
        return item
    }

    /// Show in Git log: filters the Git log by the branch of this repository and opens it.
    private func showInLog(_ project: ProjectStore, ref: BranchRef) -> MenuItem {
        MenuItem("Show in Git log", icon: .commit) { [weak self, weak project] in
            guard let self, let project else { return }
            let log = self.state(of: project).log
            var filters = log.filters
            // In a folder of several, the branch of this project, not of each one that has it.
            filters.branches = [LogBranch(ref: ref.name, project: project.repositoryName)]
            log.filters = filters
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
        let log = state(of: project).log
        // The log keys a folder of several's branches by project, a single repository's by none.
        let key = BranchKey(project: log.isMultiRepo ? project.repositoryName : nil, ref: ref.fullName)
        let plan = log.deletionPlan(for: [key])
        guard plan.going.isEmpty, plan.kept.isEmpty else {
            return Self.deleteItem(plan, picked: 1) { [weak self] plan in self?.deleteBranches(plan, in: log) }
        }
        Task { await log.reload() }
        let kept: BranchKeptReason? = ref.isCurrent ? .current : holder.map { .checkedOut(in: $0) }
        var item = MenuItem(kept == nil ? "Delete…" : "Delete", icon: .trash) { [weak self, weak project] in
            Task {
                guard let self, let project else { return }
                await log.reload()
                let key = BranchKey(project: log.isMultiRepo ? project.repositoryName : nil, ref: ref.fullName)
                self.deleteBranches(log.deletionPlan(for: [key]), in: log, asking: true)
            }
        }
        item.isDestructive = true
        item.isEnabled = kept == nil
        item.note = kept?.text
        return item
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
        let title = picked == 1 ? "Delete" : "Delete \(goes) \(goes == 1 ? "branch" : "branches")"
        var item = MenuItem(title + (!plan.going.isEmpty && plan.asks ? "…" : ""), icon: .trash) { delete(plan) }
        item.isDestructive = true
        item.isEnabled = !plan.going.isEmpty
        item.note = plan.note
        return item
    }

    /// Checks out `ref` in the main checkout, then shows the notice and reads the Git log again.
    ///
    /// As in the Checkout window, a refusal shows its reason in a red notice. A second Checkout while one
    /// runs, or one while a Git dialog is open or an update runs, is ignored: two at once would race for git's
    /// index lock.
    private func checkOut(_ ref: BranchRef, in project: ProjectStore) async {
        let git = state(of: project)
        guard !git.isBusy else { return }
        git.isCheckingOut = true
        let report: GitActionReport
        do {
            report = try await CheckoutStore.checkout(ref, in: project, details: services(for: project).details)
        } catch {
            git.isCheckingOut = false
            let message = NoticeMessage(.error, title: "Checkout failed", detail: ErrorText.of(error))
            post(.message(message), category: .gitReview, for: project)
            return
        }
        // Off before the notice: an action picked as soon as it shows would be refused while the log reloads.
        git.isCheckingOut = false
        self.report(report, for: project)
        await git.log.reload()
    }

    /// Add to favourites or Remove from favourites, the star from the keyboard and the right click.
    static func favouriteItem(_ project: ProjectStore, ref: BranchRef) -> MenuItem {
        let title = project.isFavourite(ref) ? "Remove from favourites" : "Add to favourites"
        return MenuItem(title, icon: .star) { [weak project] in project?.toggleFavourite(ref) }
    }
}

/// The Git models of one project.
@MainActor
final class ProjectGit {
    weak var project: ProjectStore?
    let log: GitLogStore
    /// The last Update project choice, offered again.
    var updateMode = UpdateMode.merge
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
    /// True while a Checkout from a branch row's `›` menu runs.
    var isCheckingOut = false
    /// True while Update all projects runs.
    var isUpdatingAll = false
    /// True while an update runs: Update project's with its window closed, or Push rejected's.
    var isUpdating = false
    /// True while a push runs, its window closed or not.
    var isPushing = false
    /// True while Merge or Rebase of a branch's menu runs.
    var isIntegrating = false
    /// The model of the Commit window last opened: its running commit keeps it after the window goes.
    weak var commit: CommitStore?
    /// True while a commit, or a conflict's resolution in the Commit window, runs: its window closed or not.
    var isCommitting: Bool { commit?.phase == .committing }
    /// True while a Git dialog is open, an update, a push, a commit, a checkout, a merge or a rebase runs: another
    /// Git action would race it for the branch and git's index lock.
    var isBusy: Bool {
        isPresenting || isUpdating || isUpdatingAll || isPushing || isCommitting || isCheckingOut || isIntegrating
    }

    init(project: ProjectStore, services: GitScreenServices) {
        self.project = project
        log = GitLogStore(project: project, services: services)
    }
}

/// The one answer to the Update window of Update all projects: its buttons', or none once its window closes, since a
/// window's close leaves its dialogs without their Cancel and the projects' update would wait forever.
final class DivergedAnswer {
    private var continuation: CheckedContinuation<UpdateMode?, Never>?
    private var windowClose: (any NSObjectProtocol)?
    private let onAnswer: () -> Void

    init(
        _ continuation: CheckedContinuation<UpdateMode?, Never>,
        closingWith window: NSWindow,
        onAnswer: @escaping () -> Void
    ) {
        self.continuation = continuation
        self.onAnswer = onAnswer
        windowClose = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.give(nil) }
        }
    }

    func give(_ mode: UpdateMode?) {
        guard let continuation else { return }
        self.continuation = nil
        if let windowClose { NotificationCenter.default.removeObserver(windowClose) }
        onAnswer()
        continuation.resume(returning: mode)
    }
}
