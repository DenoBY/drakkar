import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Reads and runs the Merge of a workspace of one repository on the host's machine: the user's from the Merge dialog,
/// an agent's `merge_workspace` by the safe side where the dialog would ask.
///
/// What only a client knows comes with the request (``MergeRequest``); what the engine knows of its agents comes with
/// each run (``Agents``). The Delete after a merge is the engine's own Delete
/// (``WorkspaceDeleter``), asked for once the merge's claim of the workspace is let go.
struct WorkspaceMerger: Sendable {
    /// Reads the worktrees, the destination and the synced files as a Delete does.
    let deleter: WorkspaceDeleter

    var git: CLIGitClient { deleter.git }
    var agentFiles: AgentFilesSync { deleter.agentFiles }

    /// What the engine knows of the agents.
    struct Agents: Sendable {
        /// Returns the statuses of the agents of the folders that work or wait, the pane named left out.
        var busy: @Sendable (_ folders: Set<String>, _ besides: String?) async -> [AgentStatus]
    }

    /// What a merge read: the facts the dialog shows, where the work goes and the workspace's own state.
    struct Read: Sendable {
        var facts: MergeDialogFacts
        var destination: WorkspaceDeleter.Destination
        /// The workspace's folders nested in it, relative to it.
        var nested: [String]
        /// True while the parent workspace it was made from is listed.
        var listsParent: Bool
    }

    // MARK: - Facts

    /// Reads what the Merge dialog of the workspace `request` names shows, and what a merge goes by.
    ///
    /// - Returns: What it read; `nil` when the workspace has no branch checked out.
    /// - Throws: ``RemovalReadError/notListed`` when git does not list it; git's error.
    func read(_ request: MergeRequest) async throws -> Read? {
        let inventory = try await deleter.inventory.inventory(
            of: request.project,
            legacyFolder: request.layout.legacyFolder,
            drakkarRoot: request.layout.root
        )
        let key = PathKey.normalized(request.workspace)
        guard let own = inventory.entries.first(where: { PathKey.normalized($0.worktree.path) == key }) else {
            throw RemovalReadError.notListed
        }
        let destination = try await deleter.destination(of: request.delete, names: request.names)
        let into = destination.target
        let base = into.branch
        let status = try await git.status(in: request.workspace)
        guard let branch = status.branch else { return nil }
        let commits = try await git.log(LogQuery(scope: .revisions(["\(base)..\(branch)"])), in: request.project)
        // Merge takes the branch's commits; what is uncommitted stays in the workspace.
        let stats = try await git.numstat(.committedSinceMergeBase(base: base), paths: [], in: request.workspace)
        let uncommittedInTarget = try await uncommittedCount(in: into, inventory: inventory)
        var refusal = try await agentLinkRefusal(merging: branch, into: base, request: request)
        if refusal == nil {
            refusal = try await self.refusal(into: into, uncommitted: uncommittedInTarget, request: request)
        }
        let task = own.marker?.task
        let squash = ChildMergeMessage.squash(title: request.sessionTitle, commits: commits, branch: branch)
        let facts = MergeDialogFacts(
            branch: branch,
            into: into,
            commits: commits,
            fileCount: stats.count,
            additions: stats.reduce(0) { $0 + ($1.additions ?? 0) },
            deletions: stats.reduce(0) { $0 + ($1.deletions ?? 0) },
            uncommittedInTarget: uncommittedInTarget,
            refusal: refusal,
            message: ChildMergeMessage(branch: branch, target: base, commits: commits).text,
            squashMessage: ChildMergeMessage.appendingTask(task, to: squash),
            task: task,
            uncommittedInWorkspace: status.changes.map(\.path),
            tip: status.head
        )
        return Read(
            facts: facts,
            destination: destination,
            nested: Self.nested(in: inventory, of: request.workspace),
            listsParent: WorkspaceDeleter.listedParent(of: own, in: inventory.entries) != nil
        )
    }

    /// The paths of the worktrees nested in `folder`, relative to it.
    static func nested(in inventory: Inventory, of folder: URL) -> [String] {
        let key = PathKey.normalized(folder)
        return inventory.nestedByCopy.first { PathKey.normalized($0.key) == key }?.value ?? []
    }

    /// Uncommitted files of the folder a merge goes into, the worktrees nested in it left out; none for a merge without
    /// a folder.
    func uncommittedCount(in target: MergeTarget, inventory: Inventory) async throws -> Int {
        guard target.checkout == .inFolder else { return 0 }
        let nested = Self.nested(in: inventory, of: target.folder)
        return try await git.status(in: target.folder).excluding(nested: nested).changes.count
    }

    /// Refuses a merge of `revision` that adds a symbolic link at a synced root `target` does not have: an agent's
    /// preset or a synced line of the project.
    ///
    /// The target keeps its synced files out of git, and git replaces ignored files without asking: the link an
    /// agent's copy got for them, once committed, would take their place and they would be lost.
    func agentLinkRefusal(merging revision: String, into target: String, request: MergeRequest) async throws
        -> MergeRefusal?
    {
        try await agentLinkRefusal(
            merging: revision,
            into: target,
            project: request.project,
            preferences: request.told.preferences,
            in: request.workspace
        )
    }

    /// Refuses a merge of `revision` that adds a symbolic link at a synced root `target` does not have, as for the
    /// project at `project` whose settings say what is synced, read in its worktree `folder`.
    func agentLinkRefusal(
        merging revision: String,
        into target: String,
        project: URL,
        preferences: ProjectPreferences,
        in folder: URL
    ) async throws -> MergeRefusal? {
        let agents = deleter.agents
        var roots = agents.presets.map(\.path)
        let files = await deleter.settings.files(of: project, copyListFiles: agents.copyListFiles)
        let sync = ProjectWorkspaceSettings.read(files, preferences: preferences, agents: agents).sync
        roots += sync.filter { !roots.contains($0) }
        let added = try await git.symbolicLinks(roots, at: revision, in: folder)
        guard !added.isEmpty else { return nil }
        let kept = try await git.symbolicLinks(roots, at: target, in: folder)
        return roots.first { added.contains($0) && !kept.contains($0) }.map {
            .addsAgentFileLink(path: $0, target: target)
        }
    }

    /// Returns why the merge into `target` does not run, `nil` when it does.
    ///
    /// A base checked out in another folder refuses it. A parent workspace refuses it while a merge or rebase stopped
    /// halfway in it, and while it holds uncommitted changes: its agent may be writing there, so they are not put
    /// aside as the main checkout's are.
    func refusal(into target: MergeTarget, uncommitted: Int, request: MergeRequest) async throws -> MergeRefusal? {
        if case .elsewhere(let place) = target.checkout {
            return .checkedOutElsewhere(branch: target.branch, place: place)
        }
        guard target.isParent else { return nil }
        if let stopped = try await git.operationInProgress(in: target.folder, status: nil) {
            let parent = request.parentName ?? target.folder.lastPathComponent
            return .parentStopped(parent: parent, noun: stopped.kind.noun)
        }
        return uncommitted > 0 ? .parentHasUncommittedChanges : nil
    }

    // MARK: - Words

    /// One failure of git or the disk, git's own error kept for the client to word.
    static func failure(_ error: any Error) -> MergeFailure {
        switch error {
        case let gitError as GitError: MergeFailure(reason: WorkspaceDeleter.message(of: gitError), git: gitError)
        case WorktreeError.git(let gitError):
            MergeFailure(reason: WorkspaceDeleter.message(of: gitError), git: gitError)
        default: MergeFailure(reason: WorkspaceDeleter.removalMessage(error))
        }
    }

    /// A merge stopped by a failure of git or the disk.
    static func stop(_ error: any Error) -> MergeStop {
        let failure = failure(error)
        return MergeStop(reason: failure.reason, git: failure.git)
    }

    /// Returns the sentence of a merge stopped because `subject` changed since its facts were read.
    ///
    /// The dialog's: `main or ws-3 changed since the dialog opened. Open it again.`; an agent's merge, which read them
    /// a moment before: `… changed while the merge started. Try again.`
    static func changedMeanwhile(_ subject: String, byUser: Bool) -> String {
        guard byUser else { return "\(subject) changed while the merge started. Try again." }
        return "\(subject) changed since the dialog opened. Open it again."
    }

    /// Why `merge_workspace` leaves a workspace alone while `stopped` waits there for the user.
    static func stoppedRefusal(of name: String, _ stopped: GitOperation) -> String {
        let what =
            switch stopped.kind {
            case .merge: "A merge of \(stopped.incoming)"
            case .rebase: "A rebase onto \(stopped.incoming)"
            case .cherryPick: "A cherry-pick of \(stopped.incoming)"
            }
        return "\(what) is stopped halfway in \(name): the user finishes or aborts it in Review. "
            + "Try again once it is done."
    }
}
