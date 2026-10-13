import AppKit
import DrakkarCore
import DrakkarState

/// The Git screens: Commit, the branch menu's actions, the Git log panel and the commit diff tab.
///
/// The composition root creates one and installs it into the window hooks; each project gets
/// its own log and diff models, made when first needed.
@MainActor
package final class GitFeature {
    private let reads: any GitReads
    private var projects: [ObjectIdentifier: ProjectGit] = [:]

    /// Creates the feature on the reads the stores need beyond `GitClient`.
    package init(reads: any GitReads) {
        self.reads = reads
    }

    /// Fills the Git hooks of the project window.
    package func install(in hooks: WindowHooks) {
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
        hooks.branchActions = { [weak self] project, ref in
            self?.showBranchActions(project, ref: ref)
        }
        hooks.gitLogPanel = { [weak self] project in
            guard let self else { return NSView() }
            let state = self.state(of: project)
            return GitLogPanel(store: state.log, diff: state.diff, feature: self)
        }
        hooks.tabContent[CommitDiffStore.tabKind] = { [weak self] project, _ in
            guard let self else { return NSView() }
            return CommitDiffTab(store: self.state(of: project).diff)
        }
    }

    // MARK: - Per project

    private func state(of project: ProjectStore) -> ProjectGit {
        projects = projects.filter { $0.value.project != nil }
        if let known = projects[ObjectIdentifier(project)] { return known }
        let made = ProjectGit(project: project, reads: reads)
        projects[ObjectIdentifier(project)] = made
        return made
    }

    /// The window that shows `project`, the key one first.
    private func window(for project: ProjectStore) -> NSWindow? {
        let candidates = [NSApp.keyWindow].compactMap(\.self) + NSApp.windows
        return candidates.first { ($0.windowController as? ProjectWindowController)?.project === project }
    }

    /// Shows a dialog unless another Git dialog of the project is open; returns false when one is.
    private func present(_ dialog: DialogView, for project: ProjectStore, focus: NSView? = nil) -> Bool {
        let state = state(of: project)
        guard let window = window(for: project), !state.isPresenting else { return false }
        state.isPresenting = true
        dialog.show(in: window, focus: focus)
        return true
    }

    private func dismissed(_ project: ProjectStore) {
        state(of: project).isPresenting = false
    }

    // MARK: - Notices

    /// Shows the outcome of a git action at the bottom right of the project's window.
    func report(_ report: GitActionReport, for project: ProjectStore) {
        guard let window = window(for: project) else { return }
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

    /// Shows a failure at the bottom right of the project's window.
    func fail(_ title: String, detail: String, for project: ProjectStore) {
        guard let window = window(for: project) else { return }
        NoticeView(dot: .error, title: title, detail: detail).show(in: window)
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

    /// Opens the Git log panel and reads it again.
    func showLog(_ project: ProjectStore) {
        if !project.isGitLogOpen { project.toggleGitLog() }
        project.show(.workspaces)
        let log = state(of: project).log
        Task { await log.reload() }
    }

    // MARK: - Commit

    /// Opens the Commit window; resolves to its model once it is shown, `nil` when it is not.
    @discardableResult
    package func showCommit(_ project: ProjectStore, request: CommitRequest) async -> CommitStore? {
        guard project.repository.isGit, !state(of: project).isPresenting else {
            request.completion(false)
            return nil
        }
        let store = CommitStore(project: project, reads: reads, allFiles: request.allFiles, message: request.message)
        await store.load()
        let (dialog, focus) = CommitDialog.make(store: store) { [weak self, weak project] committed, push in
            guard let self, let project else { return }
            self.dismissed(project)
            request.completion(committed)
            if committed {
                Task { await self.state(of: project).log.reload() }
            }
            if committed, push {
                Task { await self.showPush(project, force: store.isAmending && store.lastCommitIsPushed) }
            }
        }
        guard present(dialog, for: project, focus: focus) else {
            request.completion(false)
            return nil
        }
        return store
    }

    // MARK: - Branch actions

    /// Opens Push….
    ///
    /// - Parameters:
    ///   - project: The project whose main checkout is pushed.
    ///   - force: Pushes with `--force-with-lease`, after an amend of a pushed commit.
    /// - Returns: The window's model once it is shown and loading, `nil` when it was not shown.
    @discardableResult
    package func showPush(_ project: ProjectStore, force: Bool = false) async -> PushStore? {
        let state = state(of: project)
        guard project.repository.isGit, !state.isPresenting else { return nil }
        let store = PushStore(project: project, force: force, updateMode: state.updateMode)
        var shown: DialogView?
        let close = { [weak self, weak project] in
            shown?.close()
            if let project { self?.dismissed(project) }
        }
        let dialog = PushDialogs.push(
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
                        self.showRejected(store, project: project)
                    }
                }
            },
            onCancel: close
        )
        shown = dialog
        guard present(dialog, for: project) else { return nil }
        Task { await store.load() }
        return store
    }

    private func showRejected(_ store: PushStore, project: ProjectStore) {
        var shown: DialogView?
        let close = { [weak self, weak project] in
            shown?.close()
            if let project { self?.dismissed(project) }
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
            return
        }
        dialog.show(in: window)
    }

    /// Opens Update project; resolves to its model once it is shown and fetching.
    @discardableResult
    package func showUpdate(_ project: ProjectStore) async -> UpdateStore? {
        let state = state(of: project)
        guard project.repository.isGit, !state.isPresenting else { return nil }
        let store = UpdateStore(project: project, mode: state.updateMode)
        var shown: DialogView?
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
        Task { await store.load() }
        return store
    }

    /// Opens New branch…, starting from `base` when given.
    @discardableResult
    package func showNewBranch(_ project: ProjectStore, base: String? = nil) async -> NewBranchStore? {
        guard project.repository.isGit, !state(of: project).isPresenting else { return nil }
        let store = NewBranchStore(project: project, base: base)
        await store.load()
        var shown: DialogView?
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

    /// Opens Checkout tag or revision…; resolves to its model once it is shown and loading.
    @discardableResult
    package func showCheckout(_ project: ProjectStore) async -> CheckoutStore? {
        guard project.repository.isGit, !state(of: project).isPresenting else { return nil }
        let store = CheckoutStore(project: project)
        var shown: DialogView?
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

    /// The `›` menu of a branch row in the branch menu: Checkout, New branch from it, Show in Git log.
    func showBranchActions(_ project: ProjectStore, ref: BranchRef) {
        guard let window = window(for: project) else { return }
        let target = CheckoutTarget(
            name: ref.name,
            revision: ref.name,
            kind: ref.kind == .remote ? .remote : (ref.kind == .tag ? .tag : .local),
            subject: "",
            hash: ref.target
        )
        let hint = "Switch your main checkout to \(ref.name)"
        var checkout = MenuItem("Checkout", icon: .branch, hint: hint) { [weak self, weak project] in
            Task {
                guard let self, let project else { return }
                do {
                    let report = try await CheckoutStore.checkout(target, in: project)
                    self.report(report, for: project)
                    await self.state(of: project).log.reload()
                } catch {
                    self.fail("Checkout failed", detail: GitText.message(of: error), for: project)
                }
            }
        }
        checkout.isEnabled = !ref.isCurrent
        let newBranch = MenuItem("New branch from \(ref.name)…", icon: .plus) { [weak self, weak project] in
            guard let self, let project else { return }
            Task { await self.showNewBranch(project, base: ref.name) }
        }
        let showInLog = MenuItem("Show in Git log", icon: .commit) { [weak self, weak project] in
            guard let self, let project else { return }
            self.state(of: project).log.filters.branch = ref.name
            self.showLog(project)
        }
        let header = MenuEntry.header(ref.kind == .remote ? "REMOTE BRANCH" : "BRANCH", trailing: ref.name)
        let entries: [MenuEntry] = [header, .item(checkout), .item(newBranch), .item(showInLog)]
        let menu = PopupMenu(entries, width: Metrics.rowMenuWidth)
        menu.show(in: window, anchor: nil, placement: .at(window.mouseLocationOutsideOfEventStream))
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
    /// True while one of the Git dialogs is open.
    var isPresenting = false

    init(project: ProjectStore, reads: any GitReads) {
        self.project = project
        log = GitLogStore(project: project, reads: reads)
        diff = CommitDiffStore(project: project)
    }
}
