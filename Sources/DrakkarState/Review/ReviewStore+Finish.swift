import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation

/// Git facts of a working copy that Review shows and its dialogs need.
package nonisolated struct CopyFacts: Sendable {
    package var status: StatusSnapshot
    /// Commits of the copy's branch that the main branch does not have, newest first; empty for main.
    package var commits: [Commit]

    /// Branch checked out in the copy.
    package var branch: String? { status.branch }
    /// Uncommitted paths, untracked ones included.
    package var uncommitted: [String] { status.changes.map(\.path) }
}

extension ReviewStore {
    /// Reads the status of a copy and, for a workspace, its commits not in `base`.
    func copyFacts(of workspace: WorkspaceModel, base: String) async throws -> CopyFacts {
        guard let project else { throw CancellationError() }
        let git = project.services.git
        let status = try await git.status(in: workspace.path)
        guard !workspace.isMain, let branch = status.branch ?? workspace.branch else {
            return CopyFacts(status: status, commits: [])
        }
        let commits = try await git.log(LogQuery(scope: .revisions(["\(base)..\(branch)"])), in: project.project.root)
        return CopyFacts(status: status, commits: commits)
    }

    /// True while `workspace` is still a copy of the project: the main checkout, a workspace, an agent's
    /// copy or an external worktree.
    func isCurrent(_ workspace: WorkspaceModel) -> Bool {
        guard let project else { return false }
        return workspace.isMain || project.copies.contains { $0 === workspace }
    }

    /// True when Review offers Merge for the copy: only Drakkar's workspaces merge into the main branch.
    ///
    /// An agent's copy goes back through its agent or a cherry-pick; an external worktree belongs to
    /// the tool that made it.
    package func canMerge(_ workspace: WorkspaceModel) -> Bool {
        workspace.isWorkspace
    }

    /// True when Review offers Push for the copy; the same copies as Merge.
    package func canPush(_ workspace: WorkspaceModel) -> Bool {
        workspace.isWorkspace
    }

    // MARK: - Merge

    /// Where Merge of `workspace` goes.
    ///
    /// It is its parent workspace's branch while that workspace is there, else the branch it was made from
    /// (``ProjectStore/mergeTarget(of:)``). Menus title Merge with its ``MergeTarget/name``.
    package func mergeTarget(of workspace: WorkspaceModel) -> MergeTarget {
        project?.mergeTarget(of: workspace)
            ?? MergeTarget(branch: mainBranch, folder: workspace.path, isParent: false)
    }

    /// The message of the merge commit the open Merge dialog makes; empty while no Merge dialog is open.
    ///
    /// It starts as ``ChildMergeMessage`` and the dialog edits it; a blank one leaves git's own.
    package var mergeMessage: String {
        get {
            guard case .merge(let facts) = dialog else { return "" }
            return facts.message
        }
        set {
            guard case .merge(var facts) = dialog else { return }
            facts.message = newValue
            dialog = .merge(facts)
        }
    }

    /// The message of the commit a squash in the open Merge dialog makes; empty while none is open.
    ///
    /// It starts titled after the session with the task at the end; a blank one gets that text back.
    package var squashMessage: String {
        get {
            guard case .merge(let facts) = dialog else { return "" }
            return facts.squashMessage
        }
        set {
            guard case .merge(var facts) = dialog else { return }
            facts.squashMessage = newValue
            dialog = .merge(facts)
        }
    }

    /// Asks the workspace's agent to bring the target in and resolve the conflicts, then shows its tab.
    ///
    /// Synced files get the target's lines between conflict markers first, as `merge_workspace` gives
    /// them, so the agent settles them in the files; when that fails nothing is sent and the project's notice
    /// says why.
    package func askAgentToResolve() async {
        guard case .conflict(let facts) = dialog, let project, !isRunning else { return }
        // A project of a workspace of several repositories has no agent of its own: the workspace's resolves.
        let holder = facts.group ?? facts.workspace
        guard let pane = runningAgent(of: holder), project.tab(of: pane) != nil else {
            tellAgentNotRunning(in: holder)
            return
        }
        closeDialog()
        var marked: [String] = []
        let synced = facts.files.filter(\.isAgentFile).map(\.path)
        if !synced.isEmpty {
            isRunning = true
            let written = await joinIntoWorkspace(synced, of: facts.workspace)
            isRunning = false
            guard let written else { return }
            marked = written
        }
        // Re-check after await: the agent may have exited or its tab closed meanwhile.
        guard pane.exit == nil, let tab = project.tab(of: pane) else {
            tellAgentNotRunning(in: holder)
            return
        }
        let prompt = ReviewNaming.resolvePrompt(
            branch: facts.branch,
            target: facts.target,
            files: facts.files,
            marked: marked,
            in: facts.workspace.path
        )
        project.reviewTabs.activate(tab)
        if await !project.tell(prompt, to: pane, through: center) {
            notice = .failure(title: "Not sent", detail: "The terminal of \(holder.name) is not ready yet.")
        }
    }

    private func tellAgentNotRunning(in workspace: WorkspaceModel) {
        guard let project else { return }
        let agent = project.agent(of: workspace).displayName
        notice = .failure(
            title: "\(agent) is not running",
            detail: "Start \(agent) in \(workspace.name), then ask again."
        )
    }

    /// True when an agent pane of `workspace` other than the caller's works or waits; `nil` counts all.
    func hasWorkingAgent(in workspace: WorkspaceModel, besides caller: String?) -> Bool {
        (project?.tabs(for: workspace) ?? []).flatMap(\.orderedPanes).contains { pane in
            pane.agentID != caller && pane.kind.isAgent && pane.displayStatus.isBusy
        }
    }

    /// True when an agent pane of the tabs in the folders `keys` works or waits.
    static func hasWorkingAgent(in tabs: [TabModel], at keys: Set<String>) -> Bool {
        tabs.filter { keys.contains(PathKey.normalized($0.workspacePath)) }.flatMap(\.orderedPanes).contains {
            $0.kind.isAgent && $0.displayStatus.isBusy
        }
    }

    /// The Review dialog open about `workspace`, `Merge`, `Conflicts` or `Delete`; `nil` when none is.
    ///
    /// A merge under it would leave the dialog showing what is no longer so.
    func openDialogName(of workspace: WorkspaceModel) -> String? {
        openDialog.flatMap { $0.workspace === workspace ? $0.name : nil }
    }

    /// The workspace the open Review dialog is about, with the dialog's name; `nil` without one.
    var openDialog: (workspace: WorkspaceModel, name: String)? {
        dialog.flatMap(Self.subject)
    }

    /// The workspace `dialog` is about, with its name: `Merge`, `Conflicts`, `Delete`; `nil` for one about none.
    static func subject(of dialog: ReviewDialog) -> (workspace: WorkspaceModel, name: String)? {
        switch dialog {
        case .merge(let facts): (facts.workspace, "Merge")
        case .conflict(let facts): (facts.workspace, "Merge")
        case .conflicts(let facts): (facts.workspace, "Conflicts")
        case .delete(let facts): (facts.workspace, "Delete")
        case .groupMerge(let facts): (facts.workspace, "Merge")
        default: nil
        }
    }

    /// Brings the target's lines of the text files among `paths` into the workspace between conflict
    /// markers, as Update project does.
    ///
    /// - Returns: The files that got them; `nil` when the join did not run, with the project's notice of
    ///   why when it failed.
    func joinIntoWorkspace(_ paths: [String], of workspace: WorkspaceModel) async -> [String]? {
        guard let project else { return nil }
        let joinable = await project.reviewAgentFiles.joinableAgentFiles(paths, of: workspace)
        guard let open = await project.reviewAgentFiles.joinAgentFilesIntoCopy(joinable, of: workspace) else {
            return nil
        }
        let left = Set(open.map(\.path))
        return joinable.filter { !left.contains($0) }
    }

    /// Uncommitted files of the folder a merge goes into, the worktrees nested in it left out; none for a
    /// merge without a folder.
    func uncommittedCount(in target: MergeTarget) async throws -> Int {
        guard let project else { throw CancellationError() }
        guard target.checkout == .inFolder else { return 0 }
        guard target.isParent else { return project.reviewGit.uncommittedCount }
        let nested = project.nestedWorktrees(in: target.folder)
        return try await project.services.git.status(in: target.folder).excluding(nested: nested).changes.count
    }

    /// Returns why the merge into `target` does not run, `nil` when it does: the Merge row of Review's menu says it.
    ///
    /// A base checked out in another folder refuses it. A parent workspace refuses it while a merge or
    /// rebase stopped halfway in it, as its last count read it, and while it holds uncommitted changes: its
    /// agent may be writing there, so they are not put aside as the main checkout's are.
    func refusal(into target: MergeTarget, uncommitted: Int) -> MergeRefusal? {
        if case .elsewhere(let place) = target.checkout {
            return .checkedOutElsewhere(branch: target.branch, place: place)
        }
        guard target.isParent else { return nil }
        if let parent = project?.workspace(at: target.folder), let stopped = parent.stoppedOperation {
            return .parentStopped(parent: parent.name, kind: stopped.kind)
        }
        return uncommitted > 0 ? .parentHasUncommittedChanges : nil
    }
}
