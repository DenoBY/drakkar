import AppKit
import DrakkarCore
import DrakkarState

/// Plugs Review into the project window: the Review mode (⌘4), the workspace row's Merge, Push,
/// PR and Delete, and the dialogs and notices of each project's ``ReviewStore``.
@MainActor
package final class ReviewCoordinator {
    private let center: ReviewCenter
    private let pool: TerminalPool
    private weak var hooks: WindowHooks?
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
            self?.pool.foregrounds(in: tabs) ?? [:]
        }
        hooks.review = { [weak self] project, workspace in
            self?.store(for: project).review(workspace)
        }
        hooks.reviewFile = { [weak self] project, workspace, file in
            self?.store(for: project).review(workspace, file: file)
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
        hooks.pullRequest = { [weak self] project, workspace in
            self?.pullRequest(project, workspace)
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

    private func pullRequest(_ project: ProjectStore, _ workspace: WorkspaceModel) {
        let store = store(for: project)
        if let open = store.openPullRequest(of: workspace) {
            NSWorkspace.shared.open(open.url)
            return
        }
        Task { await store.beginPullRequest(workspace) }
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
            openURL: { url in NSWorkspace.shared.open(url) },
            showLog: { [weak self, weak project] branch in
                guard let project else { return }
                self?.hooks?.showGitLog?(project, branch.map(GitLogFocus.branch))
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

    /// Merge into main… / Push branch / Push and create PR…, opening upward from the split button.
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
        let proposal = facts?.status.upstream == nil ? store.proposedBranchName(for: workspace) : nil
        let remote = proposal?.branch ?? store.plannedRemoteBranch(of: workspace)
        let existing = store.openPullRequest(of: workspace)
        var pullRequest = MenuItem(
            existing.map { "PR #\($0.number) is open" } ?? "Push and create PR…",
            icon: .pullRequest
        ) {
            if let existing {
                NSWorkspace.shared.open(existing.url)
            } else {
                Task { await store.beginPullRequest(workspace) }
            }
        }
        pullRequest.note = "GitHub"
        pullRequest.hint =
            existing.map { "This branch already has PR #\($0.number); Push branch updates it" }
            ?? "Push as \(remote) and open a pull request into \(main)"
        if let block = workspace.pushBlock {
            push.isEnabled = false
            push.note = block.note
            push.hint = block.reason
            if existing == nil {
                pullRequest.isEnabled = false
                pullRequest.note = block.note
                pullRequest.hint = block.reason
            }
        } else if upToDate {
            push.isEnabled = false
        }
        let entries: [MenuEntry] = [.item(merge), .divider, .item(push), .item(pullRequest)]
        let menu = PopupMenu(entries, width: ReviewMetrics.endMenuWidth)
        let rect = anchor.convert(anchor.bounds, to: nil)
        let height = ReviewMetrics.menuPadding * 2 + Metrics.menuRowHeight * 3 + ReviewMetrics.menuDivider
        let top = NSPoint(x: rect.maxX - ReviewMetrics.endMenuWidth, y: rect.maxY + ReviewMetrics.endMenuGap + height)
        if let split = anchor as? FooterSplitButton { split.more.isOn = true }
        menu.show(in: window, anchor: nil, placement: .at(top)) {
            (anchor as? FooterSplitButton)?.more.isOn = false
        }
    }

    /// Merge N projects… / Push branch / Push and create N PRs… of a workspace of several repositories.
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
        var pullRequest = MenuItem(GroupFinishTitle.pullRequests(single ? 1 : count), icon: .pullRequest) {
            Task { await store.beginGroupPullRequests(workspace) }
        }
        pullRequest.note = "GitHub"
        if let block = store.groupMergeBlock(of: workspace) {
            merge.isEnabled = false
            merge.note = block.note
            merge.hint = block.reason
        }
        if let block = store.groupPushBlock(of: workspace) {
            push.isEnabled = false
            push.note = block.note
            push.hint = block.reason
            pullRequest.isEnabled = false
            pullRequest.note = block.note
            pullRequest.hint = block.reason
        }
        let entries: [MenuEntry] = [.item(merge), .divider, .item(push), .item(pullRequest)]
        let menu = PopupMenu(entries, width: ReviewMetrics.endMenuWidth)
        let rect = anchor.convert(anchor.bounds, to: nil)
        let height = ReviewMetrics.menuPadding * 2 + Metrics.menuRowHeight * 3 + ReviewMetrics.menuDivider
        let top = NSPoint(x: rect.maxX - ReviewMetrics.endMenuWidth, y: rect.maxY + ReviewMetrics.endMenuGap + height)
        if let split = anchor as? FooterSplitButton { split.more.isOn = true }
        menu.show(in: window, anchor: nil, placement: .at(top)) {
            (anchor as? FooterSplitButton)?.more.isOn = false
        }
    }

    /// The window that shows `project`; a project of a folder of several shows in the folder's.
    fileprivate static func window(of project: ProjectStore) -> NSWindow? {
        let project = project.owner ?? project
        let controllers = NSApp.windows.compactMap { $0.windowController as? ProjectWindowController }
        let holding = controllers.filter { controller in controller.model.projects.contains { $0 === project } }
        return (holding.first { $0.project === project } ?? holding.first)?.window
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
        return ReviewSidebarView(store: store, project: project, fileList: fileList(for: project))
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
        let notice = store.notice
        if generation != shownGeneration {
            shownGeneration = generation
            shown?.view.close()
            shown = nil
            if let dialog, let window = ReviewCoordinator.window(of: project) {
                let made = ReviewDialogs.make(dialog, store: store, links: links(project))
                made.view.show(in: window, focus: Self.focus(of: made.owner))
                shown = made
            }
        }
        if let notice {
            store.noticeShown()
            show(notice, project: project, store: store)
        }
    }

    /// The view that takes the keyboard in a dialog: the first field, the Rollback tree; else the dialog.
    private static func focus(of owner: AnyObject?) -> NSView? {
        (owner as? PullRequestDialog)?.firstField ?? (owner as? GroupPullRequestDialog)?.firstField
            ?? (owner as? RollbackDialog)?.tree
    }

    private func links(_ project: ProjectStore) -> ReviewDialogs.Links {
        ReviewDialogs.Links(
            commit: { [weak coordinator, weak project] folder, completion in
                guard let project, let coordinator else { return completion(false) }
                coordinator.commit(project, folder: folder, completion: completion)
            }
        )
    }

    private func show(_ notice: ReviewNotice, project: ProjectStore, store: ReviewStore) {
        guard let window = ReviewCoordinator.window(of: project) else { return }
        let view: NoticeView
        var lifetime = Metrics.noticeLifetime
        switch notice {
        case .pushed(let remote, let local, let path):
            view = NoticeView(
                dot: .done,
                title: "Pushed \(remote) to origin",
                detail: "from \(local) · upstream set",
                actionTitle: "Create PR…"
            ) { [weak store, weak project] in
                guard let store, let workspace = project?.workspace(at: path) else { return }
                Task { await store.beginPullRequest(workspace) }
            }
        case .pullRequestOpened(let number, let url, let remote, let base, let isDraft):
            view = NoticeView(
                dot: .done,
                title: "Opened PR #\(number) on GitHub",
                detail: (isDraft ? "Draft · " : "") + "\(remote) → \(base)",
                actionTitle: "Open in browser"
            ) { NSWorkspace.shared.open(url) }
        case .merged(
            let name,
            let target,
            let commits,
            let files,
            let deleted,
            let stash,
            let undo,
            let agentFiles,
            let later
        ):
            // A workspace the merge deleted comes back with the same Undo as after Delete; the merge
            // stays.
            let undoLink = undo.map { undo in
                NoticeLink("Undo", toolTip: ReviewCoordinator.undoHint(undo)) { [weak store] in
                    Task { await store?.undoDelete(undo) }
                }
            }
            let gitLog = NoticeLink("View in Git log") { [weak project] in
                project?.isGitLogOpen = true
            }
            view = NoticeView(
                mark: .dot(.done),
                title: "Merged \(name) into \(target)",
                detail: Self.mergedDetail(commits: commits, files: files, deleted: deleted, later: later, stash: stash),
                links: (undoLink.map { [$0] } ?? []) + [gitLog],
                // The agent files the merge carried; none, no line.
                footnote: agentFiles > 0 ? "Synced files updated: \(agentFiles)" : nil
            )
            if undo != nil {
                view.pausesOnHover = true
                lifetime = ReviewMetrics.undoNoticeLifetime
            }
        case .failure(let title, let detail), .done(let title, let detail):
            let done = notice == .done(title: title, detail: detail)
            view = NoticeView(dot: done ? .done : .error, title: title, detail: detail)
        case .keptAgentFiles, .deleted, .groupFinished:
            Self.showOwn(notice, project: project, store: store, in: window)
            return
        case .rolledBack(let title, let detail):
            view = NoticeView(dot: .done, title: title, detail: detail)
            // A short confirmation: it fades as soon as the "Copied …" notice, 3 s on ReviewHunkRollback.
            lifetime = DiffMetrics.copyNoticeLifetime
        case .changedOnDisk(let path):
            view = NoticeView(
                dot: .waiting,
                title: "File changed on disk — diff refreshed",
                detail: "nothing rolled back · \(path)"
            )
        }
        view.show(in: window, lifetime: lifetime)
    }

    /// A line per project after a Merge, Push or pull requests of a workspace of several repositories, with
    /// Retry for what failed and Undo of a Delete after the merge.
    private static func groupNotice(_ report: GroupFinishReport, project: ProjectStore, store: ReviewStore)
        -> NoticeView
    {
        let path = report.workspace
        var links: [NoticeLink] = []
        if let retry = report.retry {
            links.append(
                NoticeLink("Retry") { [weak store, weak project] in
                    guard let store, let workspace = project?.workspace(at: path) else { return }
                    Task {
                        switch retry {
                        case .merge: await store.beginGroupMerge(workspace)
                        case .push(let prefixes): await store.pushGroup(workspace, only: prefixes)
                        case .pullRequests(let prefixes, let title, let body):
                            await store.retryGroupPullRequests(workspace, prefixes: prefixes, title: title, body: body)
                        }
                    }
                }
            )
        }
        for end in report.projects {
            if case .pullRequest(let number, let url) = end.state {
                links.append(NoticeLink("\(end.project)#\(number)") { NSWorkspace.shared.open(url) })
            }
        }
        if let undo = report.undo {
            links.append(
                NoticeLink("Undo", toolTip: ReviewCoordinator.undoHint(undo)) { [weak store] in
                    Task { await store?.undoDelete(undo) }
                }
            )
        }
        var lines = report.reason.map { [$0 + "."] } ?? []
        lines += report.projects.map(\.line)
        var footnote: String?
        if report.deleted {
            footnote = "Workspace deleted"
        } else if let kept = report.kept {
            footnote = "Workspace kept: \(kept)"
        }
        let failed = report.projects.contains { !$0.succeeded } || report.reason != nil
        return NoticeView(
            mark: .dot(failed ? .error : .done),
            title: report.title,
            detail: lines.joined(separator: "\n"),
            links: links,
            footnote: footnote,
            detailLines: lines.count
        )
    }

    /// Shows the notices made apart: a removal's, `ws-3 deleted` or `Merged; ws-2 kept` for one a merge kept,
    /// and the finish of a workspace of several repositories, a line per project.
    private static func showOwn(_ notice: ReviewNotice, project: ProjectStore, store: ReviewStore, in window: NSWindow)
    {
        switch notice {
        case .groupFinished(let report):
            let view = groupNotice(report, project: project, store: store)
            view.pausesOnHover = true
            let lasts = report.undo != nil || !report.succeeded
            view.show(in: window, lifetime: lasts ? ReviewMetrics.undoNoticeLifetime : Metrics.noticeLifetime)
        case .keptAgentFiles(let title, let detail, let path, let file):
            keptAgentFilesNotice(title: title, detail: detail, workspace: path, file: file, store: store)
                .show(in: window, lifetime: Metrics.noticeLifetime)
        case .deleted(let title, let detail, let teardownFailed, let output, let undo):
            showDeleted(
                DeletedNotice(title: title, detail: detail, teardownFailed: teardownFailed, output: output, undo: undo),
                store: store,
                in: window
            )
        default:
            break
        }
    }

    /// `Merged; ws-2 kept` with what was not carried, and Open in Review: SYNCED FILES of the workspace
    /// lists those files and carries them.
    private static func keptAgentFilesNotice(
        title: String,
        detail: String,
        workspace path: URL,
        file: String?,
        store: ReviewStore
    ) -> NoticeView {
        let open = NoticeLink("Open in Review") { [weak store] in
            guard let store, let workspace = store.project?.workspace(at: path) else { return }
            if let file { store.review(workspace, file: file) } else { store.review(workspace) }
        }
        let view = NoticeView(dot: .error, title: title, detail: detail, links: [open])
        view.pausesOnHover = true
        return view
    }

    /// What the Deleted notice shows.
    private struct DeletedNotice {
        var title: String
        var detail: String
        var teardownFailed: Bool
        var output: TeardownOutput?
        var undo: DeleteUndo?
    }

    /// Shows `ws-3 deleted` with Show full output and Undo.
    private static func showDeleted(_ notice: DeletedNotice, store: ReviewStore, in window: NSWindow) {
        let undoLink = notice.undo.map { undo in
            NoticeLink("Undo", toolTip: ReviewCoordinator.undoHint(undo)) { [weak store] in
                Task { await store?.undoDelete(undo) }
            }
        }
        let view = NoticeView(
            dot: notice.teardownFailed ? .waiting : .done,
            title: notice.title,
            detail: notice.detail.isEmpty ? nil : notice.detail,
            links: [notice.output.map { outputLink($0, in: window) }, undoLink].compactMap(\.self)
        )
        view.pausesOnHover = true
        // A failed teardown may have left containers or services running: it stays until closed.
        // Otherwise the notice lasts as long as Undo does.
        let lifetime =
            notice.teardownFailed
            ? ReviewMetrics.teardownNoticeLifetime
            : notice.undo == nil ? Metrics.noticeLifetime : ReviewMetrics.undoNoticeLifetime
        view.show(in: window, lifetime: lifetime)
    }

    /// Show full output on the Deleted notice: the detail keeps the teardown's last line, the rest of
    /// what it printed is a click away.
    ///
    /// The notice stays under the output with its Undo until it is closed.
    private static func outputLink(_ output: TeardownOutput, in window: NSWindow) -> NoticeLink {
        NoticeLink("Show full output", closesNotice: false) { [weak window] in
            guard let window else { return }
            RunSetupDialog.output(
                output.text,
                title: "Teardown output",
                emptyText: "The teardown printed nothing.",
                workspace: output.workspace
            )
            .show(in: window)
        }
    }

    /// Returns `2 commits, 3 files · workspace deleted` under "Merged … into main".
    ///
    /// - Parameters:
    ///   - commits: Commits merged.
    ///   - files: Files they touch.
    ///   - deleted: The workspace was deleted with the merge.
    ///   - later: The workspace's own agent merged it with delete: it goes when the turn ends.
    ///   - stash: The stash commit your changes stay in.
    /// - Returns: The notice's second line.
    private static func mergedDetail(commits: Int, files: Int, deleted: Bool, later: Bool, stash: String?) -> String {
        var detail =
            ReviewNaming.plural(commits, "commit", "commits") + ", " + ReviewNaming.plural(files, "file", "files")
        if deleted { detail += " · workspace deleted" }
        if later { detail += " · deleted when \(AgentKind.defaultAgent.name)’s turn ends" }
        if let stash { detail += " · your changes stay in stash \(stash.prefix(7))" }
        return detail
    }
}
