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
            return GitLogPanel(store: self.state(of: project).log, feature: self)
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

    /// Opens Push…; resolves to its model once it is shown.
    @discardableResult
    package func showPush(_ project: ProjectStore, force: Bool = false) async -> PushStore? {
        nil
    }

    /// Opens Update project; resolves to its model once it is shown.
    @discardableResult
    package func showUpdate(_ project: ProjectStore) async -> UpdateStore? {
        nil
    }

    /// Opens New branch…, starting from `base` when given.
    @discardableResult
    package func showNewBranch(_ project: ProjectStore, base: String? = nil) async -> NewBranchStore? {
        nil
    }

    /// Opens Checkout tag or revision….
    @discardableResult
    package func showCheckout(_ project: ProjectStore) async -> CheckoutStore? {
        nil
    }

    /// The `›` menu of a branch row in the branch menu.
    func showBranchActions(_ project: ProjectStore, ref: BranchRef) {}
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
