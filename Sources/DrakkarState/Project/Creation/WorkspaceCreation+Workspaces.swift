import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation

/// How one request to ``ProjectStore/createWorkspace(_:)`` ended.
package typealias WorkspaceCreationResult = Result<WorkspaceModel, WorkspaceCreationFailure>

extension ProjectStore {
    /// Creates a workspace from the main branch and opens its tab (⌘N, "+ New workspace").
    ///
    /// Works as ``createWorkspace(_:)`` and shows what went wrong: without commits the "needs a first
    /// commit" dialog opens, in a project never set up "Set up workspaces for …?" asks first
    /// (``StoreServices/asksFirstWorkspaceSetup``), a refused creation replaces its "creating…" row
    /// with an error card, a branch or name problem shows as a notice. In a folder of several repositories
    /// it takes the projects of `request.projects` (``newGroupWorkspace(_:)``).
    ///
    /// - Parameter request: Branch, base and what starts in the new tab.
    package func newWorkspace(_ request: NewWorkspaceRequest = NewWorkspaceRequest()) async {
        await makeWorkspace(request)
    }

    /// Creates a workspace as ``newWorkspace(_:)`` does and returns how it went.
    ///
    /// - Parameter request: Branch, base and what starts in the new tab.
    /// - Returns: How the creation ended; `nil` when nothing was tried, or a dialog asks first.
    @discardableResult
    func makeWorkspace(_ request: NewWorkspaceRequest) async -> WorkspaceCreationResult? {
        guard case .git(let hasCommits) = repository else {
            return await newWorkspaceOfSeveral(request)
        }
        guard hasCommits else {
            dialog = .firstCommit(agent: request.agent, request: request)
            return nil
        }
        if await asksWorkspaceSetup(before: request) { return nil }
        creations.error = nil
        let result = await createWorkspace(request)
        guard case .failure(let failure) = result else { return result }
        switch failure {
        case .notARepository:
            break
        case .needsFirstCommit:
            dialog = .firstCommit(agent: request.agent, request: request)
        case .branchName(let problem):
            notice = .failure(title: "Workspace not created", detail: problem.message)
        case .unavailable(let message):
            notice = .failure(title: "Workspace not created", detail: message)
        case .refused(let error):
            creations.error = error
        }
        return result
    }

    /// Creates a workspace of a folder of several repositories; nothing in a folder without any.
    private func newWorkspaceOfSeveral(_ request: NewWorkspaceRequest) async -> WorkspaceCreationResult? {
        guard case .multiRepo = repository else { return nil }
        creations.error = nil
        return await newGroupWorkspace(request)
    }

    /// Creates a workspace with the defaults for `agent`.
    package func newWorkspace(agent: AgentKind) async {
        await newWorkspace(NewWorkspaceRequest(agent: agent))
    }

    /// Creates several workspaces at once and returns how each request ended, in the order given.
    ///
    /// Each runs as ``createWorkspace(_:)`` does: names and branches are reserved up front, git adds
    /// the worktrees one after another, copies and setups run side by side.
    ///
    /// - Parameter requests: One per workspace.
    /// - Returns: The new workspace or why it was not made, one per request.
    package func createWorkspaces(
        _ requests: [NewWorkspaceRequest]
    ) async -> [WorkspaceCreationResult] {
        await withTaskGroup(of: (Int, WorkspaceCreationResult).self) { group in
            for (index, request) in requests.enumerated() {
                group.addTask { [self] in (index, await createWorkspace(request)) }
            }
            var results: [WorkspaceCreationResult?] = Array(repeating: nil, count: requests.count)
            for await (index, result) in group {
                results[index] = result
            }
            return results.compactMap(\.self)
        }
    }

    /// Creates a workspace, adds its row and starts what the request asks for in a new tab.
    ///
    /// The folder is the next free `ws-N`; the branch is `request.branchName` made by
    /// `BranchName.compose` with the type, or `ws-N` itself. Several creations may run at once: the
    /// branch is reserved before the first await and the folder name as soon as it is chosen, so two
    /// never take the same one. Setup, teardown and the copied files are the project's
    /// ``WorkspaceSettingsState/snapshot()``. A setup from the repository that is not approved yet waits in
    /// ``WorkspaceSetups/approvals``: the agent starts once ``WorkspaceSetups/approveSetup(hash:)`` or
    /// ``WorkspaceSetups/skipSetup(hash:)`` answers. A failed setup keeps the agent from starting: a shell tab opens
    /// with the Setup failed strip (``WorkspaceSetups/status(at:)``). Nothing is shown for a failure; the caller
    /// decides.
    ///
    /// - Parameters:
    ///   - request: Branch, base, task and what starts in the new tab.
    ///   - onAdded: Called with the workspace once its worktree is added, while files are still
    ///     copied and the setup runs; it may come after the creation has returned.
    /// - Returns: The new workspace, or why none was made; a refused one leaves nothing behind.
    package func createWorkspace(
        _ request: NewWorkspaceRequest,
        onAdded: (@MainActor @Sendable (Workspace) -> Void)? = nil
    ) async -> WorkspaceCreationResult {
        if let refusal = creationRefusal(of: request) { return .failure(refusal) }
        let branch = WorkspaceCreation.branch(for: request)
        // Before the first await: a creation alongside that names the same branch is refused here.
        if let branch, !creations.reserve(branch: branch) { return .failure(.branchName(.taken(branch))) }
        let pending = self.pending(for: request)
        creations.pending.append(pending)
        var reservedName: String?
        defer { creations.finish(pending.id, branch: branch, name: reservedName) }
        if let problem = await branchNameProblem(type: request.branchType, name: request.branchName) {
            return .failure(.branchName(problem))
        }
        updatePreferences { $0.lastBranchType = request.branchType }
        let layout: WorktreeLayout
        do {
            layout = try await services.worktrees.layout(for: project.root, settings: app?.settings ?? Settings())
            reservedName = try await creations.reserveName { [self] held in
                try await services.worktrees.nextFreeName(in: project.root, layout: layout, excluding: held)
            }
        } catch {
            return .failure(.unavailable(ErrorText.of(error)))
        }
        guard let name = reservedName else { return .failure(.unavailable("No free workspace name.")) }
        creations.nameRow(pending.id, as: name)
        let options = WorkspaceOptions(
            name: name,
            base: request.base ?? main.branch ?? "HEAD",
            branch: branch,
            parent: request.parent,
            parentBranch: request.parentBranch,
            task: request.task,
            createdBy: request.createdBy,
            paneID: request.requester.pane,
            sessionID: request.requester.session
        )
        let preferences = app?.preferences(for: project.root) ?? ProjectPreferences(root: project.root)
        let reports = CreationReports(
            progress: { [weak creations] copied in
                Task { @MainActor in creations?.noteCopyProgress(copied, of: pending.id) }
            },
            added: WorkspaceCreation.hop(onAdded),
            setupStarted: { [weak creations] command in
                Task { @MainActor in creations?.noteSetupStarted(command, of: pending.id) }
            }
        )
        let worktrees = services.worktrees
        let root = project.root
        let creation = Task {
            try await worktrees.create(options, in: root, layout: layout, preferences: preferences, reports: reports)
        }
        creations.tasks[pending.id] = creation
        defer { creations.tasks[pending.id] = nil }
        let created: CreatedWorkspace
        do {
            created = try await withTaskCancellationHandler {
                try await creation.value
            } onCancel: {
                creation.cancel()
            }
        } catch {
            let card = WorkspaceCreation.creationError(error, name: name, agent: request.agent, request: request)
            return .failure(.refused(card))
        }
        return .success(adoptNew(created, request: request, pending: pending.id))
    }

    /// Why `request` cannot start at all, `nil` when it can.
    private func creationRefusal(of request: NewWorkspaceRequest) -> WorkspaceCreationFailure? {
        guard case .git(let hasCommits) = repository else { return .notARepository }
        return hasCommits ? nil : .needsFirstCommit
    }

    /// Puts a workspace just made in place of its "creating…" row and acts on how its setup ended.
    private func adoptNew(
        _ created: CreatedWorkspace,
        request: NewWorkspaceRequest,
        pending: PendingWorkspace.ID
    ) -> WorkspaceModel {
        let agent = request.agent
        watch.noteWorkspacesChanged()
        // Nothing kept for an earlier workspace at this path belongs to this one.
        forgetEarlierWorkspace(at: created.workspace.path)
        let model = adoptCreated(created.workspace, origin: WorkspaceCreation.origin(of: request), ports: created.ports)
        followRequesterSession(of: model)
        linkBacklogTask(of: request, to: model)
        creations.pending.removeAll { $0.id == pending }
        reportProblems(of: created)
        if request.setupTrial {
            // A trial starts no agent and asks nothing: its run answers `try_workspace_setup`.
            if let run = created.setupRun {
                services.workspaceRuns.record(run, as: .setup, in: PathKey.normalized(created.workspace.path))
            }
            watch.scheduleRefresh()
            return model
        }
        creations.holdTask(of: request, for: model)
        setups.finishSetup(
            created.setup,
            run: created.setupRun,
            in: created.workspace.path,
            agent: agent,
            agentRuns: false
        )
        setups.noteSharedDatabase(in: created.workspace.path, agent: agent)
        watch.scheduleRefresh()
        return model
    }

    /// Opens the agent's tab in a workspace that was just made.
    ///
    /// A child workspace's agent starts with its task sent, in a tab named after the workspace that
    /// opens in the background.
    func startAgent(in workspace: URL, agent: AgentKind) {
        let key = PathKey.normalized(workspace)
        guard let created = workspaces.first(where: { PathKey.normalized($0.path) == key }) else { return }
        // A task kept for an earlier workspace at this path is not this one's.
        if agent.isAgent, let task = creations.agentTasks.removeValue(forKey: key), task.workspace === created {
            let tab = addTab(in: created.path, kind: agent, start: task.start, activating: false)
            tab.rename(task.title)
            return
        }
        addTab(in: created.path, kind: agent, start: agent.isAgent ? .new(sessionID: UUID()) : nil)
    }

    /// Starts the agent in the shell pane that waited for it, or in a new tab.
    func startAgent(at path: URL, agent: AgentKind, replacing shellPaneID: UUID?) {
        if agent.isAgent, let pane = setups.shellPane(shellPaneID), let tab = tab(of: pane) {
            let task = creations.agentTasks.removeValue(forKey: PathKey.normalized(path))
            // A task kept for an earlier workspace at this path is not this one's.
            if let task, task.workspace === workspace(of: tab) {
                pane.kind = agent
                launch(pane, start: task.start)
            } else {
                restart(pane)
            }
            activate(tab)
            workspace(of: tab).lastAgent = agent
        } else {
            startAgent(in: path, agent: agent)
        }
    }

    /// Tries again after a failed creation: a typed branch gets the suggested name, `ws-N` the next free one.
    package func retryWorkspaceWithSuggestedName() async {
        guard let error = creations.error else { return }
        var request = error.request
        if request.branchName != nil { request.branchName = error.suggestedName }
        creations.error = nil
        await newWorkspace(request)
    }

    /// Tries the failed creation again as it was asked, for a refusal the name did not cause.
    package func retryWorkspace() async {
        guard let error = creations.error else { return }
        creations.error = nil
        await newWorkspace(error.request)
    }

    /// Closes the "needs a first commit" dialog without committing.
    package func cancelFirstCommit() {
        if case .firstCommit = dialog { dialog = nil }
    }

    /// Continues the pending New workspace after the first commit was made.
    package func firstCommitDone() async {
        guard case .firstCommit(_, let request) = dialog else { return }
        dialog = nil
        await refreshRepository()
        guard case .git(hasCommits: true) = repository else { return }
        await newWorkspace(request)
    }

    /// The name the next workspace gets when none is typed: the next free `ws-N`.
    package func suggestedWorkspaceName() async -> String {
        do {
            let layout = try await services.worktrees.layout(
                for: project.root,
                settings: app?.settings ?? Settings()
            )
            return try await services.worktrees.nextFreeName(
                in: project.root,
                layout: layout,
                excluding: creations.reservedNames
            )
        } catch {
            Self.log.error("Next workspace name failed", error: error)
            return nameAboveListed
        }
    }

    /// A `ws-N` above every listed and promised one: the placeholder when the machine gave none.
    var nameAboveListed: String {
        let names = workspaces.map(\.folderName) + creations.reservedNames
        return WorkspaceEnvironment.name(above: names.compactMap(WorkspaceEnvironment.number(of:)))
    }

    /// The folder new workspaces go to inside the project, which may not be made yet.
    package var workspacesFolder: URL {
        project.root.appending(
            path: app?.settings.inRepositoryWorktreesFolder ?? Settings.inRepositoryDefaultWorktreesFolder,
            directoryHint: .isDirectory
        )
    }

    /// The branch type of the project's last new workspace, `nil` before the first or when it had none.
    package var lastBranchType: String? {
        app?.preferences(for: project.root).lastBranchType
    }

    /// Changes what is kept about the project, starting from the saved entry.
    ///
    /// The live workspace list may be incomplete (a failed refresh, another workspaces folder), so
    /// the entry is never rebuilt from it.
    func updatePreferences(_ change: (inout ProjectPreferences) -> Void) {
        guard let app else { return }
        var entry = app.preferences(for: project.root)
        change(&entry)
        app.remember(entry)
    }

    /// True when a workspace already uses `name` as its folder or its display name.
    package func isWorkspaceNameTaken(_ name: String) -> Bool {
        workspaces.contains { $0.folderName == name || $0.name == name }
    }

    /// Reports files that were not copied; a failed setup shows as the strip under the workspace's tab.
    func reportProblems(of created: CreatedWorkspace) {
        guard !created.failedCopies.isEmpty else { return }
        notice = .failure(
            title: "\(created.workspace.name) created with problems",
            detail: "Not copied: " + created.failedCopies.map(\.path).joined(separator: ", ")
        )
    }
}
