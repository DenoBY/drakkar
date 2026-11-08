import DrakkarModel
import DrakkarServices
import Foundation

extension WorkspaceSettingsToolBroker {
    /// `run_workspace_setup`: Run again for an agent, in one workspace of the caller's project; with
    /// `full: true`, Run full setup.
    ///
    /// An agent in a workspace runs its own workspace's setup, the main checkout's agent that of any
    /// workspace of the project. Only a setup the user allowed runs: one waiting for Allow, skipped, not
    /// yet approved or whose `.drakkar/workspace/` scripts changed since is refused, not asked about (unless the
    /// scripts change between the check and the run: then "Run this setup?" asks, as on any run; a full
    /// setup is then only refused). The full setup runs only in a workspace whose setup ended well
    /// (``ProjectStore/fullSetupBlock(at:)``). The answer comes when the command ends, or after
    /// ``setupAnswerLimit`` with a line that it still runs.
    func runSetup(_ arguments: [String: JSONValue], for caller: Caller) async -> MCPToolResult {
        let asked: (full: Bool, project: String?)
        switch Self.runArguments(in: arguments) {
        case .success(let value): asked = value
        case .failure(let refusal): return .error(refusal.message)
        }
        let full = asked.full
        let project = caller.place
        let target: WorkspaceModel
        switch self.target(arguments["workspace"]?.stringValue, for: caller) {
        case .success(let found): target = found
        case .failure(let refusal): return .error(refusal.message)
        }
        if let group = project.workspaceGroup(of: target) {
            return await runGroupSetup(group, in: target, only: asked.project, full: full, of: project)
        }
        if case .failure(let refusal) = Self.projectStore(named: asked.project, in: project) {
            return .error(refusal.message)
        }
        return await runSetup(in: target, of: project, full: full)
    }

    /// Runs the setup, or the full setup with `full`, of `target`, a workspace of one repository.
    private func runSetup(in target: WorkspaceModel, of project: ProjectStore, full: Bool) async -> MCPToolResult {
        let id = project.toolName(of: target)
        if let refusal = Self.refusal(toRun: target, named: id, in: project, full: full) {
            return .error(refusal)
        }
        let started = full ? project.startFullSetup(in: target.path) : project.startSetupAgain(in: target.path)
        let name = full ? "full setup" : "setup"
        switch await wait(for: started) {
        case .ended(nil):
            return .error("\(id) went away while its \(name) ran.")
        case .ended(let run?) where full && run.result == .notApproved:
            return .error(Self.notAllowed(in: project))
        case .ended(let run?):
            var object = Self.facts(ofSetup: run)
            object["workspace"] = .string(id)
            if full { object["full_setup"] = true }
            return MCPToolResult(text: AgentWorkspaceBroker.text(of: .object(object)))
        case .stillRunning:
            return MCPToolResult(text: stillRunsNote(of: "\(id)'s \(name)"))
        }
    }

    /// The answer when a setup outlasted ``setupAnswerLimit``.
    private func stillRunsNote(of subject: String) -> String {
        let seconds = Int(setupAnswerLimit.components.seconds)
        return "\(subject) still runs after \(seconds) s; Drakkar shows it on the workspace's row. Call "
            + "workspace_settings once it ends for its outcome and output."
    }

    /// Runs `run_workspace_setup` in a workspace of several repositories.
    ///
    /// The setup, or the full setup, of each of its projects that has one, or only of the project `name`, each in its
    /// own folder by its own store, in the folder's order. The folder's own settings never run there: a root that is a
    /// repository is the workspace's folder, and a root without git has none.
    private func runGroupSetup(
        _ group: WorkspaceGroup,
        in workspace: WorkspaceModel,
        only name: String?,
        full: Bool,
        of folder: ProjectStore
    ) async -> MCPToolResult {
        let id = folder.toolName(of: workspace)
        let command = full ? "full setup" : "setup"
        let targets: [(target: GroupSetupTarget, model: WorkspaceModel)]
        switch Self.groupTargets(of: group, named: id, only: name, full: full, in: folder) {
        case .success(let found): targets = found
        case .failure(let refusal): return .error(refusal.message)
        }
        if let refusal = Self.groupRefusal(toRun: targets, in: workspace, named: id, of: folder, full: full) {
            return .error(refusal)
        }
        let projects = targets.map(\.target)
        let started =
            full
            ? folder.runGroupFullSetup(at: workspace.path, projects: projects)
            : folder.runGroupSetup(at: workspace.path, projects: projects)
        guard let runs = started else {
            return .error("\(id)'s setup or teardown is already running; call workspace_settings once it ends.")
        }
        switch await wait(for: runs) {
        case .ended(let runs):
            var object: [String: JSONValue] = [
                "workspace": .string(id), "projects": .array(runs.map { Self.facts(of: $0, full: full) }),
            ]
            if full { object["full_setup"] = true }
            return MCPToolResult(text: AgentWorkspaceBroker.text(of: .object(object)))
        case .stillRunning:
            let names = WorkspaceTaskArguments.list(targets.map(\.target.name))
            return MCPToolResult(text: stillRunsNote(of: "The \(command) of \(names) in \(id)"))
        }
    }

    /// Why the setups of `targets` in the workspace of several repositories `workspace` must not run now,
    /// `nil` when they may.
    private static func groupRefusal(
        toRun targets: [(target: GroupSetupTarget, model: WorkspaceModel)],
        in workspace: WorkspaceModel,
        named id: String,
        of folder: ProjectStore,
        full: Bool
    ) -> String? {
        if folder.isBeingCreated(workspace) { return "\(id) is still being created; its setup runs as part of that." }
        if folder.removingWorktrees.contains(PathKey.normalized(workspace.path)) {
            return "\(id) is being deleted, so its setup does not run."
        }
        if folder.groupSetup(at: workspace.path)?.phase == .running {
            return "\(id)'s setup is already running; call workspace_settings once it ends."
        }
        if folder.runsFullSetup(at: workspace.path) {
            return "\(id)'s full setup is already running; call workspace_settings once it ends."
        }
        if folder.waitsForApproval(workspace.path) {
            return "Not run: \(id)'s setup is waiting for the user's answer to Run this setup? in Drakkar."
        }
        for (target, model) in targets {
            let named = "\(target.name) in \(id)"
            if let refusal = refusal(toRun: model, named: named, in: target.store, full: full) { return refusal }
        }
        return nil
    }

    /// One project's run of a workspace of several repositories, for the agent.
    private static func facts(of entry: GroupSetupRun, full: Bool) -> JSONValue {
        guard let run = entry.run else {
            return ["project": .string(entry.project), "result": "did not run: its worktree went away"]
        }
        if full, run.result == .notApproved {
            return [
                "project": .string(entry.project),
                "result": "did not run: not allowed as they are; workspace_settings says how the user allows them",
            ]
        }
        var object = facts(ofSetup: run)
        object["project"] = .string(entry.project)
        return .object(object)
    }

    /// The projects of `group` whose setup, or full setup with `full`, runs: each with its store, worktree and
    /// row, in the folder's order; only the project `name` with one.
    private static func groupTargets(
        of group: WorkspaceGroup,
        named id: String,
        only name: String?,
        full: Bool,
        in folder: ProjectStore
    ) -> Result<[(target: GroupSetupTarget, model: WorkspaceModel)], Refusal> {
        let command = full ? "full setup" : "setup"
        let projects = folder.repository.projects.filter { !$0.isRoot && group.member(of: $0.path) != nil }
        var chosen = projects
        if let name {
            guard
                let root = folder.repository.projects.first(where: {
                    $0.name.caseInsensitiveCompare(name) == .orderedSame
                })
            else { return .failure(Refusal(message: unknownProject(name, in: folder))) }
            if root.isRoot {
                return .failure(
                    Refusal(
                        message: "\(root.name) is the folder itself: its worktree is \(id)'s folder, where no "
                            + "\(command) runs. Name one of \(id)'s projects: "
                            + "\(WorkspaceTaskArguments.list(projects.map(\.name)))."
                    )
                )
            }
            guard group.member(of: root.path) != nil else {
                return .failure(
                    Refusal(
                        message: "\(root.name) is not in \(id); its projects are "
                            + "\(WorkspaceTaskArguments.list(projects.map(\.name))). "
                            + "\(DrakkarMCPTools.addWorkspaceProject) adds it."
                    )
                )
            }
            chosen = [root]
        }
        var targets: [(target: GroupSetupTarget, model: WorkspaceModel)] = []
        for root in chosen {
            guard let store = folder.projectStore(at: root.path), let member = group.member(of: root.path),
                let model = store.workspace(at: member.worktree)
            else {
                return .failure(
                    Refusal(message: "Drakkar is still reading \(root.name) in \(id); try again in a moment.")
                )
            }
            let settings = store.workspaceSettings()
            // Without a name, a project with nothing to run is left out; named, its refusal says so.
            if name == nil, (full ? settings.fullSetup : settings.setup) == nil { continue }
            targets.append((GroupSetupTarget(name: root.name, store: store, worktree: member.worktree), model))
        }
        guard !targets.isEmpty else {
            return .failure(
                Refusal(message: "No project of \(id) has a \(command) command, so there is nothing to run.")
            )
        }
        return .success(targets)
    }

    /// Why the full setup must not run in `workspace` now, beyond what stops any setup there; `nil` when
    /// it may.
    private static func refusal(toRunFull workspace: WorkspaceModel, named id: String, in project: ProjectStore)
        -> String?
    {
        switch project.fullSetupBlock(at: workspace.path) {
        case .setupRunning:
            "\(id)'s setup has not ended yet; the full setup runs only once it passed."
        case .setupFailed:
            "\(id)'s setup failed, so its full setup does not run: it brings only a ready workspace to the full "
                + "one. Fix the setup first (workspace_settings shows its output)."
        case .setupStopped:
            "\(id)'s setup was stopped by the user, so its full setup does not run: it brings only a ready "
                + "workspace to the full one."
        case .setupSkipped:
            "\(id)'s setup did not run (skipped), so its full setup does not run: it brings only a ready "
                + "workspace to the full one."
        // Refused as for any setup, in the same words.
        case .creating, .deleting, .running, nil:
            nil
        }
    }

    /// Whether `arguments` ask for the full setup, and the project they name, or what is wrong with them.
    private static func runArguments(
        in arguments: [String: JSONValue]
    ) -> Result<(full: Bool, project: String?), Refusal> {
        let known: Set = ["workspace", "full", "project"]
        if let unknown = arguments.keys.sorted().first(where: { !known.contains($0) }) {
            return .failure(
                Refusal(
                    message: "`\(unknown)` is not an argument: pass workspace, or nothing for your own workspace, "
                        + "full and project."
                )
            )
        }
        if let value = arguments["workspace"], !value.isNull, value.stringValue == nil {
            return .failure(
                Refusal(message: "`workspace` must be a string: a workspace's name as list_workspaces gives it.")
            )
        }
        let project: String?
        switch WorkspaceSettingsArguments.project(arguments["project"]) {
        case .success(let name): project = name
        case .failure(let error): return .failure(Refusal(message: error.message))
        }
        guard let value = arguments["full"], !value.isNull else { return .success((false, project)) }
        guard case .bool(let full) = value else {
            return .failure(Refusal(message: "`full` must be true or false: true runs the project's full setup."))
        }
        return .success((full, project))
    }

    /// Why an agent cannot use a workspace, in one sentence.
    struct Refusal: Error {
        let message: String
    }

    /// Why `caller` may not do `action`, such as `run a workspace's setup`, to workspaces' setups.
    ///
    /// It runs in an agent's copy or another worktree, not in the main checkout or a listed workspace;
    /// `nil` when it may.
    static func unlisted(_ caller: Caller, cannot action: String) -> Refusal? {
        let project = caller.place
        let own = project.workspace(of: caller.tab)
        // `workspace(of:)` falls back to main for a tab in no listed workspace: such a caller is neither.
        let ownKey = PathKey.normalized(caller.tab.workspacePath)
        let isListed =
            own.isMain
            ? ownKey == PathKey.normalized(project.main.path)
            : project.workspaces.contains { $0 === own } && ownKey == PathKey.normalized(own.path)
        guard !isListed else { return nil }
        return Refusal(
            message: "This agent runs in \(WorkspaceEnvironment.path(of: caller.tab.workspacePath)), which is not a "
                + "workspace of \(project.project.name) (an agent's copy or another worktree): it cannot \(action)."
        )
    }

    /// The workspace `name` names, the caller's own without one, if the caller may run its setup.
    private func target(_ name: String?, for caller: Caller) -> Result<WorkspaceModel, Refusal> {
        let project = caller.place
        let own = project.workspace(of: caller.tab)
        if let refusal = Self.unlisted(caller, cannot: "run a workspace's setup") { return .failure(refusal) }
        let name = name?.trimmingCharacters(in: .whitespaces) ?? ""
        let target: WorkspaceModel
        if name.isEmpty {
            guard !own.isMain else {
                return .failure(
                    Refusal(
                        message: "`workspace` is required in the main checkout: a workspace's name as "
                            + "list_workspaces gives it."
                    )
                )
            }
            target = own
        } else {
            switch workspaces.lookUp(name, in: project) {
            case .found(let found): target = found
            case .ambiguous(let named):
                return .failure(Refusal(message: AgentWorkspaceBroker.ambiguity(of: name, among: named, in: project)))
            case .missing: return .failure(Refusal(message: Self.notFound(name, in: project)))
            }
        }
        guard !target.isMain else {
            return .failure(
                Refusal(
                    message: "main is the project's main checkout: setup runs only in workspaces. Name a workspace."
                )
            )
        }
        guard project.workspaces.contains(where: { $0 === target }) else {
            return .failure(Refusal(message: Self.notFound(name, in: project)))
        }
        guard own.isMain || target === own else {
            let ownID = project.toolName(of: own)
            return .failure(
                Refusal(
                    message: "Only the agent in the main checkout runs the setup of other workspaces; from \(ownID) "
                        + "you may run only \(ownID)'s."
                )
            )
        }
        return .success(target)
    }

    private static func notFound(_ name: String, in project: ProjectStore) -> String {
        let copies = project.agentWorktrees.values.joined()
        if copies.contains(where: { $0.folderName.caseInsensitiveCompare(name) == .orderedSame }) {
            return "\(name) is an agent's copy: agent copies get the copy list but never run setup."
        }
        if project.creatingWorkspaces.contains(where: {
            ProjectStore.toolName(of: $0).caseInsensitiveCompare(name) == .orderedSame
        }) {
            return "\(name) is still being created; its setup runs as part of that."
        }
        return AgentWorkspaceBroker.notFound(name, in: project)
    }

    /// Why the setup, or the full setup with `full`, must not run in `workspace` now, `nil` when it may.
    static func refusal(
        toRun workspace: WorkspaceModel,
        named id: String,
        in project: ProjectStore,
        full: Bool
    ) -> String? {
        if project.isBeingCreated(workspace) {
            return "\(id) is still being created; its setup runs as part of that."
        }
        if project.removingWorktrees.contains(PathKey.normalized(workspace.path)) {
            return "\(id) is being deleted, so its setup does not run."
        }
        if project.runsFullSetup(at: workspace.path) {
            return "\(id)'s full setup is already running; call workspace_settings once it ends."
        }
        if project.runsCommand(at: workspace.path) {
            return "\(id)'s setup or teardown is already running; call workspace_settings once it ends."
        }
        if project.waitsForApproval(workspace.path) {
            return "Not run: \(id)'s setup is waiting for the user's answer to Run this setup? in Drakkar."
        }
        let settings = project.workspaceSettings()
        guard (full ? settings.fullSetup : settings.setup) != nil else {
            let command = full ? "full setup" : "setup"
            return "\(project.project.name) has no \(command) command, so there is nothing to run."
        }
        if full, let refusal = refusal(toRunFull: workspace, named: id, in: project) { return refusal }
        // Only commands the user allowed run; asking is the user's to do, in Drakkar.
        if !settings.runsWithoutAsking { return notAllowed(in: project) }
        return nil
    }

    /// The refusal of commands of `project` that do not run without asking, with how the user allows them.
    static func notAllowed(in project: ProjectStore) -> String {
        "Not run: the commands are \(commandsState(of: project.workspaceSettings())). "
            + "Tell the user; Drakkar runs only commands the user allowed."
    }

    /// How waiting for a setup ended.
    enum SetupWait<Value: Sendable> {
        /// The setup ended with this value.
        case ended(Value)
        case stillRunning
    }

    /// Waits for `setup`, started before the first await so the workspace counts as running from the
    /// check on, at most ``setupAnswerLimit``; the setup goes on after that, as Run again's would.
    func wait<Value: Sendable>(for setup: Task<Value, Never>) async -> SetupWait<Value> {
        let limit = setupAnswerLimit
        let waiter = OnceWaiter<SetupWait<Value>>()
        return await withCheckedContinuation { continuation in
            waiter.continuation = continuation
            let timer = Task {
                try? await Task.sleep(for: limit)
                waiter.resume(.stillRunning)
            }
            Task {
                let value = await setup.value
                timer.cancel()
                waiter.resume(.ended(value))
            }
        }
    }
}

/// A continuation resumed once, by whichever of its resumers comes first.
@MainActor
private final class OnceWaiter<Value: Sendable> {
    var continuation: CheckedContinuation<Value, Never>?

    func resume(_ value: Value) {
        continuation?.resume(returning: value)
        continuation = nil
    }
}
