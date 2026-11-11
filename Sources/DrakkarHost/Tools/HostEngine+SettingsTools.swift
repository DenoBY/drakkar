import DrakkarModel
import DrakkarProtocol
import Synchronization

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The setups the engine runs for its agents' settings tools and the trials of `try_workspace_setup`.
struct EngineSettingsRuns {
    /// How long `run_workspace_setup` and `try_workspace_setup` wait for the setup before they answer that it still
    /// runs: within the MCP request's two minutes.
    var answerLimit: Duration = .seconds(100)
    /// How long `save_workspace_settings` waits for the user's Mac to save.
    var saveLimit: Duration = .seconds(100)
    /// How long one client asked to save may take to answer before the next is asked: one that hangs does not keep the
    /// others from it.
    var clientLimit: Duration = .seconds(30)
    /// The setups and full setups the engine runs, by the normalized path of their workspace.
    var running: [String: RunningSetup] = [:]
    /// The setups and full setups clients run through `workspace.script.run`, by the normalized path of their
    /// workspace: the Mac's window runs a server's setups there.
    var byClients: [String: RunningSetup] = [:]
    /// The trials running, or ended with no call told the outcome yet, by the normalized root of their project.
    var trials: [String: Task<AgentToolAnswer, Never>] = [:]
    /// The saves sent to the clients, by id, until one answers.
    var saves: [UUID: SettingsSaveAsk] = [:]
}

/// A setup or full setup the engine runs in a workspace.
struct RunningSetup: Sendable {
    var isFull: Bool
    /// Its command's first line, as a Delete's refusal names it.
    var command: String

    init(isFull: Bool, command: String) {
        self.isFull = isFull
        self.command = String(command.split(whereSeparator: \.isNewline).first ?? "")
    }
}

/// A continuation resumed once, by whichever of its resumers comes first.
private final class OnceAnswer<Value: Sendable>: Sendable {
    private let continuation: Mutex<CheckedContinuation<Value, Never>?>

    init(_ continuation: CheckedContinuation<Value, Never>) {
        self.continuation = Mutex(continuation)
    }

    func resume(_ value: Value) {
        continuation.withLock { $0.take() }?.resume(returning: value)
    }
}

/// A save of an agent's workspace settings the engine asks its clients to make, one at a time.
struct SettingsSaveAsk {
    let save: AgentSettingsSave
    /// The clients that follow `agentStarts` and were not asked yet, in the order they are asked.
    var left: [String]
    let answered: CheckedContinuation<AgentToolAnswer?, Never>
}

// The workspace settings tools of a server's agent (`/mcp`): the guide; the settings as the project's files and the
// preferences the Mac last told make them (`agent.settings`), with each workspace's last runs; a setup or full setup the
// user allowed, run by the engine in a workspace of one repository; a trial workspace's setup. The user keeps the
// project's settings on the Mac, so a save goes to the Mac's window, which saves it as it saves its own agents'
// (`agentStarts`, `settingsSave`): with no Mac connected it is refused. A folder of several repositories reads and
// runs its settings only from the Mac.
extension HostEngine {
    /// The workspace settings tools the engine answers.
    static let settingsToolNames = WorkspaceSettingsMCPTools.names

    /// Runs workspace settings tool `params.tool` for the agent placed in `place`.
    func answerSettingsTool(_ params: AgentToolParams, at place: AgentWorkspace) async -> AgentToolAnswer {
        let refuse = { (text: String) in AgentToolAnswer(text: text, isError: true) }
        let project = await toolProject(of: place)
        // Re-check after await: the pane may have been forgotten or retired meanwhile.
        guard toolPlace(of: params.agentID) == place else { return refuse(Self.unknownPane(params.agentID)) }
        if params.tool == WorkspaceSettingsMCPTools.workspaceSetupGuide { return guide(params.arguments, of: project) }
        if params.tool == WorkspaceSettingsMCPTools.saveWorkspaceSettings {
            return await saveSettings(params, in: project)
        }
        let preferences: ProjectPreferences
        switch settingsPreferences(of: project, named: params.arguments["project"]) {
        case .success(let found): preferences = found
        case .failure(let refusal): return refuse(refusal.message)
        }
        let caller = project.workspace(holding: URL(filePath: place.folder, directoryHint: .isDirectory))
        switch params.tool {
        case WorkspaceSettingsMCPTools.workspaceSettings:
            if let unknown = params.arguments.keys.sorted().first(where: { $0 != "project" }) {
                return refuse("`\(unknown)` is not an argument: \(params.tool) takes only project.")
            }
            return AgentToolAnswer(text: BacklogToolAnswers.text(of: await settingsFacts(of: project, preferences)))
        case WorkspaceSettingsMCPTools.runWorkspaceSetup:
            return await runSetup(params.arguments, from: caller, in: project, preferences)
        case WorkspaceSettingsMCPTools.tryWorkspaceSetup:
            return await trySetup(params.arguments, from: caller, in: project, preferences, agentID: params.agentID)
        default:
            return refuse("Drakkar has no tool \(params.tool).")
        }
    }

    /// `workspace_setup_guide`: the rules of a good setup, with those of a folder of several repositories in one.
    private func guide(_ arguments: [String: JSONValue], of project: ToolProject) -> AgentToolAnswer {
        if let unknown = arguments.keys.sorted().first {
            let tool = WorkspaceSettingsMCPTools.workspaceSetupGuide
            return AgentToolAnswer(text: "`\(unknown)` is not an argument: \(tool) takes none.", isError: true)
        }
        let guide = WorkspaceSetupGuide.guide(folderOfSeveral: project.rootProjects != nil, agents: deleter.agents)
        return AgentToolAnswer(text: guide)
    }

    /// The preferences of `project` the Mac last told, for a call that names the project `named`; why the call is
    /// refused when the Mac told none, the project holds several repositories or `named` is another project.
    private func settingsPreferences(of project: ToolProject, named: JSONValue?) -> Result<
        ProjectPreferences, WorkspaceRefusal
    > {
        guard let settings = flows.macSettings else {
            return .failure(WorkspaceRefusal(message: WorkspaceCreationWords.settingsNotTold))
        }
        guard let preferences = settings.preferences(of: project.root) else {
            return .failure(WorkspaceRefusal(message: WorkspaceCreationWords.projectSettingsNotTold(project.name)))
        }
        guard project.rootProjects == nil else {
            return .failure(WorkspaceRefusal(message: Self.severalRepositories(project)))
        }
        switch WorkspaceSettingsArguments.project(named) {
        case .failure(let error):
            return .failure(WorkspaceRefusal(message: error.message))
        case .success(let name?) where name.lowercased() != project.name.lowercased():
            return .failure(
                WorkspaceRefusal(
                    message: "`project` is only for a folder of several repositories; \(project.name) is one "
                        + "repository: leave it out."
                )
            )
        case .success:
            return .success(preferences)
        }
    }

    /// Why the engine reads and runs no settings of a folder of several repositories.
    private static func severalRepositories(_ project: ToolProject) -> String {
        "\(project.name) holds several projects; Drakkar reads and runs their workspace settings only from the "
            + "user's Mac. Ask the user to do it in Drakkar's Workspace settings."
    }

    // MARK: - Reading

    /// `workspace_settings`: the project's settings as Drakkar applies them and the last runs of each workspace.
    private func settingsFacts(of project: ToolProject, _ preferences: ProjectPreferences) async -> JSONValue {
        let settings = await maker.settings(of: project.root, preferences: preferences)
        let runs = await runLog.load()
        let inFile = if case .repository = settings.commandSource { true } else { false }
        let list = settings.copyList
        var object: [String: JSONValue] = [
            "stored_in": .string(
                inFile
                    ? "Project: \(WorkspaceConfig.relativePath)"
                    : "The user's Mac: in Drakkar's own settings, not in the repository"
            ),
            "setup": settings.setup.map(JSONValue.string) ?? .null,
            "full_setup": settings.fullSetup.map(JSONValue.string) ?? .null,
            "teardown": settings.teardown.map(JSONValue.string) ?? .null,
            "copy": .array(list.rows.map { ["path": .string($0.path), "mode": .string($0.mode.rawValue)] }),
            "copy_read_from": .string(
                inFile ? WorkspaceConfig.relativePath : settings.copyListFile ?? "the user's Mac"
            ),
            "presets": .array(WorkspaceSettingsWords.presets(of: list)),
            "commands": .string(WorkspaceSettingsWords.Commands(settings: settings, preferences: preferences).text),
        ]
        var waiting: [String: JSONValue] = [:]
        let marked = list.rows(marked: preferences.pendingLines)
        let sync = marked.filter { $0.mode == .sync }.map { JSONValue.string($0.path) }
        let copy = marked.filter { $0.mode == .copy }.map { JSONValue.string($0.path) }
        if !sync.isEmpty { waiting["sync"] = .array(sync) }
        if !copy.isEmpty { waiting["copy"] = .array(copy) }
        if let pending = settings.awaiting {
            waiting.merge(WorkspaceSettingsWords.waiting(pending, inFile: inFile)) { $1 }
        }
        if !waiting.isEmpty { object["waiting_for_allow"] = .object(waiting) }
        var json: [String: JSONValue] = [
            "settings": .object(object),
            "workspaces": .array(
                project.workspaces.filter { $0.group == nil }.map { lastRuns(of: $0, in: runs) }
            ),
        ]
        if let removed = runs.removed[project.key] {
            var teardown = WorkspaceSettingsWords.run(removed.run)
            teardown["workspace"] = .string(removed.workspace)
            json["last_teardown_of_a_deleted_workspace"] = .object(teardown)
        }
        return .object(json)
    }

    /// What one workspace's last setup, full setup and teardown came to, and what of them runs now.
    private func lastRuns(of workspace: ToolWorkspace, in log: WorkspaceRuns) -> JSONValue {
        let runs = log.workspaces[workspace.key]
        var object: [String: JSONValue] = [
            "workspace": .string(workspace.name),
            "setup": runs?.setup.map { .object(WorkspaceSettingsWords.setupRun($0)) } ?? "no run recorded",
        ]
        if let full = runs?.fullSetup { object["full_setup"] = .object(WorkspaceSettingsWords.setupRun(full)) }
        if let teardown = runs?.teardown { object["teardown"] = .object(WorkspaceSettingsWords.run(teardown)) }
        switch runningSetups()[workspace.key]?.isFull {
        case true?: object["now"] = "the full setup is running"
        case false?: object["now"] = "a setup or teardown is running"
        case nil: break
        }
        return .object(object)
    }

    // MARK: - Running

    /// The setups and full setups running on the machine, by the normalized path of their workspace: the engine's own
    /// and those its clients run.
    func runningSetups() -> [String: RunningSetup] {
        settingsRuns.byClients.merging(settingsRuns.running) { _, own in own }
    }

    /// Counts the setup or full setup the engine runs in the workspace whose normalized path is `key` as running, or
    /// with `nil` as no longer running, and tells the clients: the Mac's window knows of it as of its own.
    func markRunning(_ key: String, _ setup: RunningSetup?) {
        settingsRuns.running[key] = setup
        if let setup {
            let running = HostRunningSetup(workspace: key, isFull: setup.isFull, command: setup.command)
            publish(.agentStarts, key: key, kind: AgentStartsEventKind.setupRunning, payload: Self.json(running))
        } else {
            publish(.agentStarts, key: key, kind: AgentStartsEventKind.setupEnded)
        }
    }

    /// Counts the setup or full setup of `request`, which a client runs, as running until `running` is false; a
    /// teardown does not count.
    func clientSetup(_ request: ScriptRequest, running: Bool) async {
        guard request.script != .teardown else { return }
        let key = PathKey.normalized(request.workspace)
        guard running else {
            settingsRuns.byClients[key] = nil
            return
        }
        let settings = await maker.settings(of: request.project, preferences: request.preferences)
        let command = (request.script == .fullSetup ? settings.fullSetup : settings.setup) ?? ""
        settingsRuns.byClients[key] = RunningSetup(isFull: request.script == .fullSetup, command: command)
    }

    /// `run_workspace_setup`: the setup, or the full setup with `full: true`, of a workspace of one repository.
    ///
    /// An agent in a workspace runs its own, the main checkout's agent that of any workspace of the project. Only a
    /// setup the user allowed runs; the answer comes when it ends, or after ``EngineSettingsRuns/answerLimit``.
    private func runSetup(
        _ arguments: [String: JSONValue],
        from caller: ToolWorkspace,
        in project: ToolProject,
        _ preferences: ProjectPreferences
    ) async -> AgentToolAnswer {
        let refuse = { (text: String) in AgentToolAnswer(text: text, isError: true) }
        let full: Bool
        switch Self.runsFull(arguments) {
        case .success(let asked): full = asked
        case .failure(let refusal): return refuse(refusal.message)
        }
        let target: ToolWorkspace
        switch Self.setupTarget(arguments["workspace"]?.stringValue, from: caller, in: project) {
        case .success(let found): target = found
        case .failure(let refusal): return refuse(refusal.message)
        }
        guard target.group == nil else { return refuse(Self.severalRepositories(project)) }
        let facts = SetupFacts(
            settings: await maker.settings(of: project.root, preferences: preferences),
            preferences: preferences,
            lastSetup: await runLog.load().workspaces[target.key]?.setup
        )
        if let refusal = setupRefusal(target, of: project.name, facts, full: full) { return refuse(refusal) }
        let command = (full ? facts.settings.fullSetup : facts.settings.setup) ?? ""
        let running = startSetup(full ? .fullSetup : .setup, command, in: target, of: project, preferences)
        return await answer(await wait(for: running), of: target, full: full, in: project, preferences)
    }

    /// The answer of `run_workspace_setup` once the run in `target` ended or outlasted the call.
    private func answer(
        _ waited: SetupWait<WorkspaceCommandRun?>,
        of target: ToolWorkspace,
        full: Bool,
        in project: ToolProject,
        _ preferences: ProjectPreferences
    ) async -> AgentToolAnswer {
        let name = full ? "full setup" : "setup"
        switch waited {
        case .ended(nil):
            return AgentToolAnswer(text: "\(target.name) went away while its \(name) ran.", isError: true)
        case .ended(let run?) where run.result == .notApproved:
            // The commands or their approval changed since they were read.
            let now = await maker.settings(of: project.root, preferences: preferences)
            let commands = WorkspaceSettingsWords.Commands(settings: now, preferences: preferences)
            return AgentToolAnswer(text: WorkspaceSettingsWords.notRun(commands), isError: true)
        case .ended(let run?):
            var object = WorkspaceSettingsWords.setupRun(run)
            object["workspace"] = .string(target.name)
            if full { object["full_setup"] = true }
            return AgentToolAnswer(text: BacklogToolAnswers.text(of: .object(object)))
        case .stillRunning:
            let seconds = Int(settingsRuns.answerLimit.components.seconds)
            return AgentToolAnswer(
                text: WorkspaceSettingsWords.stillRuns("\(target.name)'s \(name)", seconds: seconds, onRow: false)
            )
        }
    }

    /// Whether the arguments of `run_workspace_setup` ask for the full setup, or what is wrong with them.
    private static func runsFull(_ arguments: [String: JSONValue]) -> Result<Bool, WorkspaceRefusal> {
        let known: Set = ["workspace", "full", "project"]
        if let unknown = arguments.keys.sorted().first(where: { !known.contains($0) }) {
            return .failure(
                WorkspaceRefusal(
                    message: "`\(unknown)` is not an argument: pass workspace, or nothing for your own workspace, "
                        + "full and project."
                )
            )
        }
        if let value = arguments["workspace"], !value.isNull, value.stringValue == nil {
            return .failure(
                WorkspaceRefusal(
                    message: "`workspace` must be a string: a workspace's name as list_workspaces gives it."
                )
            )
        }
        guard let value = arguments["full"], !value.isNull else { return .success(false) }
        guard case .bool(let full) = value else {
            return .failure(
                WorkspaceRefusal(message: "`full` must be true or false: true runs the project's full setup.")
            )
        }
        return .success(full)
    }

    /// What decides whether a workspace's setup may run.
    private struct SetupFacts {
        let settings: ProjectWorkspaceSettings
        let preferences: ProjectPreferences
        /// The workspace's last setup in the run log, which a full setup needs to have passed.
        let lastSetup: WorkspaceCommandRun?
    }

    /// The workspace `name` names, the caller's own without one, if the caller may run its setup.
    private static func setupTarget(
        _ name: String?,
        from caller: ToolWorkspace,
        in project: ToolProject
    ) -> Result<ToolWorkspace, WorkspaceRefusal> {
        guard caller.isMain || caller.entry?.kind.isWorkspace == true || caller.group != nil else {
            return .failure(
                WorkspaceRefusal(
                    message: WorkspaceSettingsWords.unlisted(
                        caller.path,
                        of: project.name,
                        cannot: "run a workspace's setup"
                    )
                )
            )
        }
        let name = name?.trimming(.whitespaces) ?? ""
        let target: ToolWorkspace
        if name.isEmpty {
            guard !caller.isMain else {
                return .failure(WorkspaceRefusal(message: WorkspaceSettingsWords.workspaceRequired))
            }
            target = caller
        } else {
            switch lookUp(name, in: project) {
            case .success(let found): target = found
            case .failure(let refusal): return .failure(refusal)
            }
        }
        guard !target.isMain else { return .failure(WorkspaceRefusal(message: WorkspaceSettingsWords.mainRunsNoSetup)) }
        guard caller.isMain || target.key == caller.key else {
            return .failure(WorkspaceRefusal(message: WorkspaceSettingsWords.onlyOwn(caller.name)))
        }
        return .success(target)
    }

    /// Why the setup, or the full setup with `full`, must not run in `workspace` of the project `project` names now,
    /// `nil` when it may.
    private func setupRefusal(_ workspace: ToolWorkspace, of project: String, _ facts: SetupFacts, full: Bool)
        -> String?
    {
        let id = workspace.name
        if deletes.removing.contains(workspace.key) { return "\(id) is being deleted, so its setup does not run." }
        if childStarts.waiting[workspace.key] != nil { return WorkspaceSettingsWords.waitsForAnswer(id) }
        if let running = runningSetups()[workspace.key] {
            // A full setup waits for the setup running there to pass.
            if full, !running.isFull { return WorkspaceSettingsWords.fullSetupRefusal(id, .setupRunning) }
            return WorkspaceSettingsWords.alreadyRunning(id, full: running.isFull)
        }
        guard (full ? facts.settings.fullSetup : facts.settings.setup) != nil else {
            return WorkspaceSettingsWords.nothingToRun(project, full: full)
        }
        if full, let block = WorkspaceSettingsWords.FullSetupBlock(logged: facts.lastSetup?.result) {
            return WorkspaceSettingsWords.fullSetupRefusal(id, block)
        }
        let commands = WorkspaceSettingsWords.Commands(settings: facts.settings, preferences: facts.preferences)
        // Only commands the user allowed run; asking is the user's to do, on the Mac.
        return commands.runsWithoutAsking ? nil : WorkspaceSettingsWords.notRun(commands)
    }

    /// Starts `script` in `workspace`, counted as running from now until it ends, and records its run.
    ///
    /// - Returns: The run, `nil` when the workspace went away or the project has no such command.
    private func startSetup(
        _ script: WorkspaceScript,
        _ command: String,
        in workspace: ToolWorkspace,
        of project: ToolProject,
        _ preferences: ProjectPreferences
    ) -> Task<WorkspaceCommandRun?, Never> {
        let key = workspace.key
        markRunning(key, RunningSetup(isFull: script == .fullSetup, command: command))
        let request = ScriptRequest(
            script: script,
            workspace: workspace.path,
            project: project.root,
            preferences: preferences,
            variables: .marker(projects: nil)
        )
        return Task {
            let ran = await self.runScript(request)
            await self.endSetup(key, ran, as: script)
            return ran?.run
        }
    }

    /// Runs `request` with the maker, when its workspace is there.
    private nonisolated func runScript(_ request: ScriptRequest) async -> RanScript? {
        guard FileManager.default.fileExists(atPath: request.workspace.path(percentEncoded: false)) else { return nil }
        return await maker.run(request, started: { _ in })
    }

    /// Records a run the engine started and counts its workspace as running no more.
    private func endSetup(_ key: String, _ ran: RanScript?, as script: WorkspaceScript) async {
        defer { markRunning(key, nil) }
        guard let ran else { return }
        let command: PendingWorkspaceCommands.Command = script == .fullSetup ? .fullSetup : .setup
        await runLog.change(.record(ran.run, as: command, workspace: key))
    }

    /// How waiting for a setup ended.
    private enum SetupWait<Value: Sendable>: Sendable {
        /// The setup ended with this value.
        case ended(Value)
        case stillRunning
    }

    /// Waits for `setup` at most ``EngineSettingsRuns/answerLimit``; the setup goes on after that.
    private func wait<Value: Sendable>(for setup: Task<Value, Never>) async -> SetupWait<Value> {
        await Self.wait(for: setup, limit: settingsRuns.answerLimit)
    }

    private nonisolated static func wait<Value: Sendable>(
        for setup: Task<Value, Never>,
        limit: Duration
    ) async -> SetupWait<Value> {
        // Not a task group: it would wait for `setup.value`, which a cancel does not end.
        await withCheckedContinuation { (answered: CheckedContinuation<SetupWait<Value>, Never>) in
            let once = OnceAnswer(answered)
            let timer = Task {
                try? await Task.sleep(for: limit)
                once.resume(.stillRunning)
            }
            Task {
                let value = await setup.value
                timer.cancel()
                once.resume(.ended(value))
            }
        }
    }

    // MARK: - Trial

    /// `try_workspace_setup`: a trial workspace's setup.
    ///
    /// Makes a trial workspace `setup-trial-N` without an agent, runs its setup, deletes it as an agent's Delete does,
    /// and answers how the setup and the Delete went. One trial runs per project at a time: a call while one runs waits
    /// for that one.
    private func trySetup(
        _ arguments: [String: JSONValue],
        from caller: ToolWorkspace,
        in project: ToolProject,
        _ preferences: ProjectPreferences,
        agentID: String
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
        if let running = settingsRuns.trials[project.key] { return await answer(running, key: project.key) }
        guard let layout = project.layout else { return refuse(Self.notReadYet(project)) }
        let settings = await maker.settings(of: project.root, preferences: preferences)
        guard settings.setup != nil else { return refuse(WorkspaceSettingsWords.nothingToTry(project.name)) }
        let commands = WorkspaceSettingsWords.Commands(settings: settings, preferences: preferences)
        guard commands.runsWithoutAsking else { return refuse(WorkspaceSettingsWords.notTried(project.name, commands)) }
        // Re-check after await: a trial may have started meanwhile.
        if let running = settingsRuns.trials[project.key] { return await answer(running, key: project.key) }
        let trial = Task { await self.runTrial(in: project, layout: layout, preferences, agentID: agentID) }
        settingsRuns.trials[project.key] = trial
        return await answer(trial, key: project.key)
    }

    /// Waits for `trial` at most ``EngineSettingsRuns/answerLimit``; the outcome, once told, is forgotten.
    private func answer(_ trial: Task<AgentToolAnswer, Never>, key: String) async -> AgentToolAnswer {
        switch await wait(for: trial) {
        case .ended(let answer):
            if settingsRuns.trials[key] == trial { settingsRuns.trials[key] = nil }
            return answer
        case .stillRunning:
            let seconds = Int(settingsRuns.answerLimit.components.seconds)
            return AgentToolAnswer(text: WorkspaceSettingsWords.trialStillRuns(seconds: seconds))
        }
    }

    /// Makes the trial workspace, runs its setup and deletes it; the answer for the agent.
    private func runTrial(
        in project: ToolProject,
        layout: WorktreeLayout,
        _ preferences: ProjectPreferences,
        agentID: String
    ) async -> AgentToolAnswer {
        let name = await trialName(in: project)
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
            prepared = try await maker.create(
                options,
                in: project.root,
                layout: layout,
                preferences: preferences,
                events: { _ in }
            )
        } catch {
            let failure = DiskWorkspaceMaker.worktreeError(error)
            return AgentToolAnswer(text: "The trial workspace \(name) was not made: \(failure)", isError: true)
        }
        let trial = ToolWorkspace(name: name, path: prepared.workspace.path, isMain: false, branch: branch)
        let command = await maker.settings(of: project.root, preferences: preferences).setup ?? ""
        let ran = await startSetup(.setup, command, in: trial, of: project, preferences).value
        var object: [String: JSONValue] = [
            "workspace": .string(name),
            "setup": ran.map { .object(WorkspaceSettingsWords.setupRun($0)) } ?? "no run recorded",
        ]
        object["deleted"] = .string(await deleteTrial(trial, in: project, agentID: agentID))
        return AgentToolAnswer(text: BacklogToolAnswers.text(of: .object(object)))
    }

    /// The first `setup-trial-N` no workspace of `project` goes by and whose branch the project does not have.
    private func trialName(in project: ToolProject) async -> String {
        let branches = Set(
            ((try? await deleter.git.refs(in: project.root)) ?? []).filter { $0.kind == .local }.map {
                $0.name.lowercased()
            }
        )
        let names = Set(([project.main] + project.workspaces + project.others).map { $0.name.lowercased() })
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

    private static func notReadYet(_ project: ToolProject) -> String {
        "Drakkar has not read the workspaces of \(project.name) since its host started. Try again in a moment."
    }

    // MARK: - Saving

    /// `save_workspace_settings`: the user keeps the project's settings on the Mac, so the Mac's window saves them as it
    /// saves its own agents', and its answer is the agent's; with no Mac to save them, or one that does not show the
    /// agent's pane, the call is refused.
    private func saveSettings(_ params: AgentToolParams, in project: ToolProject) async -> AgentToolAnswer {
        if case .failure(let error) = WorkspaceSettingsArguments.parse(params.arguments) {
            return AgentToolAnswer(text: error.message, isError: true)
        }
        let clients = subscribers(of: .agentStarts).sorted()
        let notSaved = AgentToolAnswer(text: Self.savedOnlyOnTheMac(project), isError: true)
        guard !clients.isEmpty else { return notSaved }
        let save = AgentSettingsSave(id: UUID(), agentID: params.agentID, arguments: params.arguments, client: "")
        let limit = settingsRuns.saveLimit
        let answer = await withCheckedContinuation { (answered: CheckedContinuation<AgentToolAnswer?, Never>) in
            settingsRuns.saves[save.id] = SettingsSaveAsk(save: save, left: clients, answered: answered)
            askNextClient(save.id)
            Task {
                try? await Task.sleep(for: limit)
                self.endSave(save.id, with: nil)
            }
        }
        return answer ?? notSaved
    }

    /// Asks the next client of the save `id` to make it, or ends it unsaved when none is left.
    ///
    /// One client at a time: two Macs that show the agent would each save, and the second save would land on the
    /// first's.
    private func askNextClient(_ id: UUID) {
        guard var ask = settingsRuns.saves[id] else { return }
        let connected = subscribers(of: .agentStarts)
        while let next = ask.left.first, !connected.contains(next) { ask.left.removeFirst() }
        guard let client = ask.left.first else { return endSave(id, with: nil) }
        settingsRuns.saves[id] = ask
        var save = ask.save
        save.client = client
        publish(.agentStarts, key: save.agentID, kind: AgentStartsEventKind.settingsSave, payload: Self.json(save))
        let limit = settingsRuns.clientLimit
        Task {
            try? await Task.sleep(for: limit)
            self.settingsSaved(AgentSettingsSaved(id: id, answer: nil), by: client)
        }
    }

    /// Takes a client's answer to the save `saved` names: `nil` from one that does not show the agent's pane, and the
    /// next client is asked.
    func settingsSaved(_ saved: AgentSettingsSaved, by origin: String) {
        guard var ask = settingsRuns.saves[saved.id], ask.left.first == origin else { return }
        if let answer = saved.answer { return endSave(saved.id, with: answer) }
        ask.left.removeFirst()
        settingsRuns.saves[saved.id] = ask
        askNextClient(saved.id)
    }

    /// Ends the save `id` with `answer`, once.
    private func endSave(_ id: UUID, with answer: AgentToolAnswer?) {
        settingsRuns.saves.removeValue(forKey: id)?.answered.resume(returning: answer)
    }

    /// Asks the next client of each save the client `origin`, gone, was asked to make.
    func settingsClientGone(_ origin: String) {
        for (id, var ask) in settingsRuns.saves where ask.left.contains(origin) {
            let wasAsked = ask.left.first == origin
            ask.left.removeAll { $0 == origin }
            settingsRuns.saves[id] = ask
            if wasAsked { askNextClient(id) }
        }
    }

    /// Why a save of the settings of `project` was not made.
    static func savedOnlyOnTheMac(_ project: ToolProject) -> String {
        "Nothing was saved: Drakkar keeps the workspace settings of \(project.name) on the user's Mac, and no Drakkar "
            + "there showing this agent answered. Ask the user to open \(project.name) in Drakkar on the Mac, then "
            + "try again."
    }

    private static func json(_ value: some Encodable) -> JSONValue {
        (try? JSONValue(encoding: value)) ?? .null
    }
}
