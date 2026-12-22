import DrakkarModel
import DrakkarProtocol
import Synchronization

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// What `run_workspace_setup` tells of a call's run once it ended or outlasted the call.
struct RunSetupWords: Sendable {
    /// The workspace's name.
    let name: String
    let full: Bool
    /// The projects of a workspace of several repositories whose setups run; `nil` for one repository.
    let projects: [String]?
    /// The project whose commands a setup not allowed as they are is refused by.
    let project: URL
    /// The preferences the engine ran it by; `nil` when this Mac's window ran it, by those this Mac's host keeps.
    let preferences: ProjectPreferences?
    /// How long the call waited for it.
    let wait: Duration
    /// True when it runs on the workspace's row in this Mac's window.
    let onRow: Bool
}

/// A setup or full setup the engine runs in a workspace.
struct RunningSetup: Sendable {
    var isFull: Bool
    /// Its command's first line, as a Delete's refusal names it.
    var command: String

    init(isFull: Bool, command: String) {
        self.isFull = isFull
        self.command = Self.firstLine(of: command)
    }

    static func firstLine(of command: String) -> String {
        String(command.split(whereSeparator: \.isNewline).first ?? "")
    }
}

/// A setup, full setup or teardown a client runs in a workspace.
struct ClientScriptRun: Sendable {
    /// The run, as `workspace.script.stop` names it.
    let id: UUID
    let script: WorkspaceScript
    /// Its command's first line, as a Delete's refusal names it; empty until the settings were read.
    var command = ""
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

extension SettingsTools {
    /// The setups and full setups running on the machine, by the normalized path of their workspace: the engine's own
    /// and those its clients run.
    func runningSetups() -> [String: RunningSetup] {
        let byClients = runs.byClients.compactMapValues { run in
            run.script == .teardown ? nil : RunningSetup(isFull: run.script == .fullSetup, command: run.command)
        }
        return byClients.merging(runs.running) { _, own in own }
    }

    /// Counts the setup or full setup the engine runs in the workspace whose normalized path is `key` as running, or
    /// with `nil` as no longer running, and tells the clients: the Mac's window knows of it as of its own.
    func markRunning(_ key: String, _ setup: RunningSetup?, on engine: isolated some SettingsToolsEngine) {
        runs.running[key] = setup
        if setup == nil { runs.stopped.remove(key) }
        if let setup {
            let running = HostRunningSetup(workspace: key, isFull: setup.isFull, command: setup.command)
            engine.publish(.setupRunning(running), key: key)
        } else {
            engine.publish(.setupEnded, key: key)
        }
    }

    /// Counts the setup, full setup or teardown of `request`, which a client runs, as running from now until its run
    /// ended (``clientScript(_:running:on:)``), unless it ended already.
    func clientScriptCame(_ request: ScriptRequest) {
        guard runs.endedByClients[request.id] == nil else { return }
        let key = PathKey.normalized(request.workspace)
        guard runs.byClients[key]?.id != request.id else { return }
        runs.byClients[key] = ClientScriptRun(id: request.id, script: request.script)
    }

    /// Counts the setup, full setup or teardown of `request`, which a client runs, as running with its command, or
    /// with `running` false as ended.
    func clientScript(_ request: ScriptRequest, running: Bool, on engine: isolated some SettingsToolsEngine) async {
        let key = PathKey.normalized(request.workspace)
        guard running else {
            if runs.byClients[key]?.id == request.id { runs.byClients[key] = nil }
            let now = ContinuousClock.now
            runs.endedByClients = runs.endedByClients.filter { _, ended in
                now - ended < RequestKeyMemory.lifetime
            }
            runs.endedByClients[request.id] = now
            return
        }
        // A repeat that came once the engine forgot the call's outcome runs again.
        runs.endedByClients[request.id] = nil
        clientScriptCame(request)
        let settings = await engine.maker.settings(of: request.project, preferences: request.preferences)
        let command =
            switch request.script {
            case .setup: settings.setup
            case .fullSetup: settings.fullSetup
            case .teardown: settings.teardown
            }
        // Re-check after await: the run may have ended meanwhile, and another taken the workspace.
        guard runs.byClients[key]?.id == request.id else { return }
        runs.byClients[key]?.command = RunningSetup.firstLine(of: command ?? "")
    }

    /// `run_workspace_setup`: the setup, or the full setup with `full: true`, of a workspace.
    ///
    /// An agent in a workspace runs its own, the main checkout's agent that of any workspace of the project. Only a
    /// setup the user allowed runs; the answer comes when it ends, or after ``EngineSettingsRuns/answerLimit``. A
    /// workspace of several repositories runs those of its projects, or of the one `named` names. For this Mac's
    /// `window` the engine only decides: the window starts the setup on the workspace's row, with its strip, Stop and
    /// log, and reports how it went (``WorkspaceToolApply/runSetup(_:)``).
    func runSetup(  // swiftlint:disable:this function_parameter_count
        _ arguments: [String: JSONValue],
        named: String?,
        from caller: ToolWorkspace,
        in project: ToolProject,
        _ preferences: ProjectPreferences,
        told: ToldSettings,
        window: WindowCall?,
        on engine: isolated some SettingsToolsEngine
    ) async -> AgentToolAnswer {
        let refuse = { (text: String) in AgentToolAnswer(text: text, isError: true) }
        let full: Bool
        switch Self.runsFull(arguments) {
        case .success(let asked): full = asked
        case .failure(let refusal): return refuse(refusal.message)
        }
        let target: ToolWorkspace
        let creating = { (name: String) in
            Self.createsWorkspace(named: name, in: project, rows: window?.rows, on: engine)
        }
        switch Self.setupTarget(arguments["workspace"]?.stringValue, from: caller, in: project, creating: creating) {
        case .success(let found): target = found
        case .failure(let refusal): return refuse(refusal.message)
        }
        if let group = target.group {
            return await runGroupSetup(
                group,
                in: target,
                only: named,
                full: full,
                of: project,
                told: told,
                window: window,
                on: engine
            )
        }
        if case .failure(let refusal) = Self.settingsProject(named: named, in: project, preferences, told: told) {
            return refuse(refusal.message)
        }
        let facts = SetupFacts(
            settings: await engine.maker.settings(of: project.root, preferences: preferences),
            preferences: preferences,
            lastSetup: await engine.runLog.load().workspaces[target.key]?.setup,
            rows: window?.rows
        )
        if let refusal = setupRefusal(target, of: project.name, facts, full: full, on: engine) {
            return refuse(refusal)
        }
        let limit = runs.answerLimit
        let words = RunSetupWords(
            name: target.name,
            full: full,
            projects: nil,
            project: project.root,
            preferences: window == nil ? preferences : nil,
            wait: limit,
            onRow: window != nil
        )
        if let window {
            let apply = WorkspaceToolApply.RunSetup(workspace: target.key, full: full, projects: nil, wait: limit)
            return engine.applying(.runSetup(apply), words: .runSetup(words), for: window)
        }
        let command = (full ? facts.settings.fullSetup : facts.settings.setup) ?? ""
        let running = startSetup(full ? .fullSetup : .setup, command, in: target, of: project, preferences, on: engine)
        let outcome: WorkspaceToolApplied.Outcome =
            switch await wait(for: running, on: engine) {
            case .ended(let run): .setupRan(run)
            case .stillRunning: .stillRuns
            }
        return await runSetupAnswer(words, outcome, on: engine)
    }

    /// The answer of `run_workspace_setup` once its run ended or outlasted the call, as `words` tell of the call.
    func runSetupAnswer(
        _ words: RunSetupWords,
        _ outcome: WorkspaceToolApplied.Outcome,
        on engine: isolated some SettingsToolsEngine
    ) async -> AgentToolAnswer {
        let command = words.full ? "full setup" : "setup"
        var object: [String: JSONValue]
        switch outcome {
        case .setupRan(nil):
            return AgentToolAnswer(text: WorkspaceSettingsWords.wentAway(words.name, full: words.full), isError: true)
        case .setupRan(let run?) where run.result == .notApproved:
            // The commands or their approval changed since they were read: refused as the check before the run would
            // have, on this Mac's row and on a server alike.
            let kept: ProjectPreferences
            if let told = words.preferences {
                kept = told
            } else {
                kept = await engine.preferences.entry(for: words.project)
            }
            let now = await engine.maker.settings(of: words.project, preferences: kept)
            let commands = WorkspaceSettingsWords.Commands(settings: now, preferences: kept)
            return AgentToolAnswer(text: WorkspaceSettingsWords.notRun(commands), isError: true)
        case .setupRan(let run?):
            object = WorkspaceSettingsWords.setupRun(run)
            object["workspace"] = .string(words.name)
        case .groupRan(let runs):
            object = [
                "workspace": .string(words.name),
                "projects": .array(runs.map { Self.facts(of: $0.run, project: $0.project) }),
            ]
        case .alreadyRunning(let full):
            return AgentToolAnswer(text: WorkspaceSettingsWords.alreadyRunning(words.name, full: full), isError: true)
        case .stillRuns:
            let subject =
                words.projects.map { "The \(command) of \(WorkspaceTaskArguments.list($0)) in \(words.name)" }
                ?? "\(words.name)'s \(command)"
            let seconds = Int(words.wait.components.seconds)
            return AgentToolAnswer(
                text: WorkspaceSettingsWords.stillRuns(subject, seconds: seconds, onRow: words.onRow)
            )
        case .projectAdded, .addFailed, .trialMade, .trialFailed, .children, .childFailed:
            return AgentToolAnswer(text: WorkspaceToolAction.callForgotten, isError: true)
        }
        if words.full { object["full_setup"] = true }
        return AgentToolAnswer(text: BacklogToolAnswers.text(of: .object(object)))
    }

    /// Whether the arguments of `run_workspace_setup` ask for the full setup, or what is wrong with them.
    private static func runsFull(_ arguments: [String: JSONValue]) -> Result<Bool, WorkspaceToolRefusal> {
        let known: Set = ["workspace", "full", "project"]
        if let unknown = arguments.keys.sorted().first(where: { !known.contains($0) }) {
            return .failure(
                WorkspaceToolRefusal(
                    message: "`\(unknown)` is not an argument: pass workspace, or nothing for your own workspace, "
                        + "full and project."
                )
            )
        }
        if let value = arguments["workspace"], !value.isNull, value.stringValue == nil {
            return .failure(
                WorkspaceToolRefusal(
                    message: "`workspace` must be a string: a workspace's name as list_workspaces gives it."
                )
            )
        }
        guard let value = arguments["full"], !value.isNull else { return .success(false) }
        guard case .bool(let full) = value else {
            return .failure(
                WorkspaceToolRefusal(message: "`full` must be true or false: true runs the project's full setup.")
            )
        }
        return .success(full)
    }

    /// What decides whether a workspace's setup may run.
    struct SetupFacts {
        let settings: ProjectWorkspaceSettings
        let preferences: ProjectPreferences
        /// The workspace's last setup in the run log, which a full setup needs to have passed.
        let lastSetup: WorkspaceCommandRun?
        /// What this Mac's window shows of the project's workspaces; `nil` for the agent's own call to `/mcp`.
        let rows: WorkspaceRowsFacts?
    }

    /// The workspace `name` names, the caller's own without one, if the caller may run its setup; `creating` tells a
    /// name of a workspace still being made.
    static func setupTarget(
        _ name: String?,
        from caller: ToolWorkspace,
        in project: ToolProject,
        creating: (String) -> Bool
    ) -> Result<ToolWorkspace, WorkspaceToolRefusal> {
        guard caller.isMain || caller.entry?.kind.isWorkspace == true || caller.group != nil else {
            return .failure(
                WorkspaceToolRefusal(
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
                return .failure(WorkspaceToolRefusal(message: WorkspaceSettingsWords.workspaceRequired))
            }
            target = caller
        } else {
            switch WorkspaceToolAction.lookUp(name, in: project.places) {
            case .success(let found): target = found
            case .failure(let refusal):
                guard project.workspaces(named: name).isEmpty else { return .failure(refusal) }
                if Self.isAgentCopy(named: name, in: project) {
                    return .failure(WorkspaceToolRefusal(message: WorkspaceSettingsWords.agentCopy(name)))
                }
                if creating(name) {
                    return .failure(WorkspaceToolRefusal(message: WorkspaceSettingsWords.stillCreating(name)))
                }
                return .failure(refusal)
            }
        }
        guard !target.isMain else {
            return .failure(WorkspaceToolRefusal(message: WorkspaceSettingsWords.mainRunsNoSetup))
        }
        guard caller.isMain || target.key == caller.key else {
            return .failure(WorkspaceToolRefusal(message: WorkspaceSettingsWords.onlyOwn(caller.name)))
        }
        return .success(target)
    }

    /// True when `name` is the folder of an agent's copy of `project`.
    private static func isAgentCopy(named name: String, in project: ToolProject) -> Bool {
        project.others.contains { other in
            guard case .agent = other.entry?.kind else { return false }
            return other.path.lastPathComponent.lowercased() == name.lowercased()
        }
    }

    /// True when a workspace named `name` is being made in `project`: one this Mac's window makes when it tells its
    /// `rows`, else one the engine's agents asked for.
    private static func createsWorkspace(
        named name: String,
        in project: ToolProject,
        rows: WorkspaceRowsFacts?,
        on engine: isolated some SettingsToolsEngine
    ) -> Bool {
        let asked = name.lowercased()
        if let rows { return rows.creating.contains { $0.name.lowercased() == asked } }
        let named = project.key + "\n" + asked
        return engine.isNamedByCreation(named)
    }

    /// Why the setup, or the full setup with `full`, must not run in `workspace` of the project `project` names now,
    /// `nil` when it may.
    ///
    /// A workspace this Mac's window shows is as its row says: being made or deleted, its setup or full setup running
    /// or waiting for Run this setup?, its setup's strip; beside it only what the engine runs itself counts. Else what
    /// the engine and its clients run, and the run log.
    func setupRefusal(
        _ workspace: ToolWorkspace,
        of project: String,
        _ facts: SetupFacts,
        full: Bool,
        on engine: isolated some SettingsToolsEngine
    ) -> String? {
        let id = workspace.name
        let key = workspace.key
        let byWindow = facts.rows != nil
        let row = facts.rows?.row(at: key)
        if row?.busy == .creating || (!byWindow && engine.editScopes.creatingKeys().contains(key)) {
            return WorkspaceSettingsWords.stillCreating(id)
        }
        if row?.busy == .deleting || engine.foldersBeingRemoved.contains(key) {
            return WorkspaceSettingsWords.beingDeleted(id)
        }
        let running = byWindow ? runs.running[key] : runningSetups()[key]
        if row?.fullSetup == .running || running?.isFull == true {
            return WorkspaceSettingsWords.alreadyRunning(id, full: true)
        }
        if row?.setup == .running || running != nil { return WorkspaceSettingsWords.alreadyRunning(id, full: false) }
        if row?.setup == .waitingForApproval || engine.waitingStarts[key] != nil {
            return WorkspaceSettingsWords.waitsForAnswer(id)
        }
        guard (full ? facts.settings.fullSetup : facts.settings.setup) != nil else {
            return WorkspaceSettingsWords.nothingToRun(project, full: full)
        }
        let block =
            WorkspaceSettingsWords.FullSetupBlock(shown: row?.setup)
            ?? WorkspaceSettingsWords.FullSetupBlock(logged: facts.lastSetup?.result)
        if full, let block { return WorkspaceSettingsWords.fullSetupRefusal(id, block) }
        let commands = WorkspaceSettingsWords.Commands(settings: facts.settings, preferences: facts.preferences)
        // Only commands the user allowed run; asking is the user's to do, on the Mac.
        return commands.runsWithoutAsking ? nil : WorkspaceSettingsWords.notRun(commands)
    }

    /// Starts `script` in `workspace`, counted as running from now until it ends, and records its run.
    ///
    /// - Returns: The run, `nil` when the workspace went away or the project has no such command.
    func startSetup(  // swiftlint:disable:this function_parameter_count
        _ script: WorkspaceScript,
        _ command: String,
        in workspace: ToolWorkspace,
        of project: ToolProject,
        _ preferences: ProjectPreferences,
        on engine: isolated some SettingsToolsEngine
    ) -> Task<WorkspaceCommandRun?, Never> {
        let key = workspace.key
        markRunning(key, RunningSetup(isFull: script == .fullSetup, command: command), on: engine)
        let request = ScriptRequest(
            script: script,
            workspace: workspace.path,
            project: project.root,
            preferences: preferences,
            variables: .marker(projects: nil)
        )
        let maker = engine.maker
        return engine.background.run {
            let ran = await engine.isolated {
                await $0.settingsTools.runStoppable(as: [key], on: $0) {
                    await SettingsTools.runScript(request, with: maker)
                }
            }
            await engine.isolated { await $0.settingsTools.endSetup(key, ran, as: script, on: $0) }
            return ran?.run
        }
    }

    /// Runs the setup `body` runs so that `agent.setupStop` of any of `keys` stops it: its workspace's, and its
    /// folder's for a project of a folder of several repositories.
    func runStoppable(
        as keys: [String],
        on engine: isolated some SettingsToolsEngine,
        _ body: @escaping @Sendable () async -> RanScript?
    ) async -> RanScript? {
        // Naming the engine starts the task on its actor, so only once this call waits: a setup stopped before it
        // starts is cancelled from its first line.
        let run = Task {
            _ = engine
            return await body()
        }
        for key in keys { runs.stops[key] = { run.cancel() } }
        if keys.contains(where: runs.stopped.contains) { run.cancel() }
        let ran = await run.value
        for key in keys { runs.stops[key] = nil }
        return ran
    }

    /// Stops the setup the engine runs in the workspace whose normalized path is `key`, as a client's Stop setup asks;
    /// the setups of a folder of several repositories stop at the project running.
    func stopSetup(at key: String) {
        guard runs.running[key] != nil else { return }
        runs.stopped.insert(key)
        runs.stops[key]?()
    }

    func isStopped(_ key: String) -> Bool {
        runs.stopped.contains(key)
    }

    /// Runs `request` with `maker`, when its workspace is there.
    static func runScript(_ request: ScriptRequest, with maker: DiskWorkspaceMaker) async -> RanScript? {
        guard FileManager.default.fileExists(atPath: request.workspace.path(percentEncoded: false)) else { return nil }
        return await maker.run(request, started: { _ in })
    }

    /// Records a run the engine started and counts its workspace as running no more.
    private func endSetup(
        _ key: String,
        _ ran: RanScript?,
        as script: WorkspaceScript,
        on engine: isolated some SettingsToolsEngine
    ) async {
        defer { markRunning(key, nil, on: engine) }
        guard let ran else { return }
        let command: PendingWorkspaceCommands.Command = script == .fullSetup ? .fullSetup : .setup
        await engine.runLog.change(.record(ran.run, as: command, workspace: key))
    }

    /// How waiting for a setup ended.
    enum SetupWait<Value: Sendable>: Sendable {
        /// The setup ended with this value.
        case ended(Value)
        case stillRunning
    }

    /// Waits for `setup` at most ``EngineSettingsRuns/answerLimit``; the setup goes on after that.
    func wait<Value: Sendable>(for setup: Task<Value, Never>, on engine: isolated some SettingsToolsEngine) async
        -> SetupWait<Value>
    {
        await Self.wait(for: setup, limit: runs.answerLimit)
    }

    private static func wait<Value: Sendable>(
        for setup: Task<Value, Never>,
        limit: Duration
    ) async -> SetupWait<Value> {
        // Not a task group: it would wait for `setup.value`, which a cancel does not end.
        await withCheckedContinuation { (answered: CheckedContinuation<SetupWait<Value>, Never>) in
            let once = OnceAnswer(answered)
            let timer = Task {
                // A cancel is the end of the setup: it answers itself, and a sleep cut short is no limit reached.
                guard (try? await Task.sleep(for: limit)) != nil else { return }
                once.resume(.stillRunning)
            }
            // swiftlint:disable:next unowned_task - the call's own work
            Task {
                let value = await setup.value
                once.resume(.ended(value))
                timer.cancel()
            }
        }
    }
}
