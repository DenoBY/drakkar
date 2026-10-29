import DrakkarCore
import DrakkarServices
import Foundation

/// A trial of `try_workspace_setup` while it runs, or ended with no call told its outcome yet.
struct SetupTrial {
    /// The trial, whose value is the answer.
    let task: Task<MCPToolResult, Never>
    /// The projects of a folder of several repositories it tries, in the folder's order; empty for one
    /// repository.
    let projects: [String]
    /// The project the call that started it named, `nil` for every project with a setup.
    let named: String?
}

/// What a trial makes and runs: the projects whose setup it tries, each with its store.
private struct TrialPlan {
    /// The project the workspace is made in: the folder's own in a folder of several repositories.
    let store: ProjectStore
    /// The projects of a folder of several repositories the workspace takes; empty for one repository.
    let projects: [(root: RootProject, store: ProjectStore)]
    /// The repositories whose branches the trial's name must be free in.
    let roots: [URL]
}

extension WorkspaceSettingsToolBroker {
    /// The prefix of a trial workspace's name, numbered from 1: `setup-trial-1`.
    static let trialPrefix = "setup-trial-"
    /// The type of a trial's branch, `test/setup-trial-1`: the workspace goes by the name after it.
    static let trialBranchType = "test"

    /// `try_workspace_setup`: makes a trial workspace `setup-trial-N` without an agent, runs its setup and
    /// deletes it as Delete does, and answers how the setup and the Delete went.
    ///
    /// One trial runs per project at a time: a call while one runs, or after one whose outcome no call told
    /// yet, waits for that one and starts none; when that one tried other projects of a folder, the answer
    /// says the ones asked for were not tried. In a folder of several repositories the trial takes every
    /// project with a setup, or the one `project` names. Commands waiting for the user's Allow, or not
    /// approved, are refused before anything is made, and so is a caller in an agent's copy or another
    /// worktree, as for `run_workspace_setup`.
    func trySetup(_ arguments: [String: LSPAny], for caller: Caller, agentID: String) async -> MCPToolResult {
        if let unknown = arguments.keys.sorted().first(where: { $0 != "project" }) {
            return .error(
                "`\(unknown)` is not an argument: \(WorkspaceSettingsMCPTools.tryWorkspaceSetup) takes only project."
            )
        }
        let named: String?
        switch WorkspaceSettingsArguments.project(arguments["project"]) {
        case .success(let name): named = name
        case .failure(let error): return .error(error.message)
        }
        if let refusal = Self.unlisted(caller, cannot: "try a workspace's setup") { return .error(refusal.message) }
        let key = PathKey.normalized(caller.place.project.root)
        if let running = trials[key] {
            var result = await answer(running, key: key)
            if let note = Self.untried(named, by: running) { result.text += "\n" + note }
            return result
        }
        let plan: TrialPlan
        switch Self.trialPlan(for: caller.place, named: named) {
        case .success(let found): plan = found
        case .failure(let refusal): return .error(refusal.message)
        }
        let trial = SetupTrial(
            task: Task { await self.runTrial(plan, agentID: agentID) },
            projects: plan.projects.map(\.root.name),
            named: named
        )
        trials[key] = trial
        return await answer(trial, key: key)
    }

    /// What a call asking for the project `asked`, every project with `nil`, learns when the trial it got is
    /// `running`, started by an earlier call; `nil` when that trial tries what it asked.
    private static func untried(_ asked: String?, by running: SetupTrial) -> String? {
        // In one repository every trial tries the same setup.
        guard !running.projects.isEmpty else { return nil }
        let tried = WorkspaceTaskArguments.list(running.projects)
        let tool = WorkspaceSettingsMCPTools.tryWorkspaceSetup
        guard let asked else {
            guard running.named != nil else { return nil }
            return "That trial, started by an earlier call, tries only \(tried): the other projects were not "
                + "tried. Call \(tool) without project again for a trial of every project."
        }
        if running.projects.contains(where: { $0.caseInsensitiveCompare(asked) == .orderedSame }) { return nil }
        return "That trial, started by an earlier call, tries \(tried): \(asked) was not tried. Call \(tool) with "
            + "project \(asked) again for its own trial."
    }

    /// Waits for `trial` at most ``setupAnswerLimit``; the outcome, once told, is forgotten.
    private func answer(_ trial: SetupTrial, key: String) async -> MCPToolResult {
        switch await wait(for: trial.task) {
        case .ended(let result):
            if trials[key]?.task == trial.task { trials[key] = nil }
            return result
        case .stillRunning:
            let seconds = Int(setupAnswerLimit.components.seconds)
            return MCPToolResult(
                text: "The trial still runs after \(seconds) s: call \(WorkspaceSettingsMCPTools.tryWorkspaceSetup) "
                    + "again for its outcome; it starts no second trial."
            )
        }
    }

    /// What a trial in `place` makes, or why none may run: no setup, or commands the user has not allowed.
    private static func trialPlan(for place: ProjectStore, named name: String?) -> Result<TrialPlan, Refusal> {
        let folderProjects = place.repository.projects
        guard !folderProjects.isEmpty else {
            if case .failure(let refusal) = projectStore(named: name, in: place) { return .failure(refusal) }
            if let refusal = trialRefusal(of: place, named: place.project.name) {
                return .failure(Refusal(message: refusal))
            }
            return .success(TrialPlan(store: place, projects: [], roots: [place.project.root]))
        }
        var chosen: [(root: RootProject, store: ProjectStore)] = []
        for root in folderProjects where !root.isRoot {
            if let name, root.name.caseInsensitiveCompare(name) != .orderedSame { continue }
            guard let store = place.projectStore(at: root.path) else {
                return .failure(Refusal(message: "Drakkar is still reading \(root.name); try again in a moment."))
            }
            // Without a name a project with no setup stays out; named, its refusal says so.
            if name == nil, store.workspaceSettings().setup == nil { continue }
            chosen.append((root, store))
        }
        if let name, chosen.isEmpty { return .failure(Refusal(message: noProject(name, in: place))) }
        guard !chosen.isEmpty else {
            return .failure(
                Refusal(
                    message: "No project of \(place.project.name) has a setup command, so there is nothing to try. "
                        + "Save one with \(WorkspaceSettingsMCPTools.saveWorkspaceSettings) and project first."
                )
            )
        }
        let refusals = chosen.compactMap { trialRefusal(of: $0.store, named: $0.root.name) }
        if !refusals.isEmpty { return .failure(Refusal(message: refusals.joined(separator: " "))) }
        let roots = folderProjects.filter { $0.isRoot }.map(\.path) + chosen.map(\.root.path)
        return .success(TrialPlan(store: place, projects: chosen, roots: roots))
    }

    /// The refusal of a name that is no project of the folder of several repositories `place` with a worktree
    /// in its workspaces.
    private static func noProject(_ name: String, in place: ProjectStore) -> String {
        let projects = place.repository.projects
        guard projects.contains(where: { $0.isRoot && $0.name.caseInsensitiveCompare(name) == .orderedSame }) else {
            return unknownProject(name, in: place)
        }
        return "\(name) is the folder itself: its worktree is each workspace's folder, where no setup runs. Name one "
            + "of its projects."
    }

    /// Why the project `store` keeps no setup a trial may run, `nil` when it has one the user allowed.
    private static func trialRefusal(of store: ProjectStore, named name: String) -> String? {
        let settings = store.workspaceSettings()
        guard settings.setup != nil else {
            return "\(name) has no setup command, so there is nothing to try. Save one with "
                + "\(WorkspaceSettingsMCPTools.saveWorkspaceSettings) first."
        }
        guard settings.runsWithoutAsking else {
            return "Not tried: \(name)'s commands are waiting for the user's Allow in Drakkar (Workspace settings). "
                + "Tell the user; Drakkar tries only commands the user allowed."
        }
        return nil
    }

    /// Makes the trial workspace, takes its setup runs and deletes it; the answer for the agent.
    private func runTrial(_ plan: TrialPlan, agentID: String) async -> MCPToolResult {
        let store = plan.store
        let name = await Self.trialName(in: store, roots: plan.roots)
        var request = NewWorkspaceRequest(branchType: Self.trialBranchType, branchName: name, agent: .shell)
        request.projects = plan.projects.map { GroupProject(projectRoot: $0.root.path) }
        request.setupTrial = true
        let made =
            plan.projects.isEmpty ? await store.createWorkspace(request) : await store.createGroupWorkspace(request)
        let model: WorkspaceModel
        switch made {
        case .success(let workspace): model = workspace
        case .failure(let failure): return .error("The trial workspace \(name) was not made: \(failure.message)")
        }
        var object: [String: LSPAny] = ["workspace": .string(name)]
        if plan.projects.isEmpty {
            object["setup"] = Self.trialRun(at: model.path, in: store)
        } else {
            let group = store.workspaceGroup(of: model)
            object["projects"] = .array(
                plan.projects.map { project in
                    let worktree =
                        group?.member(of: project.root.path)?.worktree
                        ?? WorkspaceGroup.memberFolder(of: project.root.path, root: store.project.root, in: model.path)
                    return [
                        "project": .string(project.root.name),
                        "setup": Self.trialRun(at: worktree, in: project.store),
                    ]
                }
            )
        }
        object["deleted"] = .string(await deleteTrial(model, in: store, agentID: agentID))
        return MCPToolResult(text: AgentWorkspaceBroker.text(of: .object(object)))
    }

    /// The setup run of the trial worktree at `path`, as the run log keeps it.
    private static func trialRun(at path: URL, in store: ProjectStore) -> LSPAny {
        guard let run = store.services.workspaceRuns.lastRuns(in: PathKey.normalized(path))?.setup else {
            return "no run recorded"
        }
        return .object(facts(ofSetup: run))
    }

    /// Deletes the trial workspace as an agent's Delete does: to the trash with Undo, its teardown at the
    /// purge; what came of it, for the answer.
    private func deleteTrial(_ model: WorkspaceModel, in store: ProjectStore, agentID: String) async -> String {
        let name = store.toolName(of: model)
        guard let review = app?.reviews?.store(for: store) ?? store.review else {
            return "Not deleted: Drakkar's Review is not ready. Ask the user to delete \(name) from Review."
        }
        let teardown =
            " Its teardown runs when the trash is emptied, a couple of minutes from now: workspace_settings then "
            + "shows it as the last teardown of a deleted workspace."
        if store.workspaceGroup(of: model) != nil {
            let deletion = await review.deleteGroupForAgent(model, caller: agentID)
            let text = AgentWorkspaceBroker.text(of: deletion)
            return deletion.outcome == .deleted ? text + teardown : text
        }
        let deletion = await review.deleteForAgent(model, caller: agentID)
        let text = AgentWorkspaceBroker.text(of: deletion)
        return deletion.outcome == .deleted ? text + teardown : text
    }

    /// The first `setup-trial-N` no workspace of `store` goes by and whose branch no repository of `roots`
    /// has: a name taken by anything else, an earlier trial in the trash among them, is left alone.
    private static func trialName(in store: ProjectStore, roots: [URL]) async -> String {
        var branches: Set<String> = []
        for root in roots {
            branches.formUnion(await store.takenBranches(in: root).map { $0.lowercased() })
        }
        // Read after the awaits: a workspace may have come meanwhile.
        let names = Set(
            store.workspaces.map { store.toolName(of: $0).lowercased() }
                + store.creatingWorkspaces.map { ProjectStore.toolName(of: $0).lowercased() }
        )
        var number = 1
        while names.contains("\(trialPrefix)\(number)")
            || branches.contains(BranchName.compose(type: trialBranchType, name: "\(trialPrefix)\(number)"))
        {
            number += 1
        }
        return "\(trialPrefix)\(number)"
    }
}
