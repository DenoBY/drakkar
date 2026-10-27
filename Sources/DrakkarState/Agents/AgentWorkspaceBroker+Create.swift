import DrakkarCore
import DrakkarServices
import Foundation

extension AgentWorkspaceBroker {
    static let creationOff = "Creating workspaces is turned off in Drakkar Settings."

    /// How long a finished call is kept, so the same call repeated gets its workspaces back.
    static let retryWindow = Duration.seconds(600)

    /// `create_workspaces`: one child workspace of the caller's per task, all at once.
    ///
    /// Answers as soon as every task's worktree is added (or its creation failed), long before a slow
    /// setup ends: those tasks report `setting_up` or `waiting_for_setup_approval`, and their copies,
    /// setups and agents go on in the project. The same call from the same agent while it runs, or
    /// within ``retryWindow`` after, gets the same workspaces with their current status instead of new
    /// ones: a retry after a dropped connection makes no duplicates.
    ///
    /// The text is a JSON array with one object per task, in the order given; a line after it explains
    /// the statuses still in progress, when the caller's folder holds uncommitted changes a line says
    /// the new workspaces start without them, and in a project never set up a line says what they did
    /// not get.
    func createWorkspaces(_ arguments: [String: LSPAny], for info: AgentInfo, agentID: String) async -> MCPToolResult {
        guard app?.settings.agentsCanCreateWorkspaces ?? false else { return .error(Self.creationOff) }
        let tasks: [WorkspaceTaskArguments]
        let rootProjects = Self.rootProjects(of: info.project)
        switch WorkspaceTaskArguments.parse(arguments, rootProjects: rootProjects) {
        case .success(let parsed): tasks = parsed
        case .failure(let error): return .error(error.message)
        }
        let project = info.project
        let asked = tasks.map(Self.request(from:))
        let key = CreationCall.Key(agentID: agentID, parent: ObjectIdentifier(info.workspace), requests: asked)
        forgetOldCreationCalls()
        let call: CreationCall
        if let earlier = creationCalls[key] {
            call = earlier
        } else {
            // Kept before the first await: the same call arriving meanwhile joins this one.
            call = CreationCall(count: asked.count)
            creationCalls[key] = call
            var requests: [ChildWorkspaceRequest] = []
            for request in asked {
                requests.append(await Self.resolvingMain(request, in: project))
            }
            let fromParent = tasks.contains { $0.base == .parent }
            call.leftBehind = fromParent ? await uncommittedNote(of: info.workspace, in: project) : nil
            // Kept in the markers: the caller waits for its children once its turn is over.
            let requester = AgentRequester(pane: agentID, session: info.pane.sessionID)
            call.start(
                project: project,
                parent: info.workspace,
                requests: requests,
                asker: info.tab,
                requester: requester
            )
        }
        await call.answer()
        let states = call.states
        let entries = states.map { entry(of: $0, caller: project) }
        var text = Self.text(of: .array(entries))
        let made = states.contains(where: \.isMade)
        // By what the entries say: a creation the call still follows may have ended since, and shows `created`.
        let inProgress: Set<LSPAny> = ["setting_up", "waiting_for_setup_approval"]
        if entries.contains(where: { $0["status"].map(inProgress.contains) == true }) {
            text += "\n" + Self.inProgressNote
        }
        if made { text += "\n" + Self.reportsNote }
        if made, let leftBehind = call.leftBehind { text += "\n" + leftBehind }
        if made, let notSetUp = await notSetUpNote(in: project, made: entries, by: info.agent) {
            text += "\n" + notSetUp
        }
        return MCPToolResult(text: text, isError: !made)
    }

    /// The line that says the workspaces of `project` are not set up and what they did not get, `nil`
    /// when they are set up; the first time while Drakkar runs, the project's window offers to set them up.
    private func notSetUpNote(in project: ProjectStore, made entries: [LSPAny], by agent: AgentKind) async -> String? {
        guard !project.isWorkspaceSetUp else { return nil }
        let notCopied = await project.services.workspaceFiles.notCopied(
            in: project.project.root,
            copy: project.workspaceSettings().copy
        )
        let made = entries.compactMap { $0["workspace"]?.stringValue }
        app?.showNotSetUp(project, agent: agent, made: made, notCopied: notCopied)
        let missing = notCopied.isEmpty ? "" : "; not copied: \(NotCopiedEntry.list(notCopied))"
        return "Workspaces of \(project.project.name) aren't set up: "
            + "they get only the branch and synced files\(missing). "
            + "The user sets them up in Drakkar's Workspace settings, or asks you to with save_workspace_settings."
    }

    /// The line that tells the caller its workspaces report back by themselves.
    static let reportsNote =
        "Their agents' final reports come to you by themselves after you end your turn; you need not poll "
        + "workspace_status for them."

    private static let inProgressNote =
        "setting_up: the worktree exists and its files are copied or its setup runs; its agent starts when that "
        + "ends. waiting_for_setup_approval: the user is asked to approve the setup first. "
        + "workspace_status tells how each one gets on."

    /// Drops the calls that ended longer than ``retryWindow`` ago, and those that ended with no
    /// workspace made: a retry after a passing failure, such as git's `index.lock`, tries again.
    private func forgetOldCreationCalls() {
        let now = ContinuousClock.now
        creationCalls = creationCalls.filter { _, call in
            guard let ended = call.endedAt else { return true }
            return now - ended < Self.retryWindow && call.states.contains(where: \.isMade)
        }
    }

    private static func request(from task: WorkspaceTaskArguments) -> ChildWorkspaceRequest {
        ChildWorkspaceRequest(
            task: task.task,
            name: task.name,
            type: task.type,
            base: base(task.base),
            alsoIn: task.alsoIn,
            repos: task.repos,
            projects: task.projects.map { ChildWorkspaceProject(name: $0.name, base: base($0.base)) }
        )
    }

    private static func base(_ base: WorkspaceTaskArguments.Base) -> ChildWorkspaceBase {
        switch base {
        case .parent: .parent
        case .main: .main
        case .ref(let ref): .ref(ref)
        }
    }

    /// Returns the request with a base that means the main folder read as `@main`.
    ///
    /// The main folder's branch by name is `@main`, so each half of a linked parent starts from its own
    /// main folder rather than one half from a branch the other may not have. A plain `main` is `@main`
    /// too while no branch `main` exists, as before `@main` was a keyword.
    private static func resolvingMain(_ request: ChildWorkspaceRequest, in project: ProjectStore) async
        -> ChildWorkspaceRequest
    {
        var resolved = request
        resolved.base = await resolvingMain(request.base, in: project)
        // In a folder of several repositories, each project by its own main checkout.
        let stores = projectStores(of: project)
        for index in resolved.projects.indices {
            guard let store = stores.first(where: { $0.project.name == resolved.projects[index].name })?.store
            else { continue }
            resolved.projects[index].base = await resolvingMain(resolved.projects[index].base, in: store)
        }
        return resolved
    }

    /// Returns `base` as `.main` when it names the main folder's branch of `project`.
    private static func resolvingMain(_ base: ChildWorkspaceBase, in project: ProjectStore) async -> ChildWorkspaceBase
    {
        guard case .ref(let ref) = base else { return base }
        if ref == project.main.branch { return .main }
        guard ref == "main", project.repository.isGit else { return base }
        do {
            return try await project.services.git.branchExists(ref, in: project.project.root) ? base : .main
        } catch {
            // git cannot tell: the name stays a ref, and adding the worktree says what is wrong with it.
            return base
        }
    }

    /// One task's object: `{workspace, branch, path, status, project?, linked?}`, `workspace` being its
    /// name in the tools, or
    /// `{status: failed, error}`.
    private func entry(of state: CreationCall.State, caller: ProjectStore) -> LSPAny {
        switch state {
        case .added(let added):
            let key = PathKey.normalized(added.path)
            // Its creation may have ended since: the row is there, the call has not heard yet.
            let made = added.project.workspaces.first { PathKey.normalized($0.path) == key }
            let status =
                made.map { Self.status(of: $0, stage: added.project.agentStage(of: $0), in: added.project) }
                ?? (added.waitsForApproval ? "waiting_for_setup_approval" : "setting_up")
            var object: [String: LSPAny] = [
                "workspace": .string(added.name),
                "branch": .string(added.branch),
                "path": .string(WorkspaceEnvironment.path(of: added.path)),
                "status": .string(status),
            ]
            if added.project !== caller { object["project"] = .string(added.project.project.name) }
            if !added.linkedPaths.isEmpty {
                object["linked"] = .array(added.linkedPaths.map { .string(WorkspaceEnvironment.path(of: $0)) })
            }
            return .object(object)
        case .finished(.failure(let failure)):
            return ["status": "failed", "error": .string(failure.message)]
        case .finished(.success(let child)):
            // By path: a refresh may list the child with a new model.
            let key = PathKey.normalized(child.workspace.path)
            let listed = app?.allStores.lazy.compactMap { store in
                store.workspaces.first { PathKey.normalized($0.path) == key }.map { (store: store, workspace: $0) }
            }.first
            let store = listed?.store
            var object: [String: LSPAny] = [
                "workspace": .string(listed.map { $0.store.toolName(of: $0.workspace) } ?? child.name),
                "branch": .string(child.branch),
                "path": .string(WorkspaceEnvironment.path(of: child.workspace.path)),
                // A repeated call may come after the user deleted it, or Drakkar removed it as merged.
                "status": .string(
                    listed.map {
                        Self.status(of: $0.workspace, stage: $0.store.agentStage(of: $0.workspace), in: $0.store)
                    }
                        ?? "removed"
                ),
            ]
            // A task for only the other repository of a linked parent is made in that project.
            if let store, store !== caller { object["project"] = .string(store.project.name) }
            if !child.linkedPaths.isEmpty {
                object["linked"] = .array(child.linkedPaths.map { .string(WorkspaceEnvironment.path(of: $0)) })
            }
            return .object(object)
        }
    }

    /// `created`, `setting_up`, `waiting_for_setup_approval`, `setup_failed` or `setup_stopped`, as the
    /// workspace is now: a repeated call may come long after the child was made.
    private static func status(
        of workspace: WorkspaceModel,
        stage: ChildWorkspaceStage,
        in store: ProjectStore
    ) -> String {
        switch stage {
        case .waitingForSetupApproval: return "waiting_for_setup_approval"
        case .setupFailed: return "setup_failed"
        case .setupStopped: return "setup_stopped"
        case .agentStarted:
            switch store.setupStatus(at: workspace.path) {
            case .skipped(let setup) where setup.isRunning: return "setting_up"
            case .failed(let failure) where failure.isRunning: return "setting_up"
            default: return "created"
            }
        }
    }

    /// The line that says the new workspaces leave the uncommitted changes of `parent` behind, `nil`
    /// when it has none or git cannot tell.
    private func uncommittedNote(of parent: WorkspaceModel, in project: ProjectStore) async -> String? {
        let inside = project.inventory.map { project.nested(in: $0, of: parent.path) } ?? []
        guard let status = try? await project.services.git.status(in: parent.path).excluding(nested: inside),
            !status.changes.isEmpty, let head = status.head
        else { return nil }
        let paths = status.changes.map(\.path)
        let shown = paths.prefix(Self.listedFiles).joined(separator: ", ") + (paths.count > Self.listedFiles ? "…" : "")
        let files = paths.count == 1 ? "1 file" : "\(paths.count) files"
        return "\(project.toolName(of: parent)) had uncommitted changes in \(files) (\(shown)); new workspaces start "
            + "from commit \(head.prefix(7)) and don't include them."
    }

    private static let listedFiles = 3
}
