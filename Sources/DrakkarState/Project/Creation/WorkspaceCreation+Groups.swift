import DrakkarCore
import DrakkarModel
import DrakkarServices
import Foundation

/// The creation of a workspace of a folder of several repositories: its folder, a worktree of each chosen project on
/// one branch, its record and its row.
extension WorkspaceCreation {
    /// Creates a workspace of this folder of several repositories with the projects `request.projects`
    /// names and shows what went wrong, as ``newWorkspace(_:)`` does for one repository.
    ///
    /// - Parameter request: Branch, task, the agent and the projects with their bases.
    /// - Returns: How the creation ended.
    @discardableResult
    func newGroupWorkspace(_ request: NewWorkspaceRequest) async -> WorkspaceCreationResult {
        let result = await createGroupWorkspace(request)
        guard case .failure(let failure) = result else { return result }
        switch failure {
        case .refused(let card):
            error = card
        case .notARepository, .needsFirstCommit, .branchName, .notAProject, .unavailable:
            delegate?.notice = .failure(title: "Workspace not created", detail: failure.message)
        }
        return result
    }

    /// Creates a workspace of this folder of several repositories: its folder, a worktree of each project
    /// `request.projects` names on one new branch, and the agent's tab in the folder; all of them or none.
    ///
    /// Once the worktrees are there, the projects' setups run one after another, then the agent starts; when
    /// a project's commands need the user's answer first, one "Run this setup?" for all of them waits in
    /// ``WorkspaceSetups/groupApprovals`` and this returns (``WorkspaceSetups/setUpNewGroup(_:request:)``).
    ///
    /// A root that is a repository is always in it: its worktree is the folder. The name is the next `ws-N`
    /// free in every project; the branch must be free in every chosen one. The projects left out are read
    /// from the root. When any project refuses, what the others made is removed again; nothing is shown,
    /// the caller decides.
    ///
    /// - Parameters:
    ///   - request: Branch, task, the agent and the projects with their bases.
    ///   - turn: Its place in a batch, whose `ws-N` go in the order of its requests.
    ///   - onAdded: Called with the folder once every worktree is added, while files are still copied.
    /// - Returns: The workspace's row, or why nothing was made; `.refused` carries the card.
    package func createGroupWorkspace(
        _ request: NewWorkspaceRequest,
        turn: NameTurn? = nil,
        onAdded: (@MainActor @Sendable (URL) -> Void)? = nil
    ) async -> WorkspaceCreationResult {
        defer { turn?.pass() }
        guard groups.owner == nil, case .multiRepo = model.repository else { return .failure(.notARepository) }
        let chosen = chosenProjects(of: request)
        guard chosen.contains(where: { !$0.project.isRoot }) else {
            return .failure(.unavailable("Choose at least one project."))
        }
        let branch = Self.branch(for: request)
        // Before the first await: a creation alongside that names the same branch is refused here.
        if let branch, !reserve(branch: branch) { return .failure(.branchName(.taken(branch))) }
        let pending = self.pending(for: request)
        self.pending.append(pending)
        var reservedName: String?
        defer { finish(pending.id, branch: branch, name: reservedName) }
        if let branch, let problem = await groupBranchProblem(branch, in: chosen.map(\.project.path)) {
            return .failure(.branchName(problem))
        }
        updatePreferences { $0.lastBranchType = request.branchType }
        var options: GroupWorkspaceOptions
        do {
            options = try await groupOptions(for: request, chosen: chosen)
            await turn?.wait()
            reservedName = try await reserveGroupName(options)
            turn?.pass()
        } catch {
            return .failure(.unavailable(ErrorText.of(error)))
        }
        guard let name = reservedName else { return .failure(.unavailable("No free workspace name.")) }
        options.name = name
        nameRow(pending.id, as: name)
        let groupID = options.id
        groups.noteUnsaved(groupID)
        do {
            let created = try await services.worktrees.createGroup(
                options,
                progress: { [weak self] copied in
                    Task { @MainActor in self?.noteCopyProgress(copied, of: pending.id) }
                },
                added: Self.hop { [weak self] folder in
                    self?.noteAdded(at: folder, workspaceID: groupID, of: pending.id, for: request)
                    onAdded?(folder)
                }
            )
            let workspace = await adoptGroup(created, options: options, request: request, pending: pending.id)
            // Listed now: the projects' stores list a worktree only once its name is no longer held, and its
            // setup runs only in a listed one.
            releaseName(name)
            reservedName = nil
            await setups.setUpNewGroup(workspace, request: request)
            return .success(workspace)
        } catch {
            // Its id stays unsaved: a list read before the rollback may still name a worktree of it, even once
            // Try again made the same folder again.
            // Each project's list is read again before the card shows: one read while the worktrees were there
            // still holds the branch, and Try again would find it taken.
            for project in chosen {
                await delegate?.refreshGit(at: project.project.path)
            }
            return .failure(.refused(groupCreationError(error, options: options, request: request)))
        }
    }

    /// The projects a request takes, each once and in the root's order; the root's own first when the root
    /// is a repository, whether named or not.
    func chosenProjects(of request: NewWorkspaceRequest) -> [(project: RootProject, choice: GroupProject)] {
        let named = Dictionary(
            request.projects.map { (PathKey.normalized($0.projectRoot), $0) },
            uniquingKeysWith: { first, _ in first }
        )
        return model.repository.projects.compactMap { project in
            let key = PathKey.normalized(project.path)
            if let choice = named[key] { return (project, choice) }
            return project.isRoot ? (project, GroupProject(projectRoot: project.path)) : nil
        }
    }

    /// What the service needs to create the workspace of `request`.
    func groupOptions(
        for request: NewWorkspaceRequest,
        chosen: [(project: RootProject, choice: GroupProject)]
    ) async throws -> GroupWorkspaceOptions {
        let settings = app?.settings ?? Settings()
        var projects: [GroupProjectOptions] = []
        for (project, choice) in chosen {
            projects.append(
                GroupProjectOptions(
                    project: project.path,
                    layout: try await services.worktrees.layout(for: project.path, settings: settings),
                    base: choice.base ?? groups.mainBranch(of: project.path),
                    preferences: app?.preferencesApp.preferences(for: project.path)
                        ?? ProjectPreferences(root: project.path),
                    parent: choice.parent,
                    parentBranch: choice.parentBranch
                )
            )
        }
        let root = model.project.root
        return GroupWorkspaceOptions(
            branch: Self.branch(for: request),
            root: root,
            layout: try await services.worktrees.groupLayout(
                for: root,
                isRepository: model.repository.isGit,
                settings: settings
            ),
            rootPreferences: app?.preferencesApp.preferences(for: root) ?? ProjectPreferences(root: root),
            projects: projects,
            allProjects: model.repository.projects.map(\.path),
            task: request.task,
            createdBy: request.createdBy,
            paneID: request.requester.pane,
            sessionID: request.requester.session
        )
    }

    /// What is wrong with `branch` in the projects at `roots`, `nil` when every one can take it.
    func groupBranchProblem(_ branch: String, in roots: [URL]) async -> BranchNameProblem? {
        for root in roots {
            switch BranchNameProblem.check(branch, existing: await takenBranches(in: root)) {
            case .taken: return .takenIn(branch: branch, repository: root.standardizedFileURL.lastPathComponent)
            case let problem?: return problem
            case nil: continue
            }
        }
        return nil
    }

    /// Picks the next `ws-N` free in every project that no creation running alongside holds, and holds it.
    private func reserveGroupName(_ options: GroupWorkspaceOptions) async throws -> String? {
        try await reserveName { [self] held in
            try await services.worktrees.nextFreeGroupName(in: options, excluding: held)
        }
    }

    /// Keeps the record and lists the workspace, its agent's task held until its setups ran, and shows what
    /// went wrong with its copies.
    ///
    /// - Returns: The workspace's row.
    private func adoptGroup(
        _ created: CreatedGroup,
        options: GroupWorkspaceOptions,
        request: NewWorkspaceRequest,
        pending: PendingWorkspace.ID
    ) async -> WorkspaceModel {
        // Read before anything changes: what follows lists the workspace in one go, as its setup is asked right after.
        let present = await groups.groupFolders()
        // Resolved by the workspace's machine, as git there prints worktrees.
        let folder = created.folder
        let group = WorkspaceGroup(
            id: options.id,
            name: created.name,
            branch: created.branch,
            root: model.project.root,
            folder: folder,
            // Resolved like git prints worktrees, so the members' lists find them.
            members: options.orderedProjects.map { project in
                WorkspaceGroup.Member(
                    project: project.project,
                    worktree: WorkspaceGroup.memberFolder(of: project.project, root: options.root, in: folder),
                    base: project.base
                )
            },
            parent: request.parent,
            task: request.task,
            createdBy: request.createdBy
        )
        app?.groupsApp.keepGroup(group)
        groups.noteSaved(options.id)
        watch.noteWorkspacesChanged()
        // Nothing kept for an earlier workspace at this path belongs to this one.
        delegate?.forgetEarlierWorkspace(at: folder)
        let workspace = adopt(
            Workspace(name: created.name, path: folder, branch: created.branch, isMain: false),
            origin: Self.origin(of: request),
            ports: created.ports
        )
        workspace.record.groupID = group.id
        delegate?.followRequesterSession(of: workspace)
        delegate?.linkBacklogTask(of: request, to: workspace)
        self.pending.removeAll { $0.id == pending }
        reportProblems(of: created)
        // A trial starts no agent: its runs answer `try_workspace_setup`.
        if !request.setupTrial { holdTask(of: request, for: workspace) }
        for member in groups.members { member.watch.scheduleRefresh() }
        watch.scheduleRefresh()
        groups.syncGroupModels(listed: nil, present: present)
        return workspace
    }

    /// Shows what the copies of a new workspace of several repositories did wrong; its projects' setups,
    /// which run after, show on its Setup failed strip.
    private func reportProblems(of created: CreatedGroup) {
        var problems: [String] = []
        if !created.root.failedCopies.isEmpty {
            problems.append("not copied: " + created.root.failedCopies.map(\.path).joined(separator: ", "))
        }
        for member in created.members {
            if let problem = WorkspaceGroups.setupProblem(of: member) {
                problems.append("\(member.workspace.path.lastPathComponent): \(problem)")
            }
        }
        guard !problems.isEmpty else { return }
        delegate?.notice = .failure(
            title: "\(created.name) created with problems",
            detail: problems.joined(separator: " · ")
        )
    }

    /// Turns a failed creation into the card: who refused, what was removed again, what stays.
    private func groupCreationError(
        _ failure: GroupCreationError,
        options: GroupWorkspaceOptions,
        request: NewWorkspaceRequest
    ) -> WorkspaceCreationError {
        var card = Self.creationError(
            failure.error,
            name: options.name ?? "",
            agent: request.agent,
            request: request
        )
        let words = CreationFailureWords(failure, root: model.project.root, message: ErrorText.of(failure.error))
        card.explanation = words.explanation
        card.gitMessage = words.gitMessage
        if case .needsWorkspaceRoot = failure.error { return card }
        card.leftBehind = failure.leftBehind.compactMap(\.worktree)
        return card
    }

    /// The next `ws-N` a workspace of the projects of `request` would get, for the form's placeholder.
    package func suggestedGroupWorkspaceName(for request: NewWorkspaceRequest) async -> String {
        do {
            let options = try await groupOptions(for: request, chosen: chosenProjects(of: request))
            return try await services.worktrees.nextFreeGroupName(in: options, excluding: reservedNames)
        } catch {
            Self.log.error("Next workspace name failed", error: error)
            return nameAboveListed
        }
    }

    /// What is wrong with the branch of `type` and `name` in the projects at `roots`; `nil` without a name or
    /// when every one can take it.
    package func groupBranchNameProblem(type: String?, name: String?, in roots: [URL]) async -> BranchNameProblem? {
        guard let name, !name.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        return await groupBranchProblem(BranchName.compose(type: type, name: name), in: roots)
    }
}
