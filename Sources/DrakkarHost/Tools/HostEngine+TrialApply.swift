import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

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
extension HostEngine {
    /// Has `window` make the trial `plan` decides, under a name no workspace of the project goes by, nor one the window
    /// makes; the project's trial runs until the window reports it.
    func trialApply(_ plan: TrialPlan, for window: WindowCall) async -> AgentToolAnswer {
        let project = plan.project
        let own = project.rootIsRepository || plan.projects.isEmpty ? [project.root] : []
        let name = await trialName(
            in: project,
            roots: own + plan.projects.map(\.root),
            creating: window.rows.creating.map(\.name)
        )
        // Re-check after await: a trial may have started meanwhile.
        if let running = settingsRuns.trials[project.key] {
            return await answer(running, asked: plan.named, key: project.key)
        }
        let apply = WorkspaceToolApply.CreateTrial(
            name: name,
            branchType: Self.trialBranchType,
            projects: plan.projects.map(\.root),
            wait: settingsRuns.answerLimit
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
        settingsRuns.trials[project.key] = EngineTrial(
            task: Task { await self.trialAnswer(words, reports) },
            projects: plan.projects.map(\.name),
            named: plan.named,
            window: TrialWindow(origin: window.origin, apply: apply.id, report: report, name: name)
        )
        return applying(.createTrial(apply), words: .trial(words), for: window)
    }

    /// The answer to the window's report that the trial `words` tells of still runs: the call that started it has no
    /// outcome, a later call gets it.
    func trialOutlasted(_ words: TrialWords) -> AgentToolAnswer {
        if settingsRuns.trials[words.key]?.window?.apply == words.apply {
            settingsRuns.trials[words.key]?.window?.outlasted = true
            settingsRuns.trials[words.key]?.window?.lastShown = .now
        }
        return AgentToolAnswer(text: WorkspaceSettingsWords.trialStillRuns(seconds: Int(words.wait.components.seconds)))
    }

    /// The answer to the window's report that the trial `words` tells of is made, or was not: the trial's outcome, with
    /// the Delete the window shows.
    func trialReported(_ words: TrialWords, _ outcome: WorkspaceToolApplied.Outcome) async -> AgentToolAnswer {
        let forgotten = AgentToolAnswer(text: WorkspaceToolAction.callForgotten, isError: true)
        switch outcome {
        case .trialMade, .trialFailed: break
        default: return forgotten
        }
        guard let trial = settingsRuns.trials[words.key], let window = trial.window, window.apply == words.apply else {
            return forgotten
        }
        settingsRuns.trials[words.key]?.window?.reported = true
        window.report.yield(outcome)
        window.report.finish()
        let answer = await trial.task.value
        // Told once: to the call that started it, or after it was told the trial still runs, to the next call.
        if let now = settingsRuns.trials[words.key], now.task == trial.task, now.window?.outlasted == false {
            settingsRuns.trials[words.key] = nil
        }
        return answer
    }

    /// Lets go of the trial this Mac's window makes in `project` once its report was lost.
    ///
    /// The rows of the window that calls, `caller`, have not shown it being made, nor the window reported it, for
    /// longer than an apply waits for its report; a later call then starts another.
    func releaseLostTrial(of project: ToolProject, window caller: WindowCall?) {
        guard let rows = caller?.rows, let window = settingsRuns.trials[project.key]?.window, !window.reported else {
            return
        }
        let now = ContinuousClock.now
        if rows.creating.contains(where: { $0.name.lowercased() == window.name.lowercased() }) {
            settingsRuns.trials[project.key]?.window?.lastShown = now
            return
        }
        guard now - window.lastShown > applies.lifetime else { return }
        window.report.finish()
        applies.pending[window.apply] = nil
        settingsRuns.trials[project.key] = nil
    }

    /// Ends the trials the client `origin`, gone, made: nothing reports them any more.
    func trialsClientGone(_ origin: String) {
        for (key, trial) in settingsRuns.trials where trial.window?.origin == origin {
            trial.window?.report.finish()
            settingsRuns.trials[key] = nil
        }
    }

    /// The trial's answer once its window reported it made or not; `callForgotten` when no report comes.
    private func trialAnswer(_ words: TrialWords, _ reports: AsyncStream<WorkspaceToolApplied.Outcome>) async
        -> AgentToolAnswer
    {
        for await outcome in reports {
            switch outcome {
            case .trialFailed(let reason):
                return AgentToolAnswer(text: WorkspaceSettingsWords.trialNotMade(words.name, reason), isError: true)
            case .trialMade(let made):
                return await trialMade(made, words)
            default:
                continue
            }
        }
        return AgentToolAnswer(text: WorkspaceToolAction.callForgotten, isError: true)
    }

    /// The answer of the trial the window made: its setups as the run log keeps them, then its Delete.
    private func trialMade(_ made: WorkspaceToolApplied.TrialMade, _ words: TrialWords) async -> AgentToolAnswer {
        let runs = await runLog.load().workspaces
        let folder = PathKey.normalized(made.workspace)
        var object: [String: JSONValue] = ["workspace": .string(words.name)]
        if words.projects.isEmpty {
            object["setup"] = WorkspaceSettingsWords.trialRun(runs[folder]?.setup)
        } else {
            let record = await groups.load().first { PathKey.normalized($0.folder) == folder }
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
        let deleted = await deleteMadeTrial(made, words)
        object["deleted"] = .string(deleted.text)
        return AgentToolAnswer(text: BacklogToolAnswers.text(of: .object(object)), change: deleted.change)
    }

    /// Runs the Delete of the trial `words` tells of as the window asks for it: as an agent's Delete of another
    /// workspace, once the engine's own lists show the workspace there is the trial it planned; what came of it, for
    /// the answer and the window.
    private func deleteMadeTrial(_ made: WorkspaceToolApplied.TrialMade, _ words: TrialWords) async
        -> (text: String, change: WorkspaceToolChange?)
    {
        let name = words.name
        let kept = { (reason: String) -> (text: String, change: WorkspaceToolChange?) in
            (AgentDelete(outcome: .refused(reason), workspace: name).answer(undo: EngineTrash.undoWindow), nil)
        }
        let facts: WorkspaceChangeFacts
        switch made.delete {
        case .kept(let reason): return kept(reason)
        case .asked(let asked): facts = asked
        }
        guard PathKey.normalized(made.workspace) == facts.workspace, await isTrial(made.workspace, words) else {
            return kept(RemovalSnapshot.changedMeanwhile)
        }
        let record = await groups.load().first { PathKey.normalized($0.folder) == facts.workspace }
        let target = AgentDeleteTarget(name: name, key: facts.workspace, group: record, isWorkspace: true)
        let ask = AgentDeleteAsk(
            facts: facts,
            rows: nil,
            missing: RemovalSnapshot.changedMeanwhile,
            agentID: words.agentID,
            origin: words.origin
        )
        let answer = await agentDelete(target, ask)
        switch answer.change {
        case .deleted(let done)?: return (Self.trialDeleted(done, named: name), answer.change)
        case .groupDeleted(let done)?: return (Self.trialDeleted(done, named: name), answer.change)
        default: return (answer.text, answer.change)
        }
    }

    /// True when the engine's lists hold at `folder` a workspace of the trial's project that goes by the trial's name
    /// and branch.
    private func isTrial(_ folder: URL, _ words: TrialWords) async -> Bool {
        let place = AgentWorkspace(project: words.root.path, folder: folder.path)
        let project = await toolProject(of: place, holding: folder)
        let key = PathKey.normalized(folder)
        guard let workspace = project.workspaces.first(where: { $0.key == key }) else { return false }
        return workspace.isWorkspace && workspace.name.lowercased() == words.name.lowercased()
            && workspace.branch == Self.trialBranchType + "/" + words.name
    }
}
