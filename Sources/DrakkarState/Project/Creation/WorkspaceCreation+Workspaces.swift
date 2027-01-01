import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation

/// How one request to ``WorkspaceCreation/createWorkspace(_:turn:onAdded:)`` ended.
package typealias WorkspaceCreationResult = Result<WorkspaceModel, WorkspaceCreationFailure>

extension WorkspaceCreation {
    /// Creates a workspace from the main branch and opens its tab (⌘N, "+ New workspace").
    ///
    /// Works as ``createWorkspace(_:)`` and shows what went wrong: without commits the "needs a first
    /// commit" dialog opens, in a project never set up "Set up workspaces for …?" asks first
    /// (``StoreServices/asksFirstWorkspaceSetup``), a refused creation replaces its "creating…" row
    /// with an error card, a branch or name problem shows as a notice. In a folder of several repositories
    /// it takes the projects of `request.projects` (``newGroupWorkspace(_:)``).
    ///
    /// - Parameter request: Branch, base and what starts in the new tab.
    package func newWorkspace(_ request: NewWorkspaceRequest) async {
        await makeWorkspace(request)
    }

    /// Creates a workspace as ``newWorkspace(_:)`` does and returns how it went.
    ///
    /// - Parameter request: Branch, base and what starts in the new tab.
    /// - Returns: How the creation ended; `nil` when nothing was tried, or a dialog asks first.
    @discardableResult
    func makeWorkspace(_ request: NewWorkspaceRequest) async -> WorkspaceCreationResult? {
        guard case .git(let hasCommits) = model.repository else {
            return await newWorkspaceOfSeveral(request)
        }
        guard hasCommits else {
            delegate?.dialog = .firstCommit(agent: request.agent, request: request)
            return nil
        }
        if await asksWorkspaceSetup(before: request) { return nil }
        error = nil
        let result = await createWorkspace(request)
        guard case .failure(let failure) = result else { return result }
        switch failure {
        case .notARepository:
            break
        case .needsFirstCommit:
            delegate?.dialog = .firstCommit(agent: request.agent, request: request)
        case .branchName(let problem):
            delegate?.notice = .failure(title: "Workspace not created", detail: problem.message)
        case .unavailable, .notAProject:
            delegate?.notice = .failure(title: "Workspace not created", detail: failure.message)
        case .refused(let card):
            error = card
        }
        return result
    }

    /// Creates a workspace of a folder of several repositories; nothing in a folder without any.
    private func newWorkspaceOfSeveral(_ request: NewWorkspaceRequest) async -> WorkspaceCreationResult? {
        guard case .multiRepo = model.repository else { return nil }
        error = nil
        return await newGroupWorkspace(request)
    }

    /// Creates a workspace with the defaults for `agent`.
    package func newWorkspace(agent: AgentKind) async {
        await newWorkspace(NewWorkspaceRequest(agent: agent))
    }

    /// Creates several workspaces at once and returns how each request ended, in the order given.
    ///
    /// Each runs as ``createWorkspace(_:turn:onAdded:)`` does: names and branches are reserved up front, the `ws-N`
    /// in the order given, git adds the worktrees one after another, copies and setups run side by side.
    ///
    /// - Parameter requests: One per workspace.
    /// - Returns: The new workspace or why it was not made, one per request.
    package func createWorkspaces(
        _ requests: [NewWorkspaceRequest]
    ) async -> [WorkspaceCreationResult] {
        let turns = NameTurns()
        return await withTaskGroup(of: (Int, WorkspaceCreationResult).self) { group in
            for (index, request) in requests.enumerated() {
                group.addTask { [self] in (index, await createWorkspace(request, turn: turns.turn(index))) }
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
    ///   - turn: Its place in a batch, whose `ws-N` go in the order of its requests.
    ///   - onAdded: Called with the workspace once its worktree is added, while files are still
    ///     copied and the setup runs; it may come after the creation has returned.
    /// - Returns: The new workspace, or why none was made; a refused one leaves nothing behind.
    package func createWorkspace(
        _ request: NewWorkspaceRequest,
        turn: NameTurn? = nil,
        onAdded: (@MainActor @Sendable (Workspace) -> Void)? = nil
    ) async -> WorkspaceCreationResult {
        defer { turn?.pass() }
        if let refusal = creationRefusal(of: request) { return .failure(refusal) }
        let branch = WorkspaceCreation.branch(for: request)
        // Before the first await: a creation alongside that names the same branch is refused here.
        if let branch, !reserve(branch: branch) { return .failure(.branchName(.taken(branch))) }
        let pending = self.pending(for: request)
        self.pending.append(pending)
        var reservedName: String?
        defer { finish(pending.id, branch: branch, name: reservedName) }
        if let problem = await branchNameProblem(type: request.branchType, name: request.branchName) {
            return .failure(.branchName(problem))
        }
        updatePreferences { $0.lastBranchType = request.branchType }
        let root = model.project.root
        let layout: WorktreeLayout
        do {
            layout = try await services.worktrees.layout(for: root, settings: app?.settings ?? Settings())
            await turn?.wait()
            reservedName = try await reserveName { [self] held in
                try await services.worktrees.nextFreeName(in: root, layout: layout, excluding: held)
            }
            turn?.pass()
        } catch {
            return .failure(.unavailable(ErrorText.of(error)))
        }
        guard let name = reservedName else { return .failure(.unavailable("No free workspace name.")) }
        nameRow(pending.id, as: name)
        let options = WorkspaceOptions(
            name: name,
            base: request.base ?? model.main.branch ?? "HEAD",
            branch: branch,
            parent: request.parent,
            parentBranch: request.parentBranch,
            task: request.task,
            createdBy: request.createdBy,
            paneID: request.requester.pane,
            sessionID: request.requester.session
        )
        let preferences = app?.preferencesApp.preferences(for: root) ?? ProjectPreferences(root: root)
        let reports = CreationReports(
            progress: { [weak self] copied in
                Task { @MainActor in self?.noteCopyProgress(copied, of: pending.id) }
            },
            added: Self.hop { [weak self] workspace in
                self?.noteAdded(
                    at: workspace.path,
                    workspaceID: workspace.markerID,
                    of: pending.id,
                    for: request
                )
                onAdded?(workspace)
            },
            setupStarted: { [weak self] command in
                Task { @MainActor in self?.noteSetupStarted(command, of: pending.id) }
            }
        )
        let worktrees = services.worktrees
        let creation = Task {
            try await worktrees.create(options, in: root, layout: layout, preferences: preferences, reports: reports)
        }
        tasks[pending.id] = creation
        defer { tasks[pending.id] = nil }
        let created: CreatedWorkspace
        do {
            created = try await withTaskCancellationHandler {
                try await creation.value
            } onCancel: {
                creation.cancel()
            }
        } catch {
            let card = Self.creationError(error, name: name, agent: request.agent, request: request)
            return .failure(.refused(card))
        }
        return .success(adoptNew(created, request: request, pending: pending.id))
    }

    /// Why `request` cannot start at all, `nil` when it can.
    private func creationRefusal(of request: NewWorkspaceRequest) -> WorkspaceCreationFailure? {
        guard case .git(let hasCommits) = model.repository else { return .notARepository }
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
        delegate?.forgetEarlierWorkspace(at: created.workspace.path)
        let workspace = adopt(created.workspace, origin: Self.origin(of: request), ports: created.ports)
        delegate?.followRequesterSession(of: workspace)
        delegate?.linkBacklogTask(of: request, to: workspace)
        self.pending.removeAll { $0.id == pending }
        reportProblems(of: created)
        if request.setupTrial {
            // A trial starts no agent and asks nothing: its run answers `try_workspace_setup`.
            if let run = created.setupRun {
                services.workspaceRuns.record(run, as: .setup, in: PathKey.normalized(created.workspace.path))
            }
            watch.scheduleRefresh()
            return workspace
        }
        holdTask(of: request, for: workspace)
        setups.finishSetup(
            created.setup,
            run: created.setupRun,
            in: created.workspace.path,
            agent: agent,
            agentRuns: false
        )
        setups.noteSharedDatabase(in: created.workspace.path, agent: agent)
        watch.scheduleRefresh()
        return workspace
    }

    /// Lists a workspace just made in the project; its model alone once the project is gone.
    func adopt(_ created: Workspace, origin: WorkspaceOrigin, ports: PortBlock?) -> WorkspaceModel {
        delegate?.adoptCreated(created, origin: origin, ports: ports)
            ?? WorkspaceModel(path: created.path, isMain: false, branch: created.branch, folderName: created.name)
    }

    /// Tries again after a failed creation: a typed branch gets the suggested name, `ws-N` the next free one.
    package func retryWorkspaceWithSuggestedName() async {
        guard let failed = error else { return }
        var request = failed.request
        if request.branchName != nil { request.branchName = failed.suggestedName }
        error = nil
        await newWorkspace(request)
    }

    /// Tries the failed creation again as it was asked, for a refusal the name did not cause.
    package func retryWorkspace() async {
        guard let failed = error else { return }
        error = nil
        await newWorkspace(failed.request)
    }

    /// Closes the "needs a first commit" dialog without committing.
    package func cancelFirstCommit() {
        if case .firstCommit = delegate?.dialog { delegate?.dialog = nil }
    }

    /// Continues the pending New workspace after the first commit was made.
    package func firstCommitDone() async {
        guard case .firstCommit(_, let request) = delegate?.dialog else { return }
        delegate?.dialog = nil
        await delegate?.refreshRepository()
        guard case .git(hasCommits: true) = model.repository else { return }
        await newWorkspace(request)
    }

    /// The name the next workspace gets when none is typed: the next free `ws-N`.
    package func suggestedWorkspaceName() async -> String {
        do {
            let layout = try await services.worktrees.layout(
                for: model.project.root,
                settings: app?.settings ?? Settings()
            )
            return try await services.worktrees.nextFreeName(
                in: model.project.root,
                layout: layout,
                excluding: reservedNames
            )
        } catch {
            Self.log.error("Next workspace name failed", error: error)
            return nameAboveListed
        }
    }

    /// A `ws-N` above every listed and promised one: the placeholder when the machine gave none.
    var nameAboveListed: String {
        let names = model.workspaces.map(\.folderName) + reservedNames
        return WorkspaceEnvironment.name(above: names.compactMap(WorkspaceEnvironment.number(of:)))
    }

    /// The branch type of the project's last new workspace, `nil` before the first or when it had none.
    package var lastBranchType: String? {
        app?.preferencesApp.preferences(for: model.project.root).lastBranchType
    }

    /// Changes what is kept about the project, starting from the saved entry.
    ///
    /// The live workspace list may be incomplete (a failed refresh, another workspaces folder), so
    /// the entry is never rebuilt from it.
    func updatePreferences(_ change: (inout ProjectPreferences) -> Void) {
        guard let app else { return }
        var entry = app.preferencesApp.preferences(for: model.project.root)
        change(&entry)
        app.preferencesApp.remember(entry)
    }

    /// True when a workspace already uses `name` as its folder or its display name.
    package func isWorkspaceNameTaken(_ name: String) -> Bool {
        model.workspaces.contains { $0.folderName == name || $0.name == name }
    }

    /// Reports files that were not copied; a failed setup shows as the strip under the workspace's tab.
    func reportProblems(of created: CreatedWorkspace) {
        guard !created.failedCopies.isEmpty else { return }
        delegate?.notice = .failure(
            title: "\(created.workspace.name) created with problems",
            detail: "Not copied: " + created.failedCopies.map(\.path).joined(separator: ", ")
        )
    }
}
