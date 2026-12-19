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

/// A save of an agent's workspace settings the engine asks its clients to make, one at a time.
struct SettingsSaveAsk {
    let save: AgentSettingsSave
    /// The clients that follow `agentStarts` and were not asked yet, in the order they are asked.
    var left: [String]
    let answered: CheckedContinuation<AgentToolAnswer?, Never>
}

// The workspace settings tools of a server's agent (`/mcp`): the guide; the settings as the project's files and the
// preferences the Mac last told make them (`agent.settings`), with each workspace's last runs; a setup or full setup the
// user allowed, run by the engine in a workspace; a trial workspace's setup. In a folder of several repositories each
// project's own settings, setups and trial (`+GroupSettingsTools`). The user keeps the project's settings on the Mac,
// so a save goes to the Mac's window, which saves it as it saves its own agents' (`agentStarts`, `settingsSave`): with
// no Mac connected it is refused. The guide, the settings, the run of a setup and the trial answer this Mac's agents
// too, through its window (`agent.tool`), which tells the preferences and the workspaces as it holds them
// (`SettingsToolFacts`, `WorkspaceRowsFacts`), starts the setup the engine decides on the workspace's row
// (`HostEngine+ToolApply`) and makes the trial workspace (`HostEngine+TrialApply`).
extension HostEngine {
    /// The workspace settings tools the engine answers.
    static let settingsToolNames = WorkspaceSettingsMCPTools.names

    /// What the window that asks tells of the settings, `nil` for the agent's own call to `/mcp`.
    private static func settingsFacts(of context: ToolContext) -> SettingsToolFacts? {
        if case .pane(.settings(let facts, _)) = context { facts } else { nil }
    }

    /// Runs workspace settings tool `params.tool` for the agent placed in `place`, for the client `origin`, `nil` for
    /// the agent's own call to `/mcp`.
    func answerSettingsTool(_ params: AgentToolParams, at place: AgentWorkspace, origin: String?) async
        -> AgentToolAnswer
    {
        let refuse = { (text: String) in AgentToolAnswer(text: text, isError: true) }
        let folder = URL(filePath: place.folder, directoryHint: .isDirectory)
        let project = await toolProject(
            of: place,
            holding: folder,
            rows: params.context.rows,
            names: Self.workspaceNamed(in: params.arguments)
        )
        let settings = Self.settingsFacts(of: params.context)
        let kept = await keptPreferences(of: settings)
        // Re-check after await: the pane may have been forgotten or retired meanwhile.
        guard toolPlace(of: params.agentID) == place else { return refuse(Self.unknownPane(params.agentID)) }
        if params.tool == WorkspaceSettingsMCPTools.workspaceSetupGuide { return guide(params.arguments, of: project) }
        if params.tool == WorkspaceSettingsMCPTools.saveWorkspaceSettings {
            return await saveSettings(params, in: project)
        }
        if params.tool == WorkspaceSettingsMCPTools.workspaceSettings,
            let unknown = params.arguments.keys.sorted().first(where: { $0 != "project" })
        {
            let tool = WorkspaceSettingsMCPTools.workspaceSettings
            return refuse("`\(unknown)` is not an argument: \(tool) takes only project.")
        }
        let told = ToldSettings(mac: flows.macSettings, window: settings, kept: kept)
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
            return await readSettings(named: named, in: project, preferences, told: told)
        case WorkspaceSettingsMCPTools.runWorkspaceSetup:
            return await runSetup(
                params.arguments,
                named: named,
                from: caller,
                in: project,
                preferences,
                told: told,
                window: window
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
                agentID: params.agentID
            )
        default:
            return refuse(DrakkarMCPTools.noTool(params.tool))
        }
    }

    /// The preferences the machine keeps of each project `window` names, by normalized root; none for an agent's own
    /// call to `/mcp`.
    private func keptPreferences(of window: SettingsToolFacts?) async -> [String: ProjectPreferences] {
        var kept: [String: ProjectPreferences] = [:]
        for root in window?.projects.keys.sorted() ?? [] {
            kept[root] = await preferences.entry(for: URL(filePath: root, directoryHint: .isDirectory))
        }
        return kept
    }

    /// The preferences of `project` the Mac told and the project the call names; why the call is refused when the
    /// Mac told none or `project` is no name.
    private static func asked(
        _ arguments: [String: JSONValue],
        of project: ToolProject,
        told: ToldSettings
    ) -> Result<(ProjectPreferences, String?), WorkspaceRefusal> {
        if told.window == nil, told.mac == nil {
            return .failure(WorkspaceRefusal(message: WorkspaceCreationWords.settingsNotTold))
        }
        guard let preferences = told.preferences(of: project.root) else {
            return .failure(WorkspaceRefusal(message: told.notKnown(project.name)))
        }
        switch WorkspaceSettingsArguments.project(arguments["project"]) {
        case .success(let name): return .success((preferences, name))
        case .failure(let error): return .failure(WorkspaceRefusal(message: error.message))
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

    /// The project of the folder `project` the call names `named`, the folder's own without a name; why not, when
    /// `project` has no such project or the Mac told nothing of it.
    func settingsProject(
        named: String?,
        in project: ToolProject,
        _ preferences: ProjectPreferences,
        told: ToldSettings? = nil
    ) -> Result<SettingsProject, WorkspaceRefusal> {
        let own = SettingsProject(
            root: project.root,
            name: project.name,
            preferences: preferences,
            isPlain: project.rootProjects != nil && !project.rootIsRepository
        )
        guard let named else { return .success(own) }
        guard let roots = project.rootProjects else {
            guard named.lowercased() == project.name.lowercased() else {
                return .failure(WorkspaceRefusal(message: WorkspaceSettingsWords.onlyForFolders(project.name)))
            }
            return .success(own)
        }
        guard let found = roots.first(where: { $0.name.lowercased() == named.lowercased() }) else {
            return .failure(
                WorkspaceRefusal(
                    message: WorkspaceSettingsWords.unknownProject(named, in: project.name, projects: roots.map(\.name))
                )
            )
        }
        if PathKey.normalized(found.path) == project.key { return .success(own) }
        let told = told ?? ToldSettings(mac: flows.macSettings, window: nil)
        guard let member = told.preferences(of: found.path) else {
            return .failure(WorkspaceRefusal(message: told.notKnown(found.name)))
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
        told: ToldSettings
    ) async -> AgentToolAnswer {
        if named == nil, project.rootProjects != nil {
            let summary = await folderSummary(of: project, preferences, told: told)
            return AgentToolAnswer(text: BacklogToolAnswers.text(of: summary))
        }
        switch settingsProject(named: named, in: project, preferences, told: told) {
        case .success(let target):
            let facts = await settingsFacts(of: target, in: project, window: told.window)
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
        window: SettingsToolFacts?
    ) async -> JSONValue {
        var object = await settingsObject(of: target)
        if let window {
            let held = window.project(at: target.root)
            if let machines = held?.machines, !machines.isEmpty {
                object["machines"] = .array(machines.map(JSONValue.string))
                object["machines_note"] = .string(WorkspaceSettingsWords.machinesNote)
            }
            let runs = await runLog.load()
            let now = await runningNow()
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
            ? await toolProject(
                of: AgentWorkspace(
                    project: target.root.path(percentEncoded: false),
                    folder: target.root.path(percentEncoded: false),
                    projectName: target.name
                )
            ) : project
        var shown = listed.workspaces.map { (name: $0.name, key: $0.key) }
        if isMember {
            shown += project.workspaces.compactMap { workspace in
                guard let member = workspace.group?.member(of: target.root) else { return nil }
                return (name: workspace.name, key: PathKey.normalized(member.worktree))
            }
        }
        let runs = await runLog.load()
        let now = await runningNow()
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

    // MARK: - Running

    /// Sets how long `run_workspace_setup` and `try_workspace_setup` wait for the setup before they answer that it still
    /// runs.
    package func setSetupAnswerLimit(_ limit: Duration) {
        settingsRuns.answerLimit = limit
    }

    /// The setups and full setups running on the machine, by the normalized path of their workspace: the engine's own
    /// and those its clients run.
    func runningSetups() -> [String: RunningSetup] {
        let byClients = settingsRuns.byClients.compactMapValues { run in
            run.script == .teardown ? nil : RunningSetup(isFull: run.script == .fullSetup, command: run.command)
        }
        return byClients.merging(settingsRuns.running) { _, own in own }
    }

    /// Counts the setup or full setup the engine runs in the workspace whose normalized path is `key` as running, or
    /// with `nil` as no longer running, and tells the clients: the Mac's window knows of it as of its own.
    func markRunning(_ key: String, _ setup: RunningSetup?) {
        settingsRuns.running[key] = setup
        if setup == nil { settingsRuns.stopped.remove(key) }
        if let setup {
            let running = HostRunningSetup(workspace: key, isFull: setup.isFull, command: setup.command)
            publish(.setupRunning(running), key: key)
        } else {
            publish(.setupEnded, key: key)
        }
    }

    /// Counts the setup, full setup or teardown of `request`, which a client runs, as running from now until its run
    /// ended (``clientScript(_:running:)``), unless it ended already.
    func clientScriptCame(_ request: ScriptRequest) {
        guard settingsRuns.endedByClients[request.id] == nil else { return }
        let key = PathKey.normalized(request.workspace)
        guard settingsRuns.byClients[key]?.id != request.id else { return }
        settingsRuns.byClients[key] = ClientScriptRun(id: request.id, script: request.script)
    }

    /// Counts the setup, full setup or teardown of `request`, which a client runs, as running with its command, or
    /// with `running` false as ended.
    func clientScript(_ request: ScriptRequest, running: Bool) async {
        let key = PathKey.normalized(request.workspace)
        guard running else {
            if settingsRuns.byClients[key]?.id == request.id { settingsRuns.byClients[key] = nil }
            let now = ContinuousClock.now
            settingsRuns.endedByClients = settingsRuns.endedByClients.filter { _, ended in
                now - ended < RequestKeyMemory.lifetime
            }
            settingsRuns.endedByClients[request.id] = now
            return
        }
        // A repeat that came once the engine forgot the call's outcome runs again.
        settingsRuns.endedByClients[request.id] = nil
        clientScriptCame(request)
        let settings = await maker.settings(of: request.project, preferences: request.preferences)
        let command =
            switch request.script {
            case .setup: settings.setup
            case .fullSetup: settings.fullSetup
            case .teardown: settings.teardown
            }
        // Re-check after await: the run may have ended meanwhile, and another taken the workspace.
        guard settingsRuns.byClients[key]?.id == request.id else { return }
        settingsRuns.byClients[key]?.command = RunningSetup.firstLine(of: command ?? "")
    }

    /// `run_workspace_setup`: the setup, or the full setup with `full: true`, of a workspace.
    ///
    /// An agent in a workspace runs its own, the main checkout's agent that of any workspace of the project. Only a
    /// setup the user allowed runs; the answer comes when it ends, or after ``EngineSettingsRuns/answerLimit``. A
    /// workspace of several repositories runs those of its projects, or of the one `named` names. For this Mac's
    /// `window` the engine only decides: the window starts the setup on the workspace's row, with its strip, Stop and
    /// log, and reports how it went (``WorkspaceToolApply/runSetup(_:)``).
    private func runSetup(  // swiftlint:disable:this function_parameter_count
        _ arguments: [String: JSONValue],
        named: String?,
        from caller: ToolWorkspace,
        in project: ToolProject,
        _ preferences: ProjectPreferences,
        told: ToldSettings,
        window: WindowCall?
    ) async -> AgentToolAnswer {
        let refuse = { (text: String) in AgentToolAnswer(text: text, isError: true) }
        let full: Bool
        switch Self.runsFull(arguments) {
        case .success(let asked): full = asked
        case .failure(let refusal): return refuse(refusal.message)
        }
        let target: ToolWorkspace
        let creating = { (name: String) in self.createsWorkspace(named: name, in: project, rows: window?.rows) }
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
                window: window
            )
        }
        if case .failure(let refusal) = settingsProject(named: named, in: project, preferences, told: told) {
            return refuse(refusal.message)
        }
        let facts = SetupFacts(
            settings: await maker.settings(of: project.root, preferences: preferences),
            preferences: preferences,
            lastSetup: await runLog.load().workspaces[target.key]?.setup,
            rows: window?.rows
        )
        if let refusal = setupRefusal(target, of: project.name, facts, full: full) { return refuse(refusal) }
        let limit = settingsRuns.answerLimit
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
            return applying(.runSetup(apply), words: .runSetup(words), for: window)
        }
        let command = (full ? facts.settings.fullSetup : facts.settings.setup) ?? ""
        let running = startSetup(full ? .fullSetup : .setup, command, in: target, of: project, preferences)
        let outcome: WorkspaceToolApplied.Outcome =
            switch await wait(for: running) {
            case .ended(let run): .setupRan(run)
            case .stillRunning: .stillRuns
            }
        return await runSetupAnswer(words, outcome)
    }

    /// The answer of `run_workspace_setup` once its run ended or outlasted the call, as `words` tell of the call.
    func runSetupAnswer(_ words: RunSetupWords, _ outcome: WorkspaceToolApplied.Outcome) async -> AgentToolAnswer {
        let command = words.full ? "full setup" : "setup"
        var object: [String: JSONValue]
        switch outcome {
        case .setupRan(nil):
            return AgentToolAnswer(text: WorkspaceSettingsWords.wentAway(words.name, full: words.full), isError: true)
        case .setupRan(let run?) where run.result == .notApproved:
            // The commands or their approval changed since they were read: refused as the check before the run would
            // have, on this Mac's row and on a server alike.
            let kept: ProjectPreferences
            if let told = words.preferences { kept = told } else { kept = await preferences.entry(for: words.project) }
            let now = await maker.settings(of: words.project, preferences: kept)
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
            switch WorkspaceToolAction.lookUp(name, in: project.places) {
            case .success(let found): target = found
            case .failure(let refusal):
                guard project.workspaces(named: name).isEmpty else { return .failure(refusal) }
                if Self.isAgentCopy(named: name, in: project) {
                    return .failure(WorkspaceRefusal(message: WorkspaceSettingsWords.agentCopy(name)))
                }
                if creating(name) {
                    return .failure(WorkspaceRefusal(message: WorkspaceSettingsWords.stillCreating(name)))
                }
                return .failure(refusal)
            }
        }
        guard !target.isMain else { return .failure(WorkspaceRefusal(message: WorkspaceSettingsWords.mainRunsNoSetup)) }
        guard caller.isMain || target.key == caller.key else {
            return .failure(WorkspaceRefusal(message: WorkspaceSettingsWords.onlyOwn(caller.name)))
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
    func createsWorkspace(named name: String, in project: ToolProject, rows: WorkspaceRowsFacts?) -> Bool {
        let asked = name.lowercased()
        if let rows { return rows.creating.contains { $0.name.lowercased() == asked } }
        let named = project.key + "\n" + asked
        return childStarts.reserved.contains(named) || childStarts.made[named] != nil
    }

    /// Why the setup, or the full setup with `full`, must not run in `workspace` of the project `project` names now,
    /// `nil` when it may.
    ///
    /// A workspace this Mac's window shows is as its row says: being made or deleted, its setup or full setup running
    /// or waiting for Run this setup?, its setup's strip; beside it only what the engine runs itself counts. Else what
    /// the engine and its clients run, and the run log.
    func setupRefusal(_ workspace: ToolWorkspace, of project: String, _ facts: SetupFacts, full: Bool)
        -> String?
    {
        let id = workspace.name
        let key = workspace.key
        let byWindow = facts.rows != nil
        let row = facts.rows?.row(at: key)
        if row?.busy == .creating || (!byWindow && editScopes.creatingKeys().contains(key)) {
            return WorkspaceSettingsWords.stillCreating(id)
        }
        if row?.busy == .deleting || deletes.removing.contains(key) { return WorkspaceSettingsWords.beingDeleted(id) }
        let running = byWindow ? settingsRuns.running[key] : runningSetups()[key]
        if row?.fullSetup == .running || running?.isFull == true {
            return WorkspaceSettingsWords.alreadyRunning(id, full: true)
        }
        if row?.setup == .running || running != nil { return WorkspaceSettingsWords.alreadyRunning(id, full: false) }
        if row?.setup == .waitingForApproval || childStarts.waiting[key] != nil {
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
        return background.run {
            let ran = await self.runStoppable(as: [key]) { await self.runScript(request) }
            await self.endSetup(key, ran, as: script)
            return ran?.run
        }
    }

    /// Runs the setup `body` runs so that `agent.setupStop` of any of `keys` stops it: its workspace's, and its
    /// folder's for a project of a folder of several repositories.
    func runStoppable(as keys: [String], _ body: @escaping @Sendable () async -> RanScript?) async -> RanScript? {
        let run = Task { await body() }
        for key in keys { settingsRuns.stops[key] = { run.cancel() } }
        if keys.contains(where: settingsRuns.stopped.contains) { run.cancel() }
        let ran = await run.value
        for key in keys { settingsRuns.stops[key] = nil }
        return ran
    }

    /// Stops the setup the engine runs in the workspace whose normalized path is `key`, as a client's Stop setup asks;
    /// the setups of a folder of several repositories stop at the project running.
    func stopSetup(at key: String) {
        guard settingsRuns.running[key] != nil else { return }
        settingsRuns.stopped.insert(key)
        settingsRuns.stops[key]?()
    }

    /// Runs `request` with the maker, when its workspace is there.
    nonisolated func runScript(_ request: ScriptRequest) async -> RanScript? {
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
    enum SetupWait<Value: Sendable>: Sendable {
        /// The setup ended with this value.
        case ended(Value)
        case stillRunning
    }

    /// Waits for `setup` at most ``EngineSettingsRuns/answerLimit``; the setup goes on after that.
    func wait<Value: Sendable>(for setup: Task<Value, Never>) async -> SetupWait<Value> {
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
                // A cancel is the end of the setup: it answers itself, and a sleep cut short is no limit reached.
                guard (try? await Task.sleep(for: limit)) != nil else { return }
                once.resume(.stillRunning)
            }
            Task {
                let value = await setup.value
                once.resume(.ended(value))
                timer.cancel()
            }
        }
    }

    // MARK: - Trial

    /// `try_workspace_setup`: a trial workspace's setup.
    ///
    /// Makes a trial workspace `setup-trial-N` without an agent, runs its setup, deletes it as an agent's Delete does,
    /// and answers how the setup and the Delete went. One trial runs per project at a time: a call while one runs waits
    /// for that one. For this Mac's `window` the engine decides and deletes: the window makes the trial workspace as
    /// it makes the user's, with its row and Stop (``WorkspaceToolApply/createTrial(_:)``).
    private func trySetup(  // swiftlint:disable:this function_parameter_count
        _ arguments: [String: JSONValue],
        named: String?,
        from caller: ToolWorkspace,
        in project: ToolProject,
        _ preferences: ProjectPreferences,
        told: ToldSettings,
        window: WindowCall?,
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
        releaseLostTrial(of: project, window: window)
        if project.rootProjects != nil {
            return await tryGroupSetup(
                named: named,
                in: project,
                preferences,
                told: told,
                window: window,
                agentID: agentID
            )
        }
        if case .failure(let refusal) = settingsProject(named: named, in: project, preferences, told: told) {
            return refuse(refusal.message)
        }
        if let running = settingsRuns.trials[project.key] {
            return await answer(running, asked: named, key: project.key)
        }
        // This Mac's window makes the trial by its own lists.
        if window == nil, project.layout == nil { return refuse(Self.notReadYet(project)) }
        if let refusal = await trialRefusal(of: project, preferences) { return refuse(refusal) }
        // Re-check after await: a trial may have started meanwhile.
        if let running = settingsRuns.trials[project.key] {
            return await answer(running, asked: named, key: project.key)
        }
        if let window { return await trialApply(TrialPlan(project: project, projects: [], named: named), for: window) }
        guard let layout = project.layout else { return refuse(Self.notReadYet(project)) }
        let trial = background.run { await self.runTrial(in: project, layout: layout, preferences, agentID: agentID) }
        settingsRuns.trials[project.key] = EngineTrial(task: trial)
        return await answer(trial, key: project.key)
    }

    /// Why `project` has no setup a trial may run, `nil` when it has one the user allowed.
    private func trialRefusal(of project: ToolProject, _ preferences: ProjectPreferences) async -> String? {
        let settings = await maker.settings(of: project.root, preferences: preferences)
        guard settings.setup != nil else { return WorkspaceSettingsWords.nothingToTry(project.name) }
        let commands = WorkspaceSettingsWords.Commands(settings: settings, preferences: preferences)
        return commands.runsWithoutAsking ? nil : WorkspaceSettingsWords.notTried(project.name, commands)
    }

    /// Waits for `trial` at most ``EngineSettingsRuns/answerLimit``; the outcome, once told, is forgotten.
    func answer(_ trial: Task<AgentToolAnswer, Never>, key: String) async -> AgentToolAnswer {
        switch await wait(for: trial) {
        case .ended(let answer):
            if settingsRuns.trials[key]?.task == trial { settingsRuns.trials[key] = nil }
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
            let failure = ErrorText.of(DiskWorkspaceMaker.worktreeError(error))
            return AgentToolAnswer(text: WorkspaceSettingsWords.trialNotMade(name, failure), isError: true)
        }
        let trial = ToolWorkspace(name: name, path: prepared.workspace.path, isMain: false, branch: branch)
        let command = await maker.settings(of: project.root, preferences: preferences).setup ?? ""
        let ran = await startSetup(.setup, command, in: trial, of: project, preferences).value
        var object: [String: JSONValue] = ["workspace": .string(name), "setup": WorkspaceSettingsWords.trialRun(ran)]
        object["deleted"] = .string(await deleteTrial(trial, in: project, agentID: agentID))
        return AgentToolAnswer(text: BacklogToolAnswers.text(of: .object(object)))
    }

    /// The first `setup-trial-N` no workspace of `project` goes by, nor one being made named in `creating`, and whose
    /// branch none of `roots`, the project's own repository without them, has.
    func trialName(in project: ToolProject, roots: [URL]? = nil, creating: [String] = []) async -> String {
        var branches: Set<String> = []
        for root in roots ?? [project.root] {
            let refs = (try? await deleter.git.refs(in: root)) ?? []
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
        publish(.settingsSave(save), key: save.agentID)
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
        settingsRuns.toldRunning[origin] = nil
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
}
