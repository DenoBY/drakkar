import DrakkarLocalFiles
import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The automation tools, the one answer of every machine to the agents of its projects.
///
/// They answer through `/mcp` on a server, and through `agent.tool` for this Mac's window, which tells what only it
/// knows (`AutomationToolFacts`). The window's Scratch asks each machine for its own automations and puts the answers
/// together. An agent of a project reaches the automations of its project, and what it saves waits for the user's
/// Allow. The connection tools have their own answer (`HostEngine+ConnectionTools`).
struct AutomationTools: ToolService {
    static var names: Set<String> { AutomationMCPTools.automationNames }

    /// The machine's automations, `nil` for a host without them.
    let parts: AutomationRunnerParts?
    /// The machine as the guide and a save's answer name it.
    let machine: AutomationToolMachine
    /// The engine, which knows the panes and their agents.
    let link: EngineLink

    var names: Set<String> { Self.names }

    /// Who calls an automation tool.
    private enum AutomationCaller: Equatable {
        /// An agent of a project, where the engine placed its pane.
        case project(AgentWorkspace)
        /// The agent of the Scratch of the window that asks: no project, every automation of the machine.
        case scratch

        /// The main checkout of its project, `nil` in Scratch.
        var project: String? {
            guard case .project(let place) = self else { return nil }
            return place.project
        }
    }

    /// The automations a caller reaches, as the asking window names them.
    private struct AutomationRows {
        /// The rows by folder, and on a machine that is not the window's own Mac by folder and machine.
        let shown: [AutomationEntry]
        /// What the window adds to a folder's name.
        let suffix: String

        /// The folder of the row `entry` on this machine.
        func slug(of entry: AutomationEntry) -> String {
            String(entry.slug.dropLast(suffix.count))
        }
    }

    /// Runs one of the automation tools for the agent working at `call.place`.
    nonisolated(nonsending) func answer(_ call: AgentToolCall) async -> AgentToolAnswer {
        await answer(call.params, as: .project(call.place))
    }

    /// Runs one of the automation tools for the agent of the Scratch of the window that asks.
    nonisolated(nonsending) func answerScratch(_ params: AgentToolParams) async -> AgentToolAnswer {
        await answer(params, as: .scratch)
    }

    private nonisolated(nonsending) func answer(_ params: AgentToolParams, as caller: AutomationCaller) async
        -> AgentToolAnswer
    {
        guard let parts else {
            return AgentToolAnswer(text: DrakkarMCPTools.noTool(params.tool), isError: true)
        }
        if params.tool == AutomationMCPTools.automationGuide {
            if let unknown = params.arguments.keys.sorted().first {
                let text = "`\(unknown)` is not an argument: \(AutomationMCPTools.automationGuide) takes none."
                return AgentToolAnswer(text: text, isError: true)
            }
            let machine = Self.automationFacts(of: params)?.savedOn ?? self.machine
            return AgentToolAnswer(text: AutomationGuide.guide(inScratch: caller == .scratch, on: machine))
        }
        do throws(AutomationToolRefusal) {
            let answer = try await automationAnswer(params, as: caller, parts: parts)
            return AgentToolAnswer(text: BacklogToolAnswers.text(of: answer), isError: false)
        } catch {
            return AgentToolAnswer(text: error.message, isError: true)
        }
    }

    private nonisolated(nonsending) func automationAnswer(
        _ params: AgentToolParams,
        as caller: AutomationCaller,
        parts: AutomationRunnerParts
    ) async throws(AutomationToolRefusal) -> JSONValue {
        let arguments = params.arguments
        let store = parts.store()
        let entries = await store.list()
        // The pane may have retired meanwhile: it changes nothing then.
        if case .project(let place) = caller, await (try? link.engine())?.toolPlace(of: params.agentID) != place {
            throw AutomationToolRefusal(HostEngine.unknownPane(params.agentID))
        }
        let machine = Self.automationFacts(of: params)?.machine
        let suffix = machine.map { AutomationToolAnswers.rowKey("", onMachine: $0.id) } ?? ""
        let rows = AutomationRows(
            shown: entries.filter { Self.reaches($0, caller) }.map { entry in
                var row = entry
                row.slug += suffix
                return row
            },
            suffix: suffix
        )
        switch params.tool {
        case AutomationMCPTools.automationList:
            let projects = Self.automationFacts(of: params)?.projects
            return [
                "automations": .array(
                    rows.shown.map { entry in
                        AutomationToolAnswers.json(of: entry) { Self.projectName(of: $0, among: projects, for: caller) }
                    }
                )
            ]
        case AutomationMCPTools.automationSave:
            return try await saveAutomation(params, rows: rows, all: entries, as: caller, store: store)
        case AutomationMCPTools.automationRun:
            return try await runAutomation(arguments, rows: rows, store: store, parts: parts)
        case AutomationMCPTools.automationResult, AutomationMCPTools.automationRuns:
            return try await automationRuns(params.tool, arguments, rows: rows, parts: parts)
        default:
            throw AutomationToolRefusal(DrakkarMCPTools.noTool(params.tool))
        }
    }

    /// What the window that asks tells of the call, `nil` for the agent's own call to `/mcp`.
    private static func automationFacts(of params: AgentToolParams) -> AutomationToolFacts? {
        switch params.context {
        case .pane(.automation(let facts)), .scratch(.automation(let facts)): facts
        default: nil
        }
    }

    /// Whether `caller` reaches the automation of `entry`: one of its project, any for Scratch.
    private static func reaches(_ entry: AutomationEntry, _ caller: AutomationCaller) -> Bool {
        guard let project = caller.project else { return true }
        guard let path = entry.automation?.projectPath else { return false }
        return pathKey(path) == pathKey(project)
    }

    private static func pathKey(_ path: String) -> String {
        PathKey.normalized(URL(filePath: path, directoryHint: .isDirectory))
    }

    /// The name the tools give the project at `path`: by the window's list, else by the caller's place.
    private static func projectName(of path: String, among projects: [ListedProject]?, for caller: AutomationCaller)
        -> String
    {
        if let projects { return ListedProjects.name(of: path, among: projects) }
        guard case .project(let place) = caller, let name = place.projectName else {
            return URL(filePath: path).lastPathComponent
        }
        return name
    }

    // MARK: - Saving

    private nonisolated(nonsending) func saveAutomation(
        _ params: AgentToolParams,
        rows: AutomationRows,
        all: [AutomationEntry],
        as caller: AutomationCaller,
        store: FileAutomationStore
    ) async throws(AutomationToolRefusal) -> JSONValue {
        let arguments = params.arguments
        let facts = Self.automationFacts(of: params)
        try AutomationToolAnswers.refuseUnknownKeys(of: arguments, inProject: caller != .scratch)
        let shown = try arguments["automation"].map { value throws(AutomationToolRefusal) in
            try AutomationToolAnswers.entry(value.stringValue ?? "", among: rows.shown)
        }
        if let shown, shown.automation == nil {
            throw AutomationToolRefusal(
                "\(shown.slug) can't be read: \(shown.brokenReason ?? "its settings are broken"). Ask the user."
            )
        }
        let automation = try AutomationToolAnswers.settings(
            from: arguments,
            replacing: shown?.automation,
            projectPath: caller.project.map {
                AutomationToolAnswers.projectPath(of: URL(filePath: $0, directoryHint: .isDirectory))
            },
            project: try arguments[AutomationMCPTools.projectKey].map { value throws(AutomationToolRefusal) in
                try Self.projectValue(value, among: facts?.projects ?? [])
            }
        )
        try await checkReach(of: automation, given: arguments)
        let renamed = shown.map(rows.slug(of:))
        let taken = all.filter { $0.slug != renamed }.map(\.displayName) + (facts?.takenNames ?? [])
        if let problem = AutomationToolAnswers.nameProblem(automation.name, takenBy: taken) {
            throw AutomationToolRefusal(problem)
        }
        let files = try AutomationToolAnswers.fileEdits(from: arguments)
        if let machine = facts?.machine {
            throw AutomationToolAnswers.runsElsewhere(shown?.automation?.name ?? automation.name, on: machine.name)
        }
        let saved: AutomationEntry
        do throws(AutomationStoreError) {
            if let shown {
                var edits: [AutomationFolderEdit] = [.settings(automation)]
                if let prompt = arguments["prompt"]?.stringValue {
                    edits.append(.write(path: Automation.promptFileName, data: Data(prompt.utf8)))
                }
                saved = try await store.edit(shown.slug, shown: nil, edits: edits + files)
            } else {
                var entry = try await store.propose(automation, prompt: arguments["prompt"]?.stringValue ?? "")
                if !files.isEmpty { entry = try await store.edit(entry.slug, shown: nil, edits: files) }
                saved = entry
            }
        } catch {
            throw AutomationToolRefusal(error.agentSentence)
        }
        await noteAuthor(of: saved, before: shown?.hash, all: all, by: await author(of: params.agentID, as: caller))
        return AutomationToolAnswers.saved(saved, created: shown == nil, on: (facts?.savedOn ?? machine).name)
    }

    /// Refuses the tools and secrets the call turns on that are not bound to the automation's project.
    ///
    /// Only these, as with the tools `AutomationToolAnswers.settings` checks, unless the call moves it to another
    /// project: then all it takes. One saved earlier stands with its reason in Settings.
    private nonisolated(nonsending) func checkReach(
        of automation: Automation,
        given arguments: [String: JSONValue]
    ) async throws(AutomationToolRefusal) {
        guard let connections = parts?.connections else { return }
        let isMoved = arguments[AutomationMCPTools.projectKey] != nil
        // An old `secret_from` comes in among the tools.
        let keepsTools = arguments["tools"] == nil && arguments["secret_from"] == nil
        let tools = keepsTools && !isMoved ? [] : automation.tools
        guard let refused = await connections.unboundConnection(of: tools, projectPath: automation.projectPath) else {
            return
        }
        throw AutomationToolRefusal(
            "\(refused) can't be used by this automation: it isn't bound to the automation's project. Leave it out, "
                + "or ask the user to bind it to the project in Settings › Connections."
        )
    }

    /// What `automation.json` holds for the project Scratch's agent names by the window's list; null or nothing is no
    /// project.
    private static func projectValue(_ value: JSONValue, among projects: [ListedProject]) throws(AutomationToolRefusal)
        -> JSONValue
    {
        guard let reference = value.stringValue, !reference.isEmpty else { return .null }
        switch ListedProjects.find(reference, among: projects) {
        case .success(let index):
            let root = URL(filePath: projects[index].root, directoryHint: .isDirectory)
            return .string(AutomationToolAnswers.projectPath(of: root))
        case .failure(let refusal):
            throw AutomationToolRefusal(refusal.message)
        }
    }

    /// The agent that saves, as the window's yellow block names it.
    private nonisolated(nonsending) func author(of agentID: String, as caller: AutomationCaller) async
        -> AgentChangeAuthor
    {
        let place: String
        switch caller {
        case .project(let workspace):
            place = workspace.projectName ?? URL(filePath: workspace.project).lastPathComponent
        case .scratch:
            place = AgentChangeAuthor.scratch
        }
        let now = parts?.now() ?? Date()
        let agent = await (try? link.engine())?.agentKind(ofPane: agentID) ?? .defaultAgent
        return AgentChangeAuthor(agent: agent, place: place, savedAt: now)
    }

    /// Notes which agent saved the version `saved` waits for Allow with, so the window names it on its yellow block;
    /// the same bytes again were not this agent's doing.
    private nonisolated(nonsending) func noteAuthor(
        of saved: AutomationEntry,
        before: String?,
        all: [AutomationEntry],
        by author: AgentChangeAuthor
    ) async {
        guard let parts, let id = saved.automation?.id, let hash = saved.allowRequest?.hash,
            saved.hash != before
        else { return }
        let known = Set(all.compactMap(\.automation?.id)).union([id])
        do throws(AutomationStoreError) {
            try await parts.places.agentChanges.updateHoldingLock(log: parts.log) {
                $0.noteSave(ofAutomation: id, hash: hash, by: author, known: known)
            }
        } catch {
            parts.log.error("Who saved a change was not noted", detail: error.description)
        }
    }

    // MARK: - Runs

    /// Asks the machine's scheduler for a run, as `Run now` does: not of one running, nor of a version not allowed.
    private nonisolated(nonsending) func runAutomation(
        _ arguments: [String: JSONValue],
        rows: AutomationRows,
        store: FileAutomationStore,
        parts: AutomationRunnerParts
    ) async throws(AutomationToolRefusal) -> JSONValue {
        let entry = try AutomationToolAnswers.entry(arguments["automation"]?.stringValue, among: rows.shown)
        let id = try AutomationToolAnswers.automationID(of: entry)
        let places = parts.places
        guard !AutomationRunStore(places: places, log: parts.log).running().contains(where: { $0.automationID == id })
        else { throw AutomationToolAnswers.runningAlready(entry) }
        // The folder is read again: Allow is about what is on disk now.
        switch await store.check(id, inFolder: rows.slug(of: entry)) {
        case .ready: break
        case .waitsForAllow: throw AutomationToolAnswers.waitsForAllow(entry.displayName)
        case .refused(let reason): throw AutomationToolRefusal(reason)
        }
        do throws(AutomationStoreError) {
            try AutomationRequestFolder(places: places, log: parts.log).submit(
                .runNow(automationID: id),
                now: parts.now()
            )
        } catch {
            throw AutomationToolRefusal("Couldn't ask for the run: \(error.agentSentence)")
        }
        return AutomationToolAnswers.started(entry)
    }

    private nonisolated(nonsending) func automationRuns(
        _ tool: String,
        _ arguments: [String: JSONValue],
        rows: AutomationRows,
        parts: AutomationRunnerParts
    ) async throws(AutomationToolRefusal) -> JSONValue {
        let entry = try AutomationToolAnswers.entry(arguments["automation"]?.stringValue, among: rows.shown)
        let limit =
            tool == AutomationMCPTools.automationRuns ? try AutomationToolAnswers.runsLimit(arguments["limit"]) : 0
        let id = try AutomationToolAnswers.automationID(of: entry)
        let store = AutomationRunStore(places: parts.places, log: parts.log)
        let runs = store.runs(of: id)
        let items = InboxFolder(places: parts.places).all()
        guard tool == AutomationMCPTools.automationResult else {
            var tasks: [UUID: Int] = [:]
            for item in items {
                if let run = item.runID { tasks[run, default: 0] += item.planPoints.count }
            }
            return AutomationToolAnswers.runs(of: entry, runs.prefix(limit), tasks: tasks)
        }
        var details: (key: String, fields: [String: JSONValue])?
        if let (key, run) = try AutomationToolAnswers.resultRun(of: entry, asked: arguments["run"], runs: runs) {
            let plan = items.filter { $0.runID == run.id }.flatMap(\.planPoints)
            details = (key, AutomationToolAnswers.details(of: run, result: store.result(of: run), plan: plan))
        }
        return AutomationToolAnswers.result(of: entry, count: runs.count, details: details)
    }
}
