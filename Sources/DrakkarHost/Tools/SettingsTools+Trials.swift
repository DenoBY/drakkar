import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A trial of `try_workspace_setup` while it runs, or ended with no call told its outcome yet.
struct EngineTrial: Sendable {
    /// The trial, whose value is the answer.
    let task: Task<AgentToolAnswer, Never>
    /// The projects of a folder of several repositories it tries, in the folder's order; empty for one repository.
    var projects: [String] = []
    /// The project the call that started it named, `nil` for every project with a setup.
    var named: String?
    /// The window of this Mac that makes it, `nil` for a trial the engine makes itself.
    var window: TrialWindow?
}

/// What a trial of `try_workspace_setup` the engine decided makes: its project, and the projects of a folder of several
/// repositories it takes.
struct TrialPlan: Sendable {
    /// A project of the folder the trial takes.
    struct Target: Sendable {
        let name: String
        /// The project's main checkout.
        let root: URL
    }

    let project: ToolProject
    /// In the folder's order; empty for one repository.
    let projects: [Target]
    /// The project the call names, `nil` for every project with a setup.
    let named: String?
}

/// The window of this Mac that makes a trial, until it reports the trial made or not made.
struct TrialWindow: Sendable {
    /// The window's client.
    let origin: String
    /// The apply the window makes the trial under.
    let apply: UUID
    /// Takes the window's report, once.
    let report: AsyncStream<WorkspaceToolApplied.Outcome>.Continuation
    /// The trial's name.
    let name: String
    /// When the window last showed the trial being made or reported that it still runs, or when it started.
    var lastShown: ContinuousClock.Instant = .now
    /// True once the window reported the trial made or not made.
    var reported = false
    /// True once the call that started the trial was answered that it still runs: the outcome waits for a later call.
    var outlasted = false
}

/// What the engine words a window's reports of a trial by.
struct TrialWords: Sendable {
    /// The trial's project, as ``EngineSettingsRuns/trials`` keys it.
    let key: String
    /// The project's main checkout.
    let root: URL
    let name: String
    let projects: [TrialPlan.Target]
    /// How long the window waits for the trial before it reports that it still runs.
    let wait: Duration
    let origin: String
    let apply: UUID
    /// The pane of the agent whose call started the trial.
    let agentID: String
}

// A trial of `try_workspace_setup` for an agent of this Mac: the engine decides it, names it and holds the project's one
// trial; the window makes the trial workspace as it makes the user's, with its row and Stop, and no agent or question
// (`WorkspaceToolApply.createTrial`). The window reports that it still runs once the call's wait is over, and again
// once it is made; the engine then reads its setups from the run log, runs its Delete as the window asked for it (the
// window shows it as its own Delete: notice, trash with Undo) and words the answer as for a server's agent.
extension SettingsTools {
    /// `try_workspace_setup`: a trial workspace's setup.
    ///
    /// Makes a trial workspace `setup-trial-N` without an agent, runs its setup, deletes it as an agent's Delete does,
    /// and answers how the setup and the Delete went. One trial runs per project at a time: a call while one runs waits
    /// for that one. For this Mac's `window` the engine decides and deletes: the window makes the trial workspace as
    /// it makes the user's, with its row and Stop (``WorkspaceToolApply/createTrial(_:)``).
    func trySetup(  // swiftlint:disable:this function_parameter_count
        _ arguments: [String: JSONValue],
        named: String?,
        from caller: ToolWorkspace,
        in project: ToolProject,
        _ preferences: ProjectPreferences,
        told: ToldSettings,
        window: WindowCall?,
        agentID: String,
        on engine: isolated some SettingsToolsEngine
    ) async -> AgentToolAnswer {
        let refuse = { (text: String) in AgentToolAnswer(text: text, isError: true) }
        if let unknown = arguments.keys.sorted().first(where: { $0 != "project" }) {
            return refuse(
                "`\(unknown)` is not an argument: \(WorkspaceSettingsMCPTools.tryWorkspaceSetup) takes only project."
            )
        }
        guard caller.isMain || caller.entry?.kind.isWorkspace == true || caller.group != nil else {
            return refuse(
                WorkspaceSettingsWords.unlisted(caller.path, of: project.name, cannot: "try a workspace's setup")
            )
        }
        releaseLostTrial(of: project, window: window, on: engine)
        if project.rootProjects != nil {
            return await tryGroupSetup(
                named: named,
                in: project,
                preferences,
                told: told,
                window: window,
                agentID: agentID,
                on: engine
            )
        }
        if case .failure(let refusal) = Self.settingsProject(named: named, in: project, preferences, told: told) {
            return refuse(refusal.message)
        }
        if let running = runs.trials[project.key] {
            return await answer(running, asked: named, key: project.key, on: engine)
        }
        // This Mac's window makes the trial by its own lists.
        if window == nil, project.layout == nil { return refuse(Self.notReadYet(project)) }
        if let refusal = await trialRefusal(of: project, preferences, on: engine) { return refuse(refusal) }
        // Re-check after await: a trial may have started meanwhile.
        if let running = runs.trials[project.key] {
            return await answer(running, asked: named, key: project.key, on: engine)
        }
        if let window {
            return await trialApply(TrialPlan(project: project, projects: [], named: named), for: window, on: engine)
        }
        guard let layout = project.layout else { return refuse(Self.notReadYet(project)) }
        let trial = engine.background.run {
            await engine.isolated {
                await $0.settingsTools.runTrial(in: project, layout: layout, preferences, agentID: agentID, on: $0)
            }
        }
        runs.trials[project.key] = EngineTrial(task: trial)
        return await answer(trial, key: project.key, on: engine)
    }

    /// Why `project` has no setup a trial may run, `nil` when it has one the user allowed.
    private func trialRefusal(
        of project: ToolProject,
        _ preferences: ProjectPreferences,
        on engine: isolated some SettingsToolsEngine
    ) async -> String? {
        let settings = await engine.maker.settings(of: project.root, preferences: preferences)
        guard settings.setup != nil else { return WorkspaceSettingsWords.nothingToTry(project.name) }
        let commands = WorkspaceSettingsWords.Commands(settings: settings, preferences: preferences)
        return commands.runsWithoutAsking ? nil : WorkspaceSettingsWords.notTried(project.name, commands)
    }

    /// Waits for `trial` at most ``EngineSettingsRuns/answerLimit``; the outcome, once told, is forgotten.
    func answer(_ trial: Task<AgentToolAnswer, Never>, key: String, on engine: isolated some SettingsToolsEngine) async
        -> AgentToolAnswer
    {
        switch await wait(for: trial, on: engine) {
        case .ended(let answer):
            if runs.trials[key]?.task == trial { runs.trials[key] = nil }
            return answer
        case .stillRunning:
            let seconds = Int(runs.answerLimit.components.seconds)
            return AgentToolAnswer(text: WorkspaceSettingsWords.trialStillRuns(seconds: seconds))
        }
    }

    /// Makes the trial workspace, runs its setup and deletes it; the answer for the agent.
    private func runTrial(
        in project: ToolProject,
        layout: WorktreeLayout,
        _ preferences: ProjectPreferences,
        agentID: String,
        on engine: isolated some SettingsToolsEngine
    ) async -> AgentToolAnswer {
        let name = await trialName(in: project, on: engine)
        let branch = Self.trialBranchType + "/" + name
        let options = WorkspaceOptions(
            base: project.main.branch ?? "HEAD",
            branch: branch,
            parent: nil,
            parentBranch: project.main.branch,
            task: nil,
            createdBy: .user,
            paneID: nil,
            sessionID: nil
        )
        let prepared: PreparedWorkspace
        do {
            prepared = try await engine.maker.create(
                options,
                in: project.root,
                layout: layout,
                preferences: preferences,
                events: { _ in }
            )
        } catch {
            let failure = ErrorText.of(DiskWorkspaceMaker.worktreeError(error))
            return AgentToolAnswer(text: WorkspaceSettingsWords.trialNotMade(name, failure), isError: true)
        }
        let trial = ToolWorkspace(name: name, path: prepared.workspace.path, isMain: false, branch: branch)
        let command = await engine.maker.settings(of: project.root, preferences: preferences).setup ?? ""
        let ran = await startSetup(.setup, command, in: trial, of: project, preferences, on: engine).value
        var object: [String: JSONValue] = ["workspace": .string(name), "setup": WorkspaceSettingsWords.trialRun(ran)]
        object["deleted"] = .string(
            await engine.deleteTrial(trial, in: project, agentID: agentID)
        )
        return AgentToolAnswer(text: BacklogToolAnswers.text(of: .object(object)))
    }

    /// The first `setup-trial-N` no workspace of `project` goes by, nor one being made named in `creating`, and whose
    /// branch none of `roots`, the project's own repository without them, has.
    func trialName(
        in project: ToolProject,
        roots: [URL]? = nil,
        creating: [String] = [],
        on engine: isolated some SettingsToolsEngine
    ) async -> String {
        var branches: Set<String> = []
        for root in roots ?? [project.root] {
            let refs = (try? await engine.deleter.git.refs(in: root)) ?? []
            branches.formUnion(refs.filter { $0.kind == .local }.map { $0.name.lowercased() })
        }
        let names = Set(
            ([project.main] + project.workspaces + project.others).map { $0.name.lowercased() }
                + creating.map { $0.lowercased() }
        )
        var number = 1
        while names.contains("\(Self.trialPrefix)\(number)")
            || branches.contains("\(Self.trialBranchType)/\(Self.trialPrefix)\(number)")
        {
            number += 1
        }
        return "\(Self.trialPrefix)\(number)"
    }

    /// The prefix of a trial workspace's name, numbered from 1: `setup-trial-1`.
    static let trialPrefix = "setup-trial-"
    /// The type of a trial's branch, `test/setup-trial-1`.
    static let trialBranchType = "test"

    static func notReadYet(_ project: ToolProject) -> String {
        "Drakkar has not read the workspaces of \(project.name) since its host started. Try again in a moment."
    }

    // MARK: - For this Mac's window

    /// Has `window` make the trial `plan` decides, under a name no workspace of the project goes by, nor one the window
    /// makes; the project's trial runs until the window reports it.
    func trialApply(_ plan: TrialPlan, for window: WindowCall, on engine: isolated some SettingsToolsEngine) async
        -> AgentToolAnswer
    {
        let project = plan.project
        let own = project.rootIsRepository || plan.projects.isEmpty ? [project.root] : []
        let name = await trialName(
            in: project,
            roots: own + plan.projects.map(\.root),
            creating: window.rows.creating.map(\.name),
            on: engine
        )
        // Re-check after await: a trial may have started meanwhile.
        if let running = runs.trials[project.key] {
            return await answer(running, asked: plan.named, key: project.key, on: engine)
        }
        let apply = WorkspaceToolApply.CreateTrial(
            name: name,
            branchType: Self.trialBranchType,
            projects: plan.projects.map(\.root),
            wait: runs.answerLimit
        )
        let (reports, report) = AsyncStream.makeStream(of: WorkspaceToolApplied.Outcome.self)
        let words = TrialWords(
            key: project.key,
            root: project.root,
            name: name,
            projects: plan.projects,
            wait: apply.wait,
            origin: window.origin,
            apply: apply.id,
            agentID: window.agentID
        )
        runs.trials[project.key] = EngineTrial(
            task: Task { await engine.settingsTools.trialAnswer(words, reports, on: engine) },
            projects: plan.projects.map(\.name),
            named: plan.named,
            window: TrialWindow(origin: window.origin, apply: apply.id, report: report, name: name)
        )
        return engine.applying(.createTrial(apply), words: .trial(words), for: window)
    }

    /// The answer to the window's report that the trial `words` tells of still runs: the call that started it has no
    /// outcome, a later call gets it.
    func trialOutlasted(_ words: TrialWords) -> AgentToolAnswer {
        if runs.trials[words.key]?.window?.apply == words.apply {
            runs.trials[words.key]?.window?.outlasted = true
            runs.trials[words.key]?.window?.lastShown = .now
        }
        return AgentToolAnswer(text: WorkspaceSettingsWords.trialStillRuns(seconds: Int(words.wait.components.seconds)))
    }

    /// The answer to the window's report that the trial `words` tells of is made, or was not: the trial's outcome, with
    /// the Delete the window shows.
    func trialReported(
        _ words: TrialWords,
        _ outcome: WorkspaceToolApplied.Outcome,
        on engine: isolated some SettingsToolsEngine
    ) async -> AgentToolAnswer {
        let forgotten = AgentToolAnswer(text: WorkspaceToolAction.callForgotten, isError: true)
        switch outcome {
        case .trialMade, .trialFailed: break
        default: return forgotten
        }
        guard let trial = runs.trials[words.key], let window = trial.window, window.apply == words.apply else {
            return forgotten
        }
        runs.trials[words.key]?.window?.reported = true
        window.report.yield(outcome)
        window.report.finish()
        let answer = await trial.task.value
        // Told once: to the call that started it, or after it was told the trial still runs, to the next call.
        if let now = runs.trials[words.key], now.task == trial.task, now.window?.outlasted == false {
            runs.trials[words.key] = nil
        }
        return answer
    }

    /// Lets go of the trial this Mac's window makes in `project` once its report was lost.
    ///
    /// The rows of the window that calls, `caller`, have not shown it being made, nor the window reported it, for
    /// longer than an apply waits for its report; a later call then starts another.
    func releaseLostTrial(
        of project: ToolProject,
        window caller: WindowCall?,
        on engine: isolated some SettingsToolsEngine
    ) {
        guard let rows = caller?.rows, let window = runs.trials[project.key]?.window, !window.reported else {
            return
        }
        let now = ContinuousClock.now
        if rows.creating.contains(where: { $0.name.lowercased() == window.name.lowercased() }) {
            runs.trials[project.key]?.window?.lastShown = now
            return
        }
        guard now - window.lastShown > engine.applyLifetime else { return }
        window.report.finish()
        engine.forgetLostApply(window.apply)
        runs.trials[project.key] = nil
    }

    /// Ends the trials the client `origin`, gone, made: nothing reports them any more.
    func trialsClientGone(_ origin: String) {
        for (key, trial) in runs.trials where trial.window?.origin == origin {
            trial.window?.report.finish()
            runs.trials[key] = nil
        }
    }

    /// The trial's answer once its window reported it made or not; `callForgotten` when no report comes.
    private func trialAnswer(
        _ words: TrialWords,
        _ reports: AsyncStream<WorkspaceToolApplied.Outcome>,
        on engine: isolated some SettingsToolsEngine
    ) async -> AgentToolAnswer {
        for await outcome in reports {
            switch outcome {
            case .trialFailed(let reason):
                return AgentToolAnswer(text: WorkspaceSettingsWords.trialNotMade(words.name, reason), isError: true)
            case .trialMade(let made):
                return await trialMade(made, words, on: engine)
            default:
                continue
            }
        }
        return AgentToolAnswer(text: WorkspaceToolAction.callForgotten, isError: true)
    }

    /// The answer of the trial the window made: its setups as the run log keeps them, then its Delete.
    private func trialMade(
        _ made: WorkspaceToolApplied.TrialMade,
        _ words: TrialWords,
        on engine: isolated some SettingsToolsEngine
    ) async -> AgentToolAnswer {
        let runs = await engine.runLog.load().workspaces
        let folder = PathKey.normalized(made.workspace)
        var object: [String: JSONValue] = ["workspace": .string(words.name)]
        if words.projects.isEmpty {
            object["setup"] = WorkspaceSettingsWords.trialRun(runs[folder]?.setup)
        } else {
            let record = await engine.groups.load().first { PathKey.normalized($0.folder) == folder }
            object["projects"] = .array(
                words.projects.map { project in
                    let worktree =
                        record?.member(of: project.root)?.worktree
                        ?? WorkspaceGroup.memberFolder(of: project.root, root: words.root, in: made.workspace)
                    let run = runs[PathKey.normalized(worktree)]?.setup
                    return ["project": .string(project.name), "setup": WorkspaceSettingsWords.trialRun(run)]
                }
            )
        }
        let deleted = await deleteMadeTrial(made, words, on: engine)
        object["deleted"] = .string(deleted.text)
        return AgentToolAnswer(text: BacklogToolAnswers.text(of: .object(object)), change: deleted.change)
    }

    /// Runs the Delete of the trial `words` tells of as the window asks for it: as an agent's Delete of another
    /// workspace, once the engine's own lists show the workspace there is the trial it planned; what came of it, for
    /// the answer and the window.
    private func deleteMadeTrial(
        _ made: WorkspaceToolApplied.TrialMade,
        _ words: TrialWords,
        on engine: isolated some SettingsToolsEngine
    ) async -> (text: String, change: WorkspaceToolChange?) {
        let name = words.name
        let kept = { (reason: String) -> (text: String, change: WorkspaceToolChange?) in
            (AgentDelete(outcome: .refused(reason), workspace: name).answer(undo: EngineTrash.undoWindow), nil)
        }
        let facts: WorkspaceChangeFacts
        switch made.delete {
        case .kept(let reason): return kept(reason)
        case .asked(let asked): facts = asked
        }
        guard PathKey.normalized(made.workspace) == facts.workspace,
            await isTrial(made.workspace, words, on: engine)
        else {
            return kept(RemovalSnapshot.changedMeanwhile)
        }
        let record = await engine.groups.load().first { PathKey.normalized($0.folder) == facts.workspace }
        let target = AgentDeleteTarget(name: name, key: facts.workspace, group: record, isWorkspace: true)
        let ask = AgentDeleteAsk(
            facts: facts,
            rows: nil,
            missing: RemovalSnapshot.changedMeanwhile,
            agentID: words.agentID,
            origin: words.origin
        )
        let answer = await engine.agentDelete(target, ask)
        switch answer.change {
        case .deleted(let done)?: return (WorkspaceTools.trialDeleted(done, named: name), answer.change)
        case .groupDeleted(let done)?: return (WorkspaceTools.trialDeleted(done, named: name), answer.change)
        default: return (answer.text, answer.change)
        }
    }

    /// True when the engine's lists hold at `folder` a workspace of the trial's project that goes by the trial's name
    /// and branch.
    private func isTrial(_ folder: URL, _ words: TrialWords, on engine: isolated some SettingsToolsEngine) async -> Bool
    {
        let place = AgentWorkspace(project: words.root.path, folder: folder.path)
        let project = await ToolProject.read(of: place, holding: folder, on: engine)
        let key = PathKey.normalized(folder)
        guard let workspace = project.workspaces.first(where: { $0.key == key }) else { return false }
        return workspace.isWorkspace && workspace.name.lowercased() == words.name.lowercased()
            && workspace.branch == Self.trialBranchType + "/" + words.name
    }
}
