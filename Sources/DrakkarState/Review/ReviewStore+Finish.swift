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
        project.activate(tab)
        if center?.sendToAgent?(project, pane, prompt) != true {
            notice = .failure(title: "Not sent", detail: "The terminal of \(holder.name) is not ready yet.")
        }
    }

    private func tellAgentNotRunning(in workspace: WorkspaceModel) {
        let agent = AgentKind.defaultAgent.name
        notice = .failure(
            title: "\(agent) is not running",
            detail: "Start \(agent) in \(workspace.name), then ask again."
        )
    }

    // MARK: - Push

    /// The branch type a `ws-N` branch is offered when Settings list it.
    private static let defaultBranchType = "feature"

    /// Where Push sends `branch` of the copy at `folder`: where the Push window would.
    ///
    /// That is ``PushStore/route(of:status:in:git:details:)``, while it is origin's branch the upstream already is, or
    /// one the push makes the upstream. Any other place, such as a fork's push remote or an upstream of another name,
    /// is refused: Push… shows where the branch goes before it sends it.
    func pushRoute(of branch: String, status: StatusSnapshot, in folder: URL) async throws -> PushStore.Route {
        guard let project, let details = services?.details else { throw CancellationError() }
        let route = try await PushStore.route(
            of: branch,
            status: status,
            in: folder,
            git: project.services.git,
            details: details
        )
        guard case .to(let destination, _) = route else { return route }
        if destination.remote == ProjectStore.originRemote, destination.isUpstream || destination.setsUpstream {
            return route
        }
        let goes = "\(destination.remote)/\(destination.branch)"
        let place =
            status.existingUpstream.map { "\(branch) tracks \($0), and git pushes it to \(goes)." }
            ?? "git pushes \(branch) to \(goes)."
        return .refused(place + " Push it with Push… (⇧⌘K), which shows where it goes.")
    }

    /// True for a branch New workspace made without a name: `ws-N`.
    static func isUnnamed(_ branch: String) -> Bool {
        branch.hasPrefix("ws-") && Int(branch.dropFirst("ws-".count)) != nil
    }

    /// Returns the name offered for a `ws-N` branch before its first push: `type/slug` of the session
    /// title, or `type/ws-N` without one; `nil` when the branch has a name.
    package func proposedBranchName(for workspace: WorkspaceModel) -> BranchProposal? {
        guard canPush(workspace), let branch = workspace.branch, Self.isUnnamed(branch) else { return nil }
        let types = project?.app?.settings.branchTypes ?? BranchName.defaultTypes
        let type = types.contains(Self.defaultBranchType) ? Self.defaultBranchType : types.first
        let title = project?.tab(for: workspace)?.agentPane?.sessionTitle
        let slug = title.map { BranchName.slug(from: $0) } ?? ""
        return BranchProposal(
            current: branch,
            type: type,
            name: slug.isEmpty ? branch : slug,
            sessionTitle: slug.isEmpty ? nil : title
        )
    }

    /// Checks whether `name` can be the branch of `workspace` here and on origin.
    ///
    /// A name other than the branch's own must be free locally too, since the branch is renamed to it. In a
    /// workspace of several repositories it must be free in every project, and a taken one names the project.
    /// A taken name comes with a free one next to it, such as `feature/login-redirect-2`.
    package func checkBranchName(_ name: String, for workspace: WorkspaceModel) async -> PushNameCheck {
        guard let project else { return .free }
        let places =
            isGroup(workspace)
            ? project.groupMembers(of: workspace).map { member in
                BranchNamePlace(
                    project: member.place.name,
                    folder: member.place.folder,
                    mainBranch: member.store.main.branch,
                    checksOrigin: true
                )
            }
            : [BranchNamePlace(project: nil, folder: project.project.root, mainBranch: mainBranch, checksOrigin: true)]
        return await project.checkBranchName(name, renaming: workspace.branch, in: places)
    }

    /// Why `name` cannot be the workspace's branch for its first push, `nil` when it can.
    func branchNameProblem(_ name: String, for workspace: WorkspaceModel) async -> String? {
        await checkBranchName(name, for: workspace).problem(for: name)
    }

    /// Why a rename did not happen.
    enum RenameStop {
        /// The name cannot be used, or the workspace changed meanwhile.
        case name(String)
        /// The branch is in use: ``renameRefusal(of:)``.
        case busy(String)

        /// The notice of Rename and push that stopped here.
        var notice: ReviewNotice {
            switch self {
            case .name(let problem): .failure(title: "Not pushed", detail: problem)
            case .busy(let refusal): .failure(title: "Not renamed", detail: refusal)
            }
        }
    }

    /// Returns why the branch of `workspace` must not be renamed now, `nil` when it may
    /// (``ProjectStore/renameRefusal(of:)``).
    package func renameRefusal(of workspace: WorkspaceModel) -> String? {
        project?.renameRefusal(of: workspace)?.sentence
    }

    /// Renames the workspace's local branch to `name` unless it has that name, after checking the name
    /// is free here and on origin and the branch is not in use; returns why it did not, `nil` when the
    /// branch is called `name`.
    private func rename(_ workspace: WorkspaceModel, from current: String, to name: String) async throws
        -> RenameStop?
    {
        guard let project else { throw CancellationError() }
        if let problem = await branchNameProblem(name, for: workspace) { return .name(problem) }
        guard name != current else { return nil }
        // Re-check after await: the workspace may have been deleted or switched branches meanwhile, or
        // its agent woken up.
        guard isCurrent(workspace), workspace.branch == current else {
            return .name("\(workspace.name) changed meanwhile. Try again.")
        }
        if let refusal = renameRefusal(of: workspace) { return .busy(refusal) }
        try await project.renameBranch(of: workspace, from: current, to: name)
        return nil
    }

    /// Gives a not yet pushed branch its name, here and on origin, then pushes it and sets the upstream.
    ///
    /// The name must be free locally and on origin; the local branch is renamed (`git branch -m`) before
    /// the push, so the branch has one name in both places. A workspace of several repositories renames it in
    /// every project, all or none, then pushes each project with commits.
    ///
    /// - Parameters:
    ///   - workspace: The workspace whose branch is pushed.
    ///   - type: Branch type, such as `feature`; `nil` for none.
    ///   - name: The rest of the name; it is made a slug.
    /// - Returns: True when the branch went to origin.
    @discardableResult
    package func renameAndPush(_ workspace: WorkspaceModel, type: String?, name: String) async -> Bool {
        guard canPush(workspace), !isRunning else { return false }
        let newName = BranchName.compose(type: type, name: name)
        // A workspace of several repositories renames the branch in every project first.
        if isGroup(workspace) { return await pushGroup(workspace, renamingTo: newName) }
        if let stopped = stoppedRefusal(of: workspace, title: "Not pushed") {
            notice = stopped
            return false
        }
        isRunning = true
        defer { isRunning = false }
        do {
            let facts = try await copyFacts(of: workspace, base: mainBranch)
            guard let branch = facts.branch else {
                notice = .failure(title: "Not pushed", detail: "\(workspace.name) has no branch checked out.")
                return false
            }
            var destination: PushStore.Destination
            switch try await pushRoute(of: branch, status: facts.status, in: workspace.path) {
            case .to(let found, _) where found.isUpstream:
                notice = .failure(title: "Not renamed", detail: "\(branch) is on origin as \(found.branch) already.")
                return false
            case .to(let found, _): destination = found
            case .refused(let reason):
                notice = .failure(title: "Not pushed", detail: reason)
                return false
            }
            if let stop = try await rename(workspace, from: branch, to: newName) {
                notice = stop.notice
                return false
            }
            destination.branch = newName
            try await pushBranch(newName, to: destination, in: workspace)
            notice = .pushed(remoteBranch: newName, localBranch: newName)
            if target === workspace { reload() }
            return true
        } catch {
            notice = .failure(title: "Push failed", detail: Self.pushMessage(error))
            return false
        }
    }

    /// Pushes a workspace branch to origin: to its upstream there, else under its own name, which becomes the
    /// upstream (``pushRoute(of:status:in:)``).
    ///
    /// A first push of a `ws-N` branch, or under a name origin already uses, does not run: its notice says
    /// why and where to rename the branch.
    package func push(_ workspace: WorkspaceModel) async {
        guard canPush(workspace), !isRunning else { return }
        if isGroup(workspace) {
            await pushGroup(workspace)
            return
        }
        if let stopped = stoppedRefusal(of: workspace, title: "Not pushed") {
            notice = stopped
            return
        }
        isRunning = true
        do {
            let facts = try await copyFacts(of: workspace, base: mainBranch)
            guard let branch = facts.branch else {
                isRunning = false
                notice = .failure(title: "Not pushed", detail: "\(workspace.name) has no branch checked out.")
                return
            }
            let destination: PushStore.Destination
            switch try await pushRoute(of: branch, status: facts.status, in: workspace.path) {
            case .to(let found, _): destination = found
            case .refused(let reason):
                isRunning = false
                notice = .failure(title: "Not pushed", detail: reason)
                return
            }
            if !destination.isUpstream {
                let problem =
                    Self.isUnnamed(branch)
                    ? "\(branch) has no name yet." : await branchNameProblem(destination.branch, for: workspace)
                if let problem {
                    isRunning = false
                    notice = .failure(
                        title: "Not pushed",
                        detail: problem + " Rename the branch in the Git log, then push again."
                    )
                    return
                }
            }
            try await pushBranch(branch, to: destination, in: workspace)
            isRunning = false
            notice = .pushed(remoteBranch: destination.branch, localBranch: branch)
            if target === workspace { reload() }
        } catch {
            isRunning = false
            notice = .failure(title: "Push failed", detail: Self.pushMessage(error))
        }
    }

    /// The notice that refuses a push while a merge or rebase stopped in the workspace;
    /// `nil` when none did.
    private func stoppedRefusal(of workspace: WorkspaceModel, title: String) -> ReviewNotice? {
        workspace.stoppedOperation.map { .failure(title: title, detail: FinishBlock.stopped($0).reason + ".") }
    }

    private func pushBranch(_ branch: String, to destination: PushStore.Destination, in workspace: WorkspaceModel)
        async throws
    {
        guard let project else { return }
        try await project.services.git.push(PushRequest(branch, to: destination), in: workspace.path)
    }

    static func pushMessage(_ error: any Error) -> String {
        switch error {
        case GitError.pushRejected(.needsUpdate), GitError.pushRejected(.staleLease):
            "origin has commits this branch does not have. Bring them in first, then push again."
        default:
            // A refusal of origin's own reads as everywhere else: in origin's words.
            ProjectStore.message(of: error)
        }
    }
}
