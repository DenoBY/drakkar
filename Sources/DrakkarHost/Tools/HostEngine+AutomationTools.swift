import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

// The automation and connection tools for the agents of a server, through `/mcp`: the Mac's window answers its own
// agents' (`AutomationToolBroker`). An agent reaches only the automations of the project it works in, and what it saves
// waits for the user's Allow. Connections change only on the user's Mac, which sends them to its servers: a server's
// agent lists the ones its project reaches.
extension HostEngine {
    /// The automation and connection tools the engine answers.
    static let automationToolNames = AutomationMCPTools.names

    /// The automation tools the agent gets: none on a machine without automations.
    func automationToolDefinitions() -> [MCPTool] {
        automationParts == nil ? [] : AutomationMCPTools.definitions(on: .server)
    }

    /// Runs one of the automation tools for the agent working at `place`.
    func answerAutomationTool(_ params: AgentToolParams, at place: AgentWorkspace) async -> AgentToolAnswer {
        guard let parts = automationParts else {
            return AgentToolAnswer(text: "Drakkar has no tool \(params.tool).", isError: true)
        }
        if params.tool == AutomationMCPTools.automationGuide {
            if let unknown = params.arguments.keys.sorted().first {
                let text = "`\(unknown)` is not an argument: \(AutomationMCPTools.automationGuide) takes none."
                return AgentToolAnswer(text: text, isError: true)
            }
            return AgentToolAnswer(text: AutomationGuide.guide(inScratch: false, on: .server), isError: false)
        }
        do throws(AutomationToolRefusal) {
            let answer = try await automationAnswer(params, at: place, parts: parts)
            return AgentToolAnswer(text: BacklogToolAnswers.text(of: answer), isError: false)
        } catch {
            return AgentToolAnswer(text: error.message, isError: true)
        }
    }

    private func automationAnswer(_ params: AgentToolParams, at place: AgentWorkspace, parts: AutomationRunnerParts)
        async throws(AutomationToolRefusal) -> JSONValue
    {
        let arguments = params.arguments
        let store = parts.store()
        let entries = await store.list()
        // The pane may have retired meanwhile: it changes nothing then.
        guard toolPlace(of: params.agentID) == place else {
            throw AutomationToolRefusal(Self.unknownPane(params.agentID))
        }
        let visible = entries.filter { Self.belongs($0, to: place) }
        switch params.tool {
        case AutomationMCPTools.automationList:
            let name = place.projectName ?? URL(filePath: place.project).lastPathComponent
            return ["automations": .array(visible.map { AutomationToolAnswers.json(of: $0) { _ in name } })]
        case AutomationMCPTools.automationSave:
            return try await saveAutomation(arguments, visible: visible, all: entries, at: place, store: store)
        case AutomationMCPTools.automationRun:
            return try runAutomation(arguments, visible: visible, parts: parts)
        case AutomationMCPTools.automationResult, AutomationMCPTools.automationRuns:
            return try await automationRuns(params.tool, arguments, visible: visible, parts: parts)
        case AutomationMCPTools.connectionList:
            return try await listConnections(at: place)
        case AutomationMCPTools.connectionSave, AutomationMCPTools.connectionDelete:
            throw AutomationToolRefusal(
                "Not changed: you run on a server, and Drakkar changes connections only on the user's Mac, which sends "
                    + "them to its servers. Ask the user to do it in Drakkar's Settings › Connections."
            )
        default:
            throw AutomationToolRefusal("Drakkar has no tool \(params.tool).")
        }
    }

    /// Whether the automation of `entry` belongs to the project the agent works in.
    private static func belongs(_ entry: AutomationEntry, to place: AgentWorkspace) -> Bool {
        guard let path = entry.automation?.projectPath else { return false }
        return pathKey(path) == pathKey(place.project)
    }

    private static func pathKey(_ path: String) -> String {
        PathKey.normalized(URL(filePath: path, directoryHint: .isDirectory))
    }

    private func saveAutomation(
        _ arguments: [String: JSONValue],
        visible: [AutomationEntry],
        all: [AutomationEntry],
        at place: AgentWorkspace,
        store: FileAutomationStore
    ) async throws(AutomationToolRefusal) -> JSONValue {
        try AutomationToolAnswers.refuseUnknownKeys(of: arguments, inProject: true)
        let shown = try arguments["automation"].map { value throws(AutomationToolRefusal) in
            try AutomationToolAnswers.entry(value.stringValue ?? "", among: visible)
        }
        if let shown, shown.automation == nil {
            throw AutomationToolRefusal(
                "\(shown.slug) can't be read: \(shown.brokenReason ?? "its settings are broken"). Ask the user."
            )
        }
        let automation = try AutomationToolAnswers.settings(
            from: arguments,
            replacing: shown?.automation,
            projectPath: AutomationToolAnswers.projectPath(
                of: URL(filePath: place.project, directoryHint: .isDirectory)
            ),
            project: nil
        )
        let wanted = automation.name.trimming(.whitespacesAndNewlines)
        guard !wanted.isEmpty else { throw AutomationToolRefusal("Couldn’t save: the name is empty") }
        if all.contains(where: { $0.slug != shown?.slug && $0.displayName.equalsIgnoringCase(wanted) }) {
            throw AutomationToolRefusal("Couldn’t save: there is already an automation named \(wanted)")
        }
        let files = try AutomationToolAnswers.fileEdits(from: arguments)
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
            throw AutomationToolRefusal(error.description)
        }
        noteAuthor(of: saved, before: shown?.hash, all: all, at: place)
        return AutomationToolAnswers.saved(saved, created: shown == nil, on: AutomationToolMachine.server.name)
    }

    /// Notes which agent saved the version `saved` waits for Allow with, so the window names it on its yellow block;
    /// the same bytes again were not this agent's doing.
    private func noteAuthor(
        of saved: AutomationEntry,
        before: String?,
        all: [AutomationEntry],
        at place: AgentWorkspace
    ) {
        guard let parts = automationParts, let id = saved.automation?.id, let hash = saved.allowRequest?.hash,
            saved.hash != before
        else { return }
        // A server's host starts Claude Code alone.
        let author = AgentChangeAuthor(
            agent: .defaultAgent,
            place: place.projectName ?? URL(filePath: place.project).lastPathComponent,
            savedAt: parts.now()
        )
        let known = Set(all.compactMap(\.automation?.id)).union([id])
        do throws(AutomationStoreError) {
            try parts.places.agentChanges.update(log: parts.log) {
                $0.noteSave(ofAutomation: id, hash: hash, by: author, known: known)
            }
        } catch {
            parts.log.error("Who saved a change was not noted", detail: error.description)
        }
    }

    /// Asks the machine's scheduler for a run, as `Run now` does.
    private func runAutomation(
        _ arguments: [String: JSONValue],
        visible: [AutomationEntry],
        parts: AutomationRunnerParts
    ) throws(AutomationToolRefusal) -> JSONValue {
        let entry = try AutomationToolAnswers.entry(arguments["automation"]?.stringValue, among: visible)
        let id = try AutomationToolAnswers.automationID(of: entry)
        guard case .runnable = entry.status else { throw AutomationToolAnswers.waitsForAllow(entry.displayName) }
        let places = parts.places
        guard !AutomationRunStore(places: places, log: parts.log).running().contains(where: { $0.automationID == id })
        else { throw AutomationToolAnswers.runningAlready(entry) }
        do throws(AutomationStoreError) {
            try AutomationRequestFolder(places: places, log: parts.log).submit(
                .runNow(automationID: id),
                now: parts.now()
            )
        } catch {
            throw AutomationToolRefusal(error.description)
        }
        return AutomationToolAnswers.started(entry)
    }

    private func automationRuns(
        _ tool: String,
        _ arguments: [String: JSONValue],
        visible: [AutomationEntry],
        parts: AutomationRunnerParts
    ) async throws(AutomationToolRefusal) -> JSONValue {
        let entry = try AutomationToolAnswers.entry(arguments["automation"]?.stringValue, among: visible)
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

    /// The connections of the Mac's this server keeps that the automations of the agent's project may turn on: those
    /// bound to no one and those bound to it; settings can hold what was pasted, so only what names no value.
    private func listConnections(at place: AgentWorkspace) async throws(AutomationToolRefusal) -> JSONValue {
        let kept: [SyncedConnection]
        do throws(HostError) {
            kept = try await connectionStore?.list() ?? []
        } catch {
            throw AutomationToolRefusal("Drakkar could not read this server's connections.")
        }
        let items = kept.filter {
            $0.binding.isEmpty || $0.binding.includes(.project(place.project), by: SyncedConnection.rootKey)
        }
        .map { connection in
            var object: [String: JSONValue] = ["connection": .string(connection.name)]
            let definition = connection.definition
            if let kind = definition["kind"]?.stringValue { object["kind"] = .string(kind) }
            for key in ["host", "user", "port"] {
                if let value = definition[key] { object[key] = value }
            }
            if let command = definition["server"]?["command"] { object["command"] = command }
            return JSONValue.object(object)
        }
        return ["connections": .array(items)]
    }
}
