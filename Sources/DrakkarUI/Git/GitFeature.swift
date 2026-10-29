import AppKit
import DrakkarCore
import DrakkarState

/// The Git screens: Commit, the branch menu's actions, the Git log panel and the commit diff tab.
///
/// The composition root creates one and installs it into the window hooks; each project gets
/// its own log and diff models, made when first needed.
@MainActor
package final class GitFeature {
    private let services: GitScreenServices
    private var projects: [ObjectIdentifier: ProjectGit] = [:]
    /// What runs after a commit or pushes a workspace; set by ``install(in:)``.
    private weak var hooks: WindowHooks?

    /// Creates the feature on the services the stores need beyond the project's `GitClient`.
    package init(services: GitScreenServices) {
        self.services = services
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
            return GitLogPanel(store: state.log, diff: state.diff, project: project, feature: self)
        }
        hooks.showGitLog = { [weak self] project, branch in
            self?.showLog(project, branch: branch)
        }
        hooks.tabIcons[CommitDiffStore.tabKind] = .commit
        hooks.tabContent[CommitDiffStore.tabKind] = { [weak self] project, _ in
            guard let self else { return NSView() }
            return CommitDiffTab(store: self.state(of: project).diff)
        }
    }

    // MARK: - Per project

    /// The project whose window shows the git windows of `project`: its folder of several for a repository
    /// of one, else itself.
    private func host(of project: ProjectStore) -> ProjectStore {
        project.owner ?? project
    }

    /// The Git models of the window of `project`: a repository of a folder of several shares its folder's,
    /// so one Git dialog at a time opens in that window and its Git log reads again.
    private func state(of project: ProjectStore) -> ProjectGit {
        let project = host(of: project)
        projects = projects.filter { $0.value.project != nil }
        if let known = projects[ObjectIdentifier(project)] { return known }
        let made = ProjectGit(project: project, services: services)
        projects[ObjectIdentifier(project)] = made
        return made
    }

    /// The window that shows `project`, the key one first.
    private func window(for project: ProjectStore) -> NSWindow? {
        let project = host(of: project)
        return candidateWindows.first { ($0.windowController as? ProjectWindowController)?.project === project }
    }

    /// The window for the notice of `project`: the one that shows it, else one that has it among its projects,
    /// as after a switch to another project while a push ran.
    func noticeWindow(for project: ProjectStore) -> NSWindow? {
        let project = host(of: project)
        return window(for: project)
            ?? candidateWindows.first { window in
                let projects = (window.windowController as? ProjectWindowController)?.model.projects ?? []
                return projects.contains { $0 === project }
            }
    }

    private var candidateWindows: [NSWindow] {
        [NSApp.keyWindow].compactMap(\.self) + NSApp.windows
    }

    /// Shows a dialog unless another Git dialog of the project is open; returns false when one is.
    func present(_ dialog: DialogView, for project: ProjectStore, focus: NSView? = nil) -> Bool {
        let state = state(of: project)
        guard let window = window(for: project), !state.isPresenting else { return false }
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

    /// Shows the outcome of a git action at the bottom right of the project's window.
    func report(_ report: GitActionReport, for project: ProjectStore) {
        guard let window = noticeWindow(for: project) else { return }
        if let stash = report.keptStash {
            showKeptStash(stash, report: report, for: project, in: window)
            return
        }
        let notice = NoticeView(
            dot: .done,
            title: report.title,
            detail: report.detail,
            actionTitle: report.showsCommits ? "View commits" : nil
        ) { [weak self, weak project] in
            guard let self, let project else { return }
            self.showLog(project)
        }
        notice.show(in: window)
    }

    /// "Updated main · your changes stay in stash 3f2a9c1": the update went through, so no error, but the
    /// yellow notice stays until closed.
    private func showKeptStash(
        _ stash: String,
        report: GitActionReport,
        for project: ProjectStore,
        in window: NSWindow
    ) {
        let copy = NoticeLink("Copy \(GitText.short(stash))") { [weak window] in
            CopyNotice.copy(stash, as: .hash, in: window)
        }
        let viewCommits = NoticeLink("View commits") { [weak self, weak project] in
            guard let self, let project else { return }
            self.showLog(project)
        }
        let notice = NoticeView(dot: .waiting, title: report.title, detail: report.detail, links: [copy, viewCommits])
        notice.show(in: window, lifetime: GitMetrics.stashNoticeLifetime)
    }

    /// Shows what `commit` did to `path` in the project's commit diff tab, opening it when needed.
    package func openDiff(_ project: ProjectStore, commit: Commit, path: String) {
        let title = CommitDiffStore.title(path: path, hash: commit.hash)
        let tab = project.openCustomTab(
            CustomTabContent(kind: CommitDiffStore.tabKind, key: CommitDiffStore.tabKind, title: title, glyph: "⊶")
        )
        // One tab serves every commit diff; its title follows the file shown.
        if project.title(of: tab) != title { project.rename(tab, to: title) }
        let diff = state(of: project).diff
        Task { await diff.open(commit, path: path) }
    }

    /// The Git log of a project, for the harness and the panel.
    package func log(of project: ProjectStore) -> GitLogStore {
        state(of: project).log
    }

    /// Opens the Git log panel and reads it again; a branch replaces the filters with that branch alone.
    func showLog(_ project: ProjectStore, branch: String? = nil) {
        let window = host(of: project)
        if !window.isGitLogOpen { window.toggleGitLog() }
        let log = state(of: project).log
        if let branch {
            var filters = LogFilters()
            filters.branch = branch
            var gitSide = log.filters
            gitSide.text = ""
            log.filters = filters
            // Filters git applies read the log again by themselves; a cleared search text does not.
            if gitSide != filters { return }
        }
        Task { await log.reload() }
    }

    // MARK: - Commit

    /// Opens the Commit window; resolves to its model once it is shown, `nil` when it is not.
    @discardableResult
    package func showCommit(_ project: ProjectStore, request: CommitRequest) async -> CommitStore? {
        guard project.repository.hasRepositories, !state(of: project).isPresenting else {
            request.completion(false)
            return nil
        }
        let store = CommitStore(
            project: project,
            copy: request.copy,
            services: services,
            allFiles: request.allFiles,
            message: request.message
        )
        await store.load()
        let open: (String) -> Void = { [weak self, weak project] path in
            guard let self, let project else { return }
            // The file opens with its conflict markers; the window has closed, so Files is in view.
            self.hooks?.openFileInEditor?(self.host(of: project), store.copy.path.appending(path: path), nil)
        }
        let made = CommitDialog.make(store: store, onResolve: open) { [weak self, weak project] committed, push in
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
        guard !commits.isEmpty, let window = noticeWindow(for: project) else { return }
        let lines = commits.map { commit in
            ([commit.project, GitText.count(commit.files, "file")] + (commit.hash.map { [GitText.short($0)] } ?? []))
                .joined(separator: " · ")
        }
        NoticeView(
            mark: .dot(.done),
            title: "Committed in \(GitText.count(commits.count, "project"))",
            detail: lines.joined(separator: "\n"),
            links: [],
            detailLines: lines.count
        )
        .show(in: window)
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
        guard project.repository.isGit, !state.isPresenting else { return nil }
        let store = PushStore(
            project: project,
            copy: copy,
            details: services.details,
            force: force,
            updateMode: state.updateMode
        )
        // Made once the commits are read: shown before, it would grow as they came in.
        await DialogOpening.wait(for: Task { await store.load() })
        weak var shown: DialogView?
        let close = { [weak self, weak project] in
            store.stopReadingSpans()
            shown?.close()
            if let project { self?.dismissed(project) }
            onEnd?()
        }
        let (dialog, focus) = PushDialogs.push(
            store: store,
            onPush: { [weak self, weak project] in
                Task {
                    guard let self, let project else { return }
                    if let report = await store.push() {
                        close()
                        self.report(report, for: project)
                        await self.state(of: project).log.reload()
                    } else if store.phase == .rejected {
                        // The same window turns into Push rejected.
                        shown?.close()
                        self.showRejected(store, project: project, onEnd: onEnd)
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
                    guard let self, let project, let report = await store.update(andPush: andPush) else { return }
                    self.state(of: project).updateMode = store.updateMode
                    close()
                    self.report(report, for: project)
                    await self.state(of: project).log.reload()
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
        focusDialog(dialog, focus: nil, in: window)
    }

    /// Opens Update project; resolves to its model once it is shown, fetched or still fetching.
    @discardableResult
    package func showUpdate(_ project: ProjectStore) async -> UpdateStore? {
        let state = state(of: project)
        guard project.repository.isGit, !state.isPresenting else { return nil }
        let store = UpdateStore(project: project, details: services.details, mode: state.updateMode)
        // Made once a quick fetch is done: shown before, it would grow by the note on uncommitted changes.
        await DialogOpening.wait(for: Task { await store.load() })
        weak var shown: DialogView?
        let close = { [weak self, weak project] in
            shown?.close()
            if let project { self?.dismissed(project) }
        }
        let dialog = UpdateDialog.make(
            store: store,
            onUpdate: { [weak self, weak project] in
                Task {
                    guard let self, let project, let report = await store.update() else { return }
                    self.state(of: project).updateMode = store.mode
                    close()
                    self.report(report, for: project)
                    await self.state(of: project).log.reload()
                }
            },
            onCancel: close
        )
        shown = dialog
        guard present(dialog, for: project) else { return nil }
        return store
    }

    /// Opens New branch…, starting from `base` when given.
    @discardableResult
    package func showNewBranch(_ project: ProjectStore, base: String? = nil) async -> NewBranchStore? {
        guard project.repository.isGit, !state(of: project).isPresenting else { return nil }
        return await presentNewBranch(NewBranchStore(project: project, base: base))
    }

    /// Opens New branch in all projects… of a folder of several repositories.
    @discardableResult
    package func showNewBranchInAllProjects(_ root: ProjectStore) async -> NewBranchStore? {
        guard root.repository.isMultiRepo, !state(of: root).isPresenting else { return nil }
        return await presentNewBranch(NewBranchStore(allProjectsOf: root))
    }

    /// Loads New branch and shows it over the window of the store's project.
    private func presentNewBranch(_ store: NewBranchStore) async -> NewBranchStore? {
        let project = store.project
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
        guard project.repository.isGit, !state(of: project).isPresenting else { return nil }
        let store = CheckoutStore(project: project, details: services.details)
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

    /// Update all projects ⌥⌘T: Update project in each repository with the last Update choice, a notice
    /// while it runs, then one with a line per project.
    package func updateAllProjects(_ root: ProjectStore) async {
        let git = state(of: root)
        guard root.repository.isMultiRepo, !git.isUpdatingAll, !git.isPresenting else { return }
        git.isUpdatingAll = true
        defer { git.isUpdatingAll = false }
        let repositories = root.rootRepositories
        let running = NoticeView(
            mark: .pulsingDot(.working),
            title: "Updating \(GitText.count(repositories.count, "project"))…",
            detail: repositories.map(\.project.name).joined(separator: ", "),
            links: []
        )
        if let window = noticeWindow(for: root) {
            running.show(in: window, lifetime: GitMetrics.progressNoticeLifetime)
        }
        let report = await ProjectsUpdate.run(repositories, details: services.details, mode: git.updateMode)
        running.close()
        show(report, for: root)
        await git.log.reload()
    }

    /// Push… ⇧⌘K of a folder of several: the Push window of each project with commits to push, one after
    /// another; Cancel in one goes on to the next.
    func pushAllProjects(_ root: ProjectStore) {
        let stores = root.rootRepositories.map(\.store).filter { $0.ahead > 0 }
        guard !stores.isEmpty else {
            guard let window = noticeWindow(for: root) else { return }
            NoticeView(dot: .done, title: "Nothing to push", detail: "No project is ahead of its upstream")
                .show(in: window)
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

    /// Shows what an action across the projects of a folder of several did, a line per project; a project
    /// that failed or kept changes in a stash makes it a warning that stays until closed.
    private func show(_ report: ProjectsReport, for project: ProjectStore) {
        guard let window = noticeWindow(for: project) else { return }
        let done = report.doneLines.map(\.shown)
        let failed = report.failedLines.map(\.shown)
        let changed = report.lines.contains { $0.outcome != .unchanged && $0.outcome != .failed }
        let viewCommits = NoticeLink("View commits") { [weak self, weak project] in
            guard let self, let project else { return }
            self.showLog(project)
        }
        let dot: DotStyle = !report.needsAttention ? .done : done.isEmpty ? .error : .waiting
        let notice = NoticeView(
            mark: .dot(dot),
            title: report.title,
            detail: done.isEmpty ? nil : done.joined(separator: "\n"),
            links: changed ? [viewCommits] : [],
            alert: failed.isEmpty ? nil : failed.joined(separator: "\n"),
            detailLines: max(done.count, 1)
        )
        if report.needsAttention {
            notice.show(in: window, lifetime: GitMetrics.stashNoticeLifetime)
        } else {
            notice.show(in: window)
        }
    }

    /// The `›` menu of a branch row in the branch menu: Checkout, New branch from it, Show in Git log, Add to
    /// favourites and Delete.
    ///
    /// Checkout switches the main checkout at once: the branch is already picked, so the Checkout tag or
    /// revision window would only ask again. It is off for the current branch and for one a workspace holds.
    /// It opens as the row's submenu beside the branch menu, which stays open; Add to favourites leaves the
    /// branch menu open, every other item closes both.
    func branchActions(_ project: ProjectStore, ref: BranchRef) -> PopupMenu {
        let isHeld = ref.kind == .local && project.branchHolders[ref.name] != nil
        let hint = isHeld ? GitText.heldByAnotherWorktree : "Switch your main checkout to \(ref.name)"
        var checkout = MenuItem("Checkout", icon: .branch, hint: hint) { [weak self, weak project] in
            guard let self, let project else { return }
            Task { await self.checkOut(ref, in: project) }
        }
        let git = state(of: project)
        checkout.isEnabled = !ref.isCurrent && !isHeld && !git.isCheckingOut && !git.isPresenting
        let newBranch = MenuItem("New branch from \(ref.name)…", icon: .plus) { [weak self, weak project] in
            guard let self, let project else { return }
            Task { await self.showNewBranch(project, base: ref.name) }
        }
        let showInLog = MenuItem("Show in Git log", icon: .commit) { [weak self, weak project] in
            guard let self, let project else { return }
            let log = self.state(of: project).log
            var filters = log.filters
            filters.branch = ref.name
            // In a folder of several, the branch of this project, not of each one that has it.
            filters.branchProject = project.repositoryName
            log.filters = filters
            self.showLog(project)
        }
        let header = MenuEntry.header(ref.kind == .remote ? "REMOTE BRANCH" : "BRANCH", trailing: ref.name)
        // The branch menu stays open, so the star changes in place and the next one can be set.
        var favourite = Self.favouriteItem(project, ref: ref)
        favourite.keepsParentMenuOpen = true
        let entries: [MenuEntry] = [
            header, .item(checkout), .item(newBranch), .item(showInLog), .divider, .item(favourite), .divider,
            .item(deleteItem(project, ref: ref)),
        ]
        return PopupMenu(entries, width: Metrics.rowMenuWidth)
    }

    /// Delete in a branch row's `›` menu, by what the Git log read of the branch.
    ///
    /// The log reads its branches only once it opens; until then the branch is taken to need the question,
    /// and Delete reads the log before it plans and asks, as its `…` promised.
    private func deleteItem(_ project: ProjectStore, ref: BranchRef) -> MenuItem {
        let log = state(of: project).log
        // The log keys a folder of several's branches by project, a single repository's by none.
        let key = BranchKey(project: log.isMultiRepo ? project.repositoryName : nil, ref: ref.fullName)
        let plan = log.deletionPlan(for: [key])
        guard plan.going.isEmpty, plan.kept.isEmpty else {
            return Self.deleteItem(plan, picked: 1) { [weak self] plan in self?.deleteBranches(plan, in: log) }
        }
        Task { await log.reload() }
        var item = MenuItem(ref.isCurrent ? "Delete" : "Delete…", icon: .trash) { [weak self, weak project] in
            Task {
                guard let self, let project else { return }
                await log.reload()
                let key = BranchKey(project: log.isMultiRepo ? project.repositoryName : nil, ref: ref.fullName)
                self.deleteBranches(log.deletionPlan(for: [key]), in: log, asking: true)
            }
        }
        item.isDestructive = true
        item.isEnabled = !ref.isCurrent
        item.note = ref.isCurrent ? BranchKeptReason.current.text : nil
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
    /// runs, or one while a Git dialog, Push or Update is open, is ignored: two at once would race for git's
    /// index lock.
    private func checkOut(_ ref: BranchRef, in project: ProjectStore) async {
        let git = state(of: project)
        guard !git.isCheckingOut, !git.isPresenting else { return }
        git.isCheckingOut = true
        defer { git.isCheckingOut = false }
        do {
            let report = try await CheckoutStore.checkout(ref, in: project, details: services.details)
            self.report(report, for: project)
            await git.log.reload()
        } catch {
            guard let window = noticeWindow(for: project) else { return }
            NoticeView(dot: .error, title: "Checkout failed", detail: GitText.message(of: error)).show(in: window)
        }
    }

    /// Add to favourites or Remove from favourites, the star from the keyboard and the right click.
    static func favouriteItem(_ project: ProjectStore, ref: BranchRef) -> MenuItem {
        let title = project.isFavourite(ref) ? "Remove from favourites" : "Add to favourites"
        return MenuItem(title, icon: .star) { [weak project] in project?.toggleFavourite(ref) }
    }
}

/// The Git models of one project.
@MainActor
private final class ProjectGit {
    weak var project: ProjectStore?
    let log: GitLogStore
    let diff: CommitDiffStore
    /// The last Update project choice, offered again.
    var updateMode = UpdateMode.merge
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

    init(project: ProjectStore, services: GitScreenServices) {
        self.project = project
        log = GitLogStore(project: project, services: services)
        diff = CommitDiffStore(project: project)
    }
}
