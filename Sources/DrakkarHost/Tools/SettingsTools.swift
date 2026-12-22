import DrakkarModel
import DrakkarProtocol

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
    /// The setups, full setups and teardowns clients run through `workspace.script.run`, by the normalized path of
    /// their workspace, from the moment the call came until the run ended: the Mac's window runs a server's setups
    /// there, and this Mac's.
    var byClients: [String: ClientScriptRun] = [:]
    /// When each of the clients' runs ended, by its id: a repeat of the call that comes after the end is no new run.
    ///
    /// Kept ``RequestKeyMemory/lifetime`` past the end, no shorter than the engine keeps the call's outcome, which was
    /// ready as the run started: a repeat the engine answers from that outcome never counts.
    var endedByClients: [UUID: ContinuousClock.Instant] = [:]
    /// What each client's window told it runs in its workspaces (`workspace.dialogs`), by its connection.
    var toldRunning: [String: [String: WorkspaceRunning]] = [:]
    /// The trials running, or ended with no call told the outcome yet, by the normalized root of their project.
    var trials: [String: EngineTrial] = [:]
    /// The saves sent to the clients, by id, until one answers.
    var saves: [UUID: SettingsSaveAsk] = [:]
    /// How to stop each setup the engine runs, by the normalized path of its workspace, and of its folder for a
    /// project of a folder of several repositories.
    var stops: [String: @Sendable () -> Void] = [:]
    /// The workspaces whose setups a client stopped while they run: a folder of several repositories runs no further
    /// project's.
    var stopped: Set<String> = []
}

/// The preferences the settings tools read: when this Mac's window asks, those its host keeps of each project the
/// window has read; else those the Mac last told.
struct ToldSettings {
    let mac: MacAgentSettings?
    /// What this Mac's window told of its call, `nil` for an agent's own call to `/mcp`.
    let window: SettingsToolFacts?
    /// The preferences the machine keeps of each project of ``window``, by normalized root.
    var kept: [String: ProjectPreferences] = [:]

    /// The preferences of the project at `root`, `nil` when they are not known.
    func preferences(of root: URL) -> ProjectPreferences? {
        guard window != nil else { return mac?.preferences(of: root) }
        return kept[PathKey.normalized(root)]
    }

    /// Why the settings of the project `name` are not known: the window still reads them, or the Mac told none.
    func notKnown(_ name: String) -> String {
        window == nil ? WorkspaceCreationWords.projectSettingsNotTold(name) : WorkspaceSettingsWords.stillReading(name)
    }

    /// The summary's note on a project of the folder whose settings are not known.
    func notKnownNote(_ name: String) -> String {
        window == nil ? WorkspaceCreationWords.projectSettingsNotTold(name) : WorkspaceSettingsWords.stillReadingNote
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
// user allowed, run by the engine in a workspace (`+Setups`); a trial workspace's setup (`+Trials`). In a folder of
// several repositories each project's own settings, setups and trial (`+Groups`). The user keeps the project's settings
// on the Mac, so a save goes to the Mac's window, which saves it as it saves its own agents' (`agentStarts`,
// `settingsSave`): with no Mac connected it is refused. The guide, the settings, the run of a setup and the trial answer
// this Mac's agents too, through its window (`agent.tool`), which tells the preferences and the workspaces as it holds
// them (`SettingsToolFacts`, `WorkspaceRowsFacts`), starts the setup the engine decides on the workspace's row
// (`ToolApplies`) and makes the trial workspace (`+Trials`).
//
// It lives on its engine's actor: what reads or changes it takes that engine.
final class SettingsTools {
    /// The workspace settings tools the engine answers.
    static var names: Set<String> { WorkspaceSettingsMCPTools.names }

    var runs = EngineSettingsRuns()

    func setAnswerLimit(_ limit: Duration) {
        runs.answerLimit = limit
    }

    /// What the window that asks tells of the settings, `nil` for the agent's own call to `/mcp`.
    private static func settingsFacts(of context: ToolContext) -> SettingsToolFacts? {
        if case .pane(.settings(let facts, _)) = context { facts } else { nil }
    }

    func answer(_ call: AgentToolCall, on engine: isolated some SettingsToolsEngine) async -> AgentToolAnswer {
        let (params, place, origin) = (call.params, call.place, call.origin)
        let refuse = { (text: String) in AgentToolAnswer(text: text, isError: true) }
        let folder = URL(filePath: place.folder, directoryHint: .isDirectory)
        let project = await ToolProject.read(
            of: place,
            holding: folder,
            rows: params.context.rows,
            names: WorkspaceTools.workspaceNamed(in: params.arguments),
            on: engine
        )
        let settings = Self.settingsFacts(of: params.context)
        let kept = await keptPreferences(of: settings, on: engine)
        // Re-check after await: the pane may have been forgotten or retired meanwhile.
        guard engine.toolPlace(of: params.agentID) == place else {
            return refuse(DrakkarMCPTools.noPane(params.agentID))
        }
        if params.tool == WorkspaceSettingsMCPTools.workspaceSetupGuide {
            return guide(params.arguments, of: project, on: engine)
        }
        if params.tool == WorkspaceSettingsMCPTools.saveWorkspaceSettings {
            return await saveSettings(params, in: project, on: engine)
        }
        if params.tool == WorkspaceSettingsMCPTools.workspaceSettings,
            let unknown = params.arguments.keys.sorted().first(where: { $0 != "project" })
        {
            let tool = WorkspaceSettingsMCPTools.workspaceSettings
            return refuse("`\(unknown)` is not an argument: \(tool) takes only project.")
        }
        let told = ToldSettings(mac: engine.macSettings, window: settings, kept: kept)
        let (preferences, named): (ProjectPreferences, String?)
        switch Self.asked(params.arguments, of: project, told: told) {
        case .success(let found): (preferences, named) = found
        case .failure(let refusal): return refuse(refusal.message)
        }
        let caller = project.workspace(holding: folder)
        let window = origin.flatMap { origin in
            params.context.rows.map { WindowCall(origin: origin, agentID: params.agentID, rows: $0) }
        }
        switch params.tool {
        case WorkspaceSettingsMCPTools.workspaceSettings:
            return await readSettings(named: named, in: project, preferences, told: told, on: engine)
        case WorkspaceSettingsMCPTools.runWorkspaceSetup:
            return await runSetup(
                params.arguments,
                named: named,
                from: caller,
                in: project,
                preferences,
                told: told,
                window: window,
                on: engine
            )
        case WorkspaceSettingsMCPTools.tryWorkspaceSetup:
            return await trySetup(
                params.arguments,
                named: named,
                from: caller,
                in: project,
                preferences,
                told: told,
                window: window,
                agentID: params.agentID,
                on: engine
            )
        default:
            return refuse(DrakkarMCPTools.noTool(params.tool))
        }
    }

    /// The preferences the machine keeps of each project `window` names, by normalized root; none for an agent's own
    /// call to `/mcp`.
    private func keptPreferences(of window: SettingsToolFacts?, on engine: isolated some SettingsToolsEngine) async
        -> [String: ProjectPreferences]
    {
        var kept: [String: ProjectPreferences] = [:]
        for root in window?.projects.keys.sorted() ?? [] {
            kept[root] = await engine.preferences.entry(for: URL(filePath: root, directoryHint: .isDirectory))
        }
        return kept
    }

    /// The preferences of `project` the Mac told and the project the call names; why the call is refused when the
    /// Mac told none or `project` is no name.
    private static func asked(
        _ arguments: [String: JSONValue],
        of project: ToolProject,
        told: ToldSettings
    ) -> Result<(ProjectPreferences, String?), WorkspaceToolRefusal> {
        if told.window == nil, told.mac == nil {
            return .failure(WorkspaceToolRefusal(message: WorkspaceCreationWords.settingsNotTold))
        }
        guard let preferences = told.preferences(of: project.root) else {
            return .failure(WorkspaceToolRefusal(message: told.notKnown(project.name)))
        }
        switch WorkspaceSettingsArguments.project(arguments["project"]) {
        case .success(let name): return .success((preferences, name))
        case .failure(let error): return .failure(WorkspaceToolRefusal(message: error.message))
        }
    }

    /// `workspace_setup_guide`: the rules of a good setup, with those of a folder of several repositories in one.
    private func guide(
        _ arguments: [String: JSONValue],
        of project: ToolProject,
        on engine: isolated some SettingsToolsEngine
    )
        -> AgentToolAnswer
    {
        if let unknown = arguments.keys.sorted().first {
            let tool = WorkspaceSettingsMCPTools.workspaceSetupGuide
            return AgentToolAnswer(text: "`\(unknown)` is not an argument: \(tool) takes none.", isError: true)
        }
        let guide = WorkspaceSetupGuide.guide(
            folderOfSeveral: project.rootProjects != nil,
            agents: engine.deleter.agents
        )
        return AgentToolAnswer(text: guide)
    }

    /// The project of the folder `project` the call names `named`, the folder's own without a name; why not, when
    /// `project` has no such project or `told` holds nothing of it.
    static func settingsProject(
        named: String?,
        in project: ToolProject,
        _ preferences: ProjectPreferences,
        told: ToldSettings
    ) -> Result<SettingsProject, WorkspaceToolRefusal> {
        let own = SettingsProject(
            root: project.root,
            name: project.name,
            preferences: preferences,
            isPlain: project.rootProjects != nil && !project.rootIsRepository
        )
        guard let named else { return .success(own) }
        guard let roots = project.rootProjects else {
            guard named.lowercased() == project.name.lowercased() else {
                return .failure(WorkspaceToolRefusal(message: WorkspaceSettingsWords.onlyForFolders(project.name)))
            }
            return .success(own)
        }
        guard let found = roots.first(where: { $0.name.lowercased() == named.lowercased() }) else {
            return .failure(
                WorkspaceToolRefusal(
                    message: WorkspaceSettingsWords.unknownProject(named, in: project.name, projects: roots.map(\.name))
                )
            )
        }
        if PathKey.normalized(found.path) == project.key { return .success(own) }
        guard let member = told.preferences(of: found.path) else {
            return .failure(WorkspaceToolRefusal(message: told.notKnown(found.name)))
        }
        return .success(SettingsProject(root: found.path, name: found.name, preferences: member, isPlain: false))
    }

    // MARK: - Reading

    /// `workspace_settings`: the settings of the project `named` names, the folder's summary of its projects without
    /// one in a folder of several repositories.
    private func readSettings(
        named: String?,
        in project: ToolProject,
        _ preferences: ProjectPreferences,
        told: ToldSettings,
        on engine: isolated some SettingsToolsEngine
    ) async -> AgentToolAnswer {
        if named == nil, project.rootProjects != nil {
            let summary = await folderSummary(of: project, preferences, told: told, on: engine)
            return AgentToolAnswer(text: BacklogToolAnswers.text(of: summary))
        }
        switch Self.settingsProject(named: named, in: project, preferences, told: told) {
        case .success(let target):
            let facts = await settingsFacts(of: target, in: project, window: told.window, on: engine)
            return AgentToolAnswer(text: BacklogToolAnswers.text(of: facts))
        case .failure(let refusal):
            return AgentToolAnswer(text: refusal.message, isError: true)
        }
    }

    /// `workspace_settings` of `target`, the folder `project` or one of its projects: the settings as Drakkar applies
    /// them, the machines that hold it, and the last runs of each of its workspaces, as `window` lists them when this
    /// Mac's window asks.
    private func settingsFacts(
        of target: SettingsProject,
        in project: ToolProject,
        window: SettingsToolFacts?,
        on engine: isolated some SettingsToolsEngine
    ) async -> JSONValue {
        var object = await settingsObject(of: target, on: engine)
        if let window {
            let held = window.project(at: target.root)
            if let machines = held?.machines, !machines.isEmpty {
                object["machines"] = .array(machines.map(JSONValue.string))
                object["machines_note"] = .string(WorkspaceSettingsWords.machinesNote)
            }
            let runs = await engine.runLog.load()
            let now = await runningNow(on: engine)
            var json: [String: JSONValue] = [
                "settings": .object(object),
                "workspaces": .array(
                    (held?.workspaces ?? []).map {
                        Self.lastRuns(of: $0.name, runs.workspaces[$0.path], now: now.at($0.path))
                    }
                ),
            ]
            if let removed = runs.removed[PathKey.normalized(target.root)] {
                json["last_teardown_of_a_deleted_workspace"] = Self.teardown(of: removed)
            }
            return .object(json)
        }
        // A project of a folder lists its own workspaces, then its worktrees in the folder's workspaces by their names,
        // as its window does.
        let isMember = target.root != project.root
        let listed =
            isMember
            ? await ToolProject.read(
                of: AgentWorkspace(
                    project: target.root.path(percentEncoded: false),
                    folder: target.root.path(percentEncoded: false),
                    projectName: target.name
                ),
                on: engine
            ) : project
        var shown = listed.workspaces.map { (name: $0.name, key: $0.key) }
        if isMember {
            shown += project.workspaces.compactMap { workspace in
                guard let member = workspace.group?.member(of: target.root) else { return nil }
                return (name: workspace.name, key: PathKey.normalized(member.worktree))
            }
        }
        let runs = await engine.runLog.load()
        let now = await runningNow(on: engine)
        var json: [String: JSONValue] = [
            "settings": .object(object),
            "workspaces": .array(
                shown.map { Self.lastRuns(of: $0.name, runs.workspaces[$0.key], now: now.at($0.key)) }
            ),
        ]
        if let removed = runs.removed[listed.key] {
            json["last_teardown_of_a_deleted_workspace"] = Self.teardown(of: removed)
        }
        return .object(json)
    }

    /// What the last setup, full setup and teardown of the workspace `name` came to, and what of them runs now.
    private static func lastRuns(of name: String, _ runs: WorkspaceLastRuns?, now: WorkspaceRunning?)
        -> JSONValue
    {
        var object: [String: JSONValue] = [
            "workspace": .string(name),
            "setup": runs?.setup.map { .object(WorkspaceSettingsWords.setupRun($0)) } ?? "no run recorded",
        ]
        if let full = runs?.fullSetup { object["full_setup"] = .object(WorkspaceSettingsWords.setupRun(full)) }
        if let teardown = runs?.teardown { object["teardown"] = .object(WorkspaceSettingsWords.run(teardown)) }
        switch now {
        case .fullSetup?: object["now"] = "the full setup is running"
        case .command?: object["now"] = "a setup or teardown is running"
        case nil: break
        }
        return .object(object)
    }

    /// The last teardown of a deleted workspace, with the workspace's name.
    private static func teardown(of removed: RemovedWorkspaceRun) -> JSONValue {
        var teardown = WorkspaceSettingsWords.run(removed.run)
        teardown["workspace"] = .string(removed.workspace)
        return .object(teardown)
    }

    // MARK: - Saving

    /// `save_workspace_settings`: the user keeps the project's settings on the Mac, so the Mac's window saves them as it
    /// saves its own agents', and its answer is the agent's; with no Mac to save them, or one that does not show the
    /// agent's pane, the call is refused.
    private func saveSettings(
        _ params: AgentToolParams,
        in project: ToolProject,
        on engine: isolated some SettingsToolsEngine
    ) async
        -> AgentToolAnswer
    {
        if case .failure(let error) = WorkspaceSettingsArguments.parse(params.arguments) {
            return AgentToolAnswer(text: error.message, isError: true)
        }
        let clients = engine.subscribers(of: .agentStarts).sorted()
        let notSaved = AgentToolAnswer(text: Self.savedOnlyOnTheMac(project), isError: true)
        guard !clients.isEmpty else { return notSaved }
        let save = AgentSettingsSave(id: UUID(), agentID: params.agentID, arguments: params.arguments, client: "")
        let limit = runs.saveLimit
        let answer = await withCheckedContinuation { (answered: CheckedContinuation<AgentToolAnswer?, Never>) in
            runs.saves[save.id] = SettingsSaveAsk(save: save, left: clients, answered: answered)
            askNextClient(save.id, on: engine)
            // swiftlint:disable:next unowned_task - the call's own timer, which ends in a hop into the actor
            Task {
                try? await Task.sleep(for: limit)
                engine.settingsTools.endSave(save.id, with: nil)
            }
        }
        return answer ?? notSaved
    }

    /// Asks the next client of the save `id` to make it, or ends it unsaved when none is left.
    ///
    /// One client at a time: two Macs that show the agent would each save, and the second save would land on the
    /// first's.
    private func askNextClient(_ id: UUID, on engine: isolated some SettingsToolsEngine) {
        guard var ask = runs.saves[id] else { return }
        let connected = engine.subscribers(of: .agentStarts)
        while let next = ask.left.first, !connected.contains(next) { ask.left.removeFirst() }
        guard let client = ask.left.first else { return endSave(id, with: nil) }
        runs.saves[id] = ask
        var save = ask.save
        save.client = client
        engine.publish(.settingsSave(save), key: save.agentID)
        let limit = runs.clientLimit
        // swiftlint:disable:next unowned_task - the call's own timer, which ends in a hop into the actor
        Task {
            try? await Task.sleep(for: limit)
            engine.settingsTools.settingsSaved(AgentSettingsSaved(id: id, answer: nil), by: client, on: engine)
        }
    }

    /// Takes a client's answer to the save `saved` names: `nil` from one that does not show the agent's pane, and the
    /// next client is asked.
    func settingsSaved(_ saved: AgentSettingsSaved, by origin: String, on engine: isolated some SettingsToolsEngine) {
        guard var ask = runs.saves[saved.id], ask.left.first == origin else { return }
        if let answer = saved.answer { return endSave(saved.id, with: answer) }
        ask.left.removeFirst()
        runs.saves[saved.id] = ask
        askNextClient(saved.id, on: engine)
    }

    /// Ends the save `id` with `answer`, once.
    private func endSave(_ id: UUID, with answer: AgentToolAnswer?) {
        runs.saves.removeValue(forKey: id)?.answered.resume(returning: answer)
    }

    /// Asks the next client of each save the client `origin`, gone, was asked to make.
    func clientGone(_ origin: String, on engine: isolated some SettingsToolsEngine) {
        runs.toldRunning[origin] = nil
        for (id, var ask) in runs.saves where ask.left.contains(origin) {
            let wasAsked = ask.left.first == origin
            ask.left.removeAll { $0 == origin }
            runs.saves[id] = ask
            if wasAsked { askNextClient(id, on: engine) }
        }
    }

    /// Why a save of the settings of `project` was not made.
    static func savedOnlyOnTheMac(_ project: ToolProject) -> String {
        "Nothing was saved: Drakkar keeps the workspace settings of \(project.name) on the user's Mac, and no Drakkar "
            + "there showing this agent answered. Ask the user to open \(project.name) in Drakkar on the Mac, then "
            + "try again."
    }
}
