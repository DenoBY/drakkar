import DrakkarCore
import DrakkarModel
import DrakkarServices
import Foundation

/// Answers the automation and connection tools of Drakkar's MCP server (`AutomationMCPTools`).
///
/// The caller is only the pane `X-Drakkar-Agent` names (``AppStore/toolCaller(ofAgent:)``); an unknown or retired pane
/// gets an error. An agent of a project, in a workspace too, reaches only that project's automations, and what it saves
/// belongs to that project; the agent of Scratch reaches them all. Everything saved here waits for the user's Allow
/// (``AutomationsStore/propose(_:prompt:edits:by:)``, ``ConnectionsStore/propose(_:by:)``) and is written to Drakkar's
/// folder on this Mac, never to a repository. Nothing here runs git (SEC-5).
@MainActor
final class AutomationToolBroker {
    weak var app: AppStore?

    /// The most of a run's result an answer holds.
    private static let resultLimit = 50_000

    init(app: AppStore) {
        self.app = app
    }

    /// Where the calling agent runs.
    private struct Caller {
        /// The root of its project; `nil` in Scratch.
        let root: URL?
        let author: AgentKind
        /// How the yellow block names where it runs.
        let place: String

        /// The connections it reaches: those of its project's folders and the shared ones; all of them for Scratch.
        var reach: ConnectionReach {
            root.map(ConnectionReach.project(at:)) ?? .everything
        }
    }

    /// Why a call does nothing; the message goes to the agent.
    private struct Refusal: Error {
        let message: String

        init(_ message: String) {
            self.message = message
        }
    }

    /// Runs tool `tool` for the agent in pane `agentID`.
    func call(tool: String, arguments: [String: JSONValue], agentID: String) async -> MCPToolResult {
        let unknown = MCPToolResult.error("Drakkar has no pane \(agentID); this agent cannot use Drakkar's tools.")
        guard let app, let first = caller(ofAgent: agentID) else { return unknown }
        // The guide reads no automation, so it doesn't wait for them.
        if tool == AutomationMCPTools.automationGuide { return guide(arguments, for: first) }
        guard app.automations.isLoaded else {
            return .error("Drakkar is still reading the automations. Try again in a moment.")
        }
        await app.automations.refresh()
        await app.connections.refresh()
        // Re-check after await: the pane may have gone or retired meanwhile.
        guard let caller = caller(ofAgent: agentID) else { return unknown }
        do throws(Refusal) {
            return try await run(tool, arguments, for: caller)
        } catch {
            return .error(error.message)
        }
    }

    private func run(
        _ tool: String,
        _ arguments: [String: JSONValue],
        for caller: Caller
    ) async throws(Refusal) -> MCPToolResult {
        switch tool {
        case AutomationMCPTools.automationSave: try await save(arguments, for: caller)
        case AutomationMCPTools.automationList: list(for: caller)
        case AutomationMCPTools.automationRun: try await run(arguments, for: caller)
        case AutomationMCPTools.automationResult: try await result(arguments, for: caller)
        case AutomationMCPTools.automationRuns: try await runs(arguments, for: caller)
        case AutomationMCPTools.connectionSave: try await saveConnection(arguments, for: caller)
        case AutomationMCPTools.connectionList: await listConnections(for: caller)
        case AutomationMCPTools.connectionDelete: try await deleteConnection(arguments, for: caller)
        default: .error("Drakkar has no tool \(tool).")
        }
    }

    private func caller(ofAgent agentID: String) -> Caller? {
        switch app?.toolCaller(ofAgent: agentID) {
        case .project(let place):
            // A retired agent's workspace is gone: it may not act.
            guard place.pane.retirement == nil else { return nil }
            let project = (place.project.owner ?? place.project).project
            return Caller(root: project.root, author: place.pane.kind, place: project.name)
        case .scratch(let pane):
            return Caller(root: nil, author: pane.kind, place: ScratchStore.name)
        case nil:
            return nil
        }
    }

    // MARK: - Who sees what

    /// The automations `caller` reaches: of its project, none without one; all of them for Scratch.
    private func visible(to caller: Caller) -> [AutomationEntry] {
        (app?.automations.entries ?? []).filter { isVisible($0, to: caller) }
    }

    private func isVisible(_ entry: AutomationEntry, to caller: Caller) -> Bool {
        guard let root = caller.root else { return true }
        guard let path = entry.automation?.projectPath else { return false }
        return PathKey.normalized(URL(filePath: path, directoryHint: .isDirectory)) == PathKey.normalized(root)
    }

    /// Finds an automation `caller` reaches by its folder, then its name; others might as well not be there.
    private func entry(_ reference: String?, for caller: Caller) throws(Refusal) -> AutomationEntry {
        guard let reference, !reference.isEmpty else { throw Refusal("`automation` is required.") }
        let entries = visible(to: caller)
        let found =
            entries.first { $0.slug == reference }
            ?? entries.first { $0.displayName.caseInsensitiveCompare(reference) == .orderedSame }
        guard let found else {
            throw Refusal("No automation \(reference) here; automation_list shows the ones you can reach.")
        }
        return found
    }

    /// Returns the id of the automation of `entry`.
    ///
    /// A broken automation has none: it can't be run, nor its runs read.
    private func automationID(of entry: AutomationEntry) throws(Refusal) -> UUID {
        guard let id = entry.automation?.id else {
            throw Refusal("\(entry.slug) can't run: \(entry.brokenReason ?? "its settings can't be read").")
        }
        return id
    }

    // MARK: - Reading

    private func list(for caller: Caller) -> MCPToolResult {
        let items = visible(to: caller).map { json(of: $0) }
        return MCPToolResult(text: AgentWorkspaceBroker.text(of: ["automations": .array(items)]))
    }

    /// An automation as the tools show it: its settings as its file has them, and how it stands.
    private func json(of entry: AutomationEntry) -> JSONValue {
        var object: [String: JSONValue] = [
            "automation": .string(entry.slug),
            "name": .string(entry.displayName),
            "folder": .string(entry.folder.path(percentEncoded: false)),
            "ticked": .bool(entry.isEnabled),
        ]
        switch entry.status {
        case .runnable: object["state"] = "ready"
        case .waitsForAllow: object["state"] = "waits_for_allow"
        case .broken(let reason):
            object["state"] = "broken"
            object["reason"] = .string(reason)
        }
        if let lastRun = entry.lastRun { object["last_run"] = .string(Self.time(lastRun)) }
        guard let automation = entry.automation,
            let settings = try? JSONDecoder().decode(JSONValue.self, from: automation.encoded()).objectValue
        else { return .object(object) }
        for key in ["when", "run_first", "run_after", "secret_from", "show_in_inbox", "model", "tools"] {
            if let value = settings[key] { object[key] = value }
        }
        // The file leaves out the default; the list names it.
        object["tasks_at_once"] = .number(Double(automation.tasksAtOnce))
        if let path = automation.projectPath {
            object["project"] = .string(projectName(atPath: path))
            object["project_folder"] = .string(path)
        }
        return .object(object)
    }

    private func projectName(atPath path: String) -> String {
        let root = URL(filePath: path, directoryHint: .isDirectory)
        return app?.knownProject(at: root)?.name ?? root.lastPathComponent
    }

    private static func time(_ date: Date) -> String {
        date.formatted(Date.ISO8601FormatStyle(timeZone: .current))
    }

    private func guide(_ arguments: [String: JSONValue], for caller: Caller) -> MCPToolResult {
        if let unknown = arguments.keys.sorted().first {
            return .error("`\(unknown)` is not an argument: \(AutomationMCPTools.automationGuide) takes none.")
        }
        return MCPToolResult(text: AutomationGuide.guide(inScratch: caller.root == nil))
    }

    // MARK: - Saving

    private func save(_ arguments: [String: JSONValue], for caller: Caller) async throws(Refusal) -> MCPToolResult {
        guard let automations = app?.automations else { throw Refusal(Self.gone) }
        try refuseUnknownKeys(of: arguments, for: caller)
        let existing = arguments["automation"].map { $0.stringValue ?? "" }
        let shown = try existing.map { reference throws(Refusal) in try entry(reference, for: caller) }
        if let shown, shown.automation == nil {
            throw Refusal(
                "\(shown.slug) can't be read: \(shown.brokenReason ?? "its settings are broken"). Ask the user."
            )
        }
        let automation = try settings(from: arguments, replacing: shown?.automation, for: caller)
        try checkReach(of: automation, given: arguments)
        if let problem = automations.nameProblem(automation.name, renaming: shown?.slug) { throw Refusal(problem) }
        let files = try fileEdits(from: arguments)
        let author = AgentChangeAuthor(agent: caller.author, place: caller.place, savedAt: automations.currentMoment)
        let saved: AutomationEntry
        do throws(AutomationActionError) {
            if let shown {
                var edits: [AutomationFolderEdit] = [.settings(automation)]
                if let prompt = arguments["prompt"]?.stringValue {
                    edits.append(.write(path: Automation.promptFileName, data: Data(prompt.utf8)))
                }
                saved = try await automations.propose(edits + files, in: shown.slug, by: author)
            } else {
                let prompt = arguments["prompt"]?.stringValue ?? ""
                saved = try await automations.propose(automation, prompt: prompt, edits: files, by: author)
            }
        } catch {
            throw Refusal(error.description)
        }
        return answer(saved, created: shown == nil)
    }

    private func refuseUnknownKeys(of arguments: [String: JSONValue], for caller: Caller) throws(Refusal) {
        let isProjectGiven = arguments[AutomationMCPTools.projectKey] != nil
        if isProjectGiven, caller.root != nil {
            throw Refusal(
                "An automation you, the agent, save stays in the project you work in: leave out `project`. "
                    + "Other projects' automations are for Scratch."
            )
        }
        let keys = AutomationMCPTools.saveKeys.union([AutomationMCPTools.projectKey])
        if let unknown = arguments.keys.sorted().first(where: { !keys.contains($0) }) {
            throw Refusal("`\(unknown)` isn't a field of automation_save.")
        }
    }

    /// The settings the call asks for: those of `existing` with the fields it gives, checked as if read from the file.
    private func settings(
        from arguments: [String: JSONValue],
        replacing existing: Automation?,
        for caller: Caller
    ) throws(Refusal) -> Automation {
        var object: [String: JSONValue] = [:]
        if let existing {
            guard let data = try? existing.encoded(),
                let read = try? JSONDecoder().decode(JSONValue.self, from: data).objectValue
            else { throw Refusal(Self.gone) }
            object = read
        } else {
            guard arguments["name"]?.stringValue?.isEmpty == false else {
                throw Refusal("`name` is required for a new automation.")
            }
            guard arguments["prompt"]?.stringValue?.isEmpty == false else {
                throw Refusal("`prompt` is required for a new automation.")
            }
            object["id"] = .string(UUID().uuidString.lowercased())
            object["when"] = ["kind": "manual"]
            if let root = caller.root { object["project"] = .string(Self.projectPath(of: root)) }
        }
        for key in Self.settingsKeys {
            if let value = arguments[key] { object[key] = value }
        }
        try checkTools(arguments["tools"])
        if let project = arguments[AutomationMCPTools.projectKey] {
            object[AutomationMCPTools.projectKey] = try projectValue(project)
        }
        do {
            return try Automation.parse(try JSONEncoder().encode(JSONValue.object(object)))
        } catch let error as AutomationFileError {
            throw Refusal(error.description)
        } catch {
            throw Refusal("The settings can't be read: \(error.localizedDescription)")
        }
    }

    /// Refuses tools the call names that would turn nothing on, or `bash` together with a command of its own.
    ///
    /// Only these: the file's own reading lets an automation saved earlier keep running with what it names, and a
    /// call that leaves `tools` out keeps them.
    private func checkTools(_ value: JSONValue?) throws(Refusal) {
        let names = value?.arrayValue?.compactMap(\.stringValue) ?? []
        if let problem = AutomationToolName.problem(in: names) { throw Refusal(problem) }
    }

    /// Refuses tools and a `secret_from` the call names of a folder bound to another project than the automation's.
    ///
    /// Only these, as in ``checkTools(_:)``, unless the call moves it to another project: then all it takes. One saved
    /// earlier stands with its reason in Settings.
    private func checkReach(of automation: Automation, given arguments: [String: JSONValue]) throws(Refusal) {
        guard let snapshot = app?.connections.snapshot else { throw Refusal(Self.gone) }
        let isMoved = arguments[AutomationMCPTools.projectKey] != nil
        let tools = arguments["tools"] == nil && !isMoved ? [] : automation.tools
        let secret = arguments["secret_from"] == nil && !isMoved ? nil : automation.secretFrom
        guard let refused = snapshot.unreachable(tools: tools, secretFrom: secret, projectPath: automation.projectPath),
            let folder = ConnectionName.folder(of: refused.connection)
        else { return }
        throw Refusal(
            "\(refused.connection) can't be used by this automation: its folder \(folder) is bound to another "
                + "project. Leave it out."
        )
    }

    /// The fields of `automation_save` that go to `automation.json` as they are.
    private static let settingsKeys: Set<String> = [
        "name", "when", "missed_within_hours", "run_first", "run_after", "secret_from", "show_in_inbox", "model",
        "tools", "tasks_at_once",
    ]

    /// What `automation.json` holds for the project Scratch's agent names; null or nothing is no project.
    private func projectValue(_ value: JSONValue) throws(Refusal) -> JSONValue {
        guard let reference = value.stringValue, !reference.isEmpty else { return .null }
        guard let app else { throw Refusal(Self.gone) }
        switch app.listedProject(reference) {
        case .success(let project): return .string(Self.projectPath(of: project.root))
        case .failure(let refusal): throw Refusal(refusal.message)
        }
    }

    /// The folder of a project as an automation names it, with no `/` at its end.
    private static func projectPath(of root: URL) -> String {
        let path = root.path(percentEncoded: false)
        return path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
    }

    /// The changes `files` and `delete_files` ask for, checked before anything is written.
    private func fileEdits(from arguments: [String: JSONValue]) throws(Refusal) -> [AutomationFolderEdit] {
        var edits: [AutomationFolderEdit] = []
        for file in arguments["files"]?.arrayValue ?? [] {
            guard let path = file["path"]?.stringValue, let text = file["text"]?.stringValue else {
                throw Refusal("Each of `files` needs its `path` and `text`.")
            }
            try checkFile(path)
            edits.append(.write(path: path, data: Data(text.utf8), executable: file["executable"]?.boolValue))
        }
        for path in arguments["delete_files"]?.arrayValue ?? [] {
            guard let path = path.stringValue else { throw Refusal("`delete_files` is a list of paths.") }
            try checkFile(path)
            edits.append(.delete(path: path))
        }
        return edits
    }

    private func checkFile(_ path: String) throws(Refusal) {
        if let problem = Automation.scriptProblem(path) { throw Refusal("\(path) \(problem).") }
        if path == Automation.fileName {
            throw Refusal("\(Automation.fileName) changes only through the fields of automation_save.")
        }
    }

    private func answer(_ entry: AutomationEntry, created: Bool) -> MCPToolResult {
        let where_ = "It is saved in \(entry.folder.path(percentEncoded: false)) on this Mac, not in your branch."
        let note: String
        switch entry.status {
        case .waitsForAllow:
            note =
                "\(where_) It waits for the user's Allow and does not run until then: tell the user to click Allow in "
                + "Settings › Automations, and call automation_run when they come back to you."
        case .runnable:
            note = "Nothing changed that needs the user's Allow. \(where_)"
        case .broken(let reason):
            note = "\(where_) It can't run: \(reason)"
        }
        let json: JSONValue = [
            "automation": .string(entry.slug),
            "name": .string(entry.displayName),
            "created": .bool(created),
            "waits_for_allow": .bool(entry.allowRequest != nil),
            "note": .string(note),
        ]
        return MCPToolResult(text: AgentWorkspaceBroker.text(of: json))
    }

    // MARK: - Running

    private func run(_ arguments: [String: JSONValue], for caller: Caller) async throws(Refusal) -> MCPToolResult {
        guard let automations = app?.automations else { throw Refusal(Self.gone) }
        let entry = try entry(arguments["automation"]?.stringValue, for: caller)
        let id = try automationID(of: entry)
        guard automations.runningRuns(of: id).isEmpty else {
            throw Refusal("\(entry.displayName) is running already; automation_result tells how it goes.")
        }
        do throws(AutomationActionError) {
            try await automations.runNow(id)
        } catch .waitsForAllow(let name) {
            throw Refusal(
                "\(name) waits for the user's Allow, and nothing of it runs until then: tell the user to click Allow "
                    + "in Settings › Automations, and call again when they come back to you."
            )
        } catch {
            throw Refusal(error.description)
        }
        let json: JSONValue = [
            "automation": .string(entry.slug),
            "started": true,
            "note": "Drakkar is starting it, which can take a moment; automation_result tells how it goes.",
        ]
        return MCPToolResult(text: AgentWorkspaceBroker.text(of: json))
    }

    private func result(_ arguments: [String: JSONValue], for caller: Caller) async throws(Refusal) -> MCPToolResult {
        guard let automations = app?.automations else { throw Refusal(Self.gone) }
        let entry = try entry(arguments["automation"]?.stringValue, for: caller)
        let id = try automationID(of: entry)
        let runs = await automations.runs(of: id)
        var object: [String: JSONValue] = ["automation": .string(entry.slug), "runs": .number(Double(runs.count))]
        if let asked = arguments["run"] {
            guard let reference = asked.stringValue else { throw Refusal("`run` is a run's id from automation_runs.") }
            guard let runID = UUID(uuidString: reference), let run = runs.first(where: { $0.id == runID }) else {
                throw Refusal("Drakkar has no run \(reference) of \(entry.slug); automation_runs lists its runs.")
            }
            object["run"] = .object(await details(of: run, in: automations))
            return MCPToolResult(text: AgentWorkspaceBroker.text(of: .object(object)))
        }
        guard let run = runs.first else {
            object["note"] = "It has no runs yet; one just asked for can take a moment to start."
            return MCPToolResult(text: AgentWorkspaceBroker.text(of: .object(object)))
        }
        object["last_run"] = .object(await details(of: run, in: automations))
        return MCPToolResult(text: AgentWorkspaceBroker.text(of: .object(object)))
    }

    private func runs(_ arguments: [String: JSONValue], for caller: Caller) async throws(Refusal) -> MCPToolResult {
        guard let automations = app?.automations else { throw Refusal(Self.gone) }
        let entry = try entry(arguments["automation"]?.stringValue, for: caller)
        var limit = AutomationMCPTools.runsListed
        if let asked = arguments["limit"] {
            let most = AutomationMCPTools.mostRunsListed
            guard let count = asked.intValue, (1...most).contains(count) else {
                throw Refusal("`limit` is a whole number from 1 to \(most).")
            }
            limit = count
        }
        let id = try automationID(of: entry)
        let runs = await automations.runs(of: id).prefix(limit)
        var tasks: [UUID: Int] = [:]
        for item in app?.inbox.items ?? [] {
            if let run = item.runID { tasks[run, default: 0] += item.planPoints.count }
        }
        let items = runs.map { run in
            var fields = Self.outline(of: run)
            fields["id"] = .string(run.id.uuidString.lowercased())
            fields["task_count"] = .number(Double(tasks[run.id] ?? 0))
            return JSONValue.object(fields)
        }
        let json: JSONValue = ["automation": .string(entry.slug), "runs": .array(items)]
        return MCPToolResult(text: AgentWorkspaceBroker.text(of: json))
    }

    /// What `automation_runs` and `automation_result` both tell of `run`: how it stands, when, and why it failed.
    private static func outline(of run: AutomationRun) -> [String: JSONValue] {
        var fields: [String: JSONValue] = [
            "status": .string(run.status.rawValue),
            "started_at": .string(time(run.startedAt)),
        ]
        if let finished = run.finishedAt { fields["finished_at"] = .string(time(finished)) }
        if let summary = run.summary { fields["summary"] = .string(summary) }
        if let reason = run.reason { fields["reason"] = .string(reason) }
        return fields
    }

    /// What `automation_result` tells of `run`, the last one or the one asked for alike.
    private func details(of run: AutomationRun, in automations: AutomationsStore) async -> [String: JSONValue] {
        var fields = Self.outline(of: run)
        if !run.permissionDenials.isEmpty {
            fields["tools_refused"] = .array(run.permissionDenials.map(JSONValue.string))
        }
        if let text = await automations.result(of: run) {
            fields["result"] = .string(String(text.prefix(Self.resultLimit)))
            if text.count > Self.resultLimit { fields["result_cut"] = true }
        }
        fields.merge(taskFields(of: run)) { _, new in new }
        return fields
    }

    /// What `automation_result` tells of the tasks `run` reported; nothing when it has none.
    private func taskFields(of run: AutomationRun) -> [String: JSONValue] {
        let plan = (app?.inbox.items ?? []).filter { $0.runID == run.id }.flatMap(\.planPoints)
        guard !plan.isEmpty else { return [:] }
        let (tasks, isCut) = Self.tasksJSON(plan)
        return isCut ? ["tasks": .array(tasks), "tasks_cut": true] : ["tasks": .array(tasks)]
    }

    /// The tasks of a run, as many as fit in ``resultLimit``.
    private static func tasksJSON(_ plan: [InboxPlanPoint]) -> (points: [JSONValue], isCut: Bool) {
        var points: [JSONValue] = []
        var used = 0
        for point in plan {
            let fields: [(String, String?)] = [
                ("title", point.title), ("group", point.group), ("severity", point.severity?.rawValue),
                ("tag", point.tag), ("summary", point.summary), ("solution", point.solution),
                ("detail", point.detail),
            ]
            let present = fields.compactMap { key, value in value.map { (key, $0) } }
            used += present.reduce(0) { $0 + $1.1.count }
            if used > resultLimit { return (points, true) }
            points.append(.object(Dictionary(uniqueKeysWithValues: present.map { ($0.0, JSONValue.string($0.1)) })))
        }
        return (points, false)
    }

    // MARK: - Connections

    /// Deletes a connection nothing uses: the agent's word alone may not stop the user's automations.
    private func deleteConnection(
        _ arguments: [String: JSONValue],
        for caller: Caller
    ) async throws(Refusal) -> MCPToolResult {
        guard let app else { throw Refusal(Self.gone) }
        // Another project's connection is not there for the caller, so it is refused as if it were not.
        guard let name = arguments["name"]?.stringValue, app.connections.entry(named: name) != nil,
            app.connections.reaches(name, as: caller.reach)
        else {
            throw Refusal("There is no such connection: connection_list shows them.")
        }
        let users = app.connections.automations(using: name)
        guard users.isEmpty else {
            throw Refusal(
                "\(name) is used by \(users.joined(separator: ", ")): ask the user to delete it in Settings › "
                    + "Connections, or change those automations first."
            )
        }
        do throws(AutomationActionError) {
            try await app.connections.delete(name)
        } catch {
            throw Refusal(error.description)
        }
        let json: JSONValue = [
            "connection": .string(name),
            "deleted": true,
            "note": "The user can undo it for a while from the notice.",
        ]
        return MCPToolResult(text: AgentWorkspaceBroker.text(of: json))
    }

    private func saveConnection(
        _ arguments: [String: JSONValue],
        for caller: Caller
    ) async throws(Refusal) -> MCPToolResult {
        guard let app else { throw Refusal(Self.gone) }
        var arguments = arguments
        let folder = try Self.folder(in: arguments.removeValue(forKey: AutomationMCPTools.folderKey))
        let renamed = try Self.renaming(in: &arguments)
        try checkReach(of: renamed, name: arguments["name"]?.stringValue, folder: folder, for: caller)
        // Checked before the rename, so a refused proposal leaves the connection as it was.
        let connection: Connection?
        do throws(ConnectionProposalError) {
            connection = try renamed.onlyRenames(arguments) ? nil : ConnectionProposal.parse(arguments)
        } catch {
            throw Refusal(error.message)
        }
        try checkHiddenNames(
            of: ConnectionSaveRequest(
                renamed: renamed,
                name: arguments["name"]?.stringValue,
                folder: folder,
                kind: connection?.kind
            ),
            for: caller
        )
        var name = arguments["name"]?.stringValue ?? ""
        if let from = renamed.from { try await rename(from, to: name) }
        let waits: Bool
        if let connection {
            let author = AgentChangeAuthor(
                agent: caller.author,
                place: caller.place,
                savedAt: app.automations.currentMoment
            )
            do throws(AutomationActionError) {
                waits = try await app.connections.propose(connection, by: author)?.change != nil
            } catch {
                let renamedFirst = renamed.from == nil ? "" : "It is renamed, the rest is not saved: "
                throw Refusal(renamedFirst + error.description)
            }
        } else {
            waits = app.connections.entry(named: name)?.change != nil
        }
        if let folder { name = try await file(name, in: folder) }
        let saved = connection ?? app.connections.entry(named: name).flatMap { $0.current ?? $0.allowed }
        var missing: [String] = []
        if let saved { missing = await missingSecrets(of: saved) }
        var note = Self.savedNote(renamedFrom: renamed.from, waits: waits, proposed: connection != nil)
        if !missing.isEmpty {
            note += " Ask the user to set \(missing.joined(separator: ", ")) there: you, the agent, never see a value."
        }
        var json: [String: JSONValue] = [
            "connection": .string(name),
            "waits_for_allow": .bool(waits),
            "secrets_not_set": .array(missing.map(JSONValue.string)),
            "note": .string(note),
        ]
        if let from = renamed.from { json["renamed_from"] = .string(from) }
        if let filed = app.connections.snapshot.folder(of: name) { json["folder"] = .string(filed) }
        return MCPToolResult(text: AgentWorkspaceBroker.text(of: .object(json)))
    }

    /// Refuses what `connection_save` asks of a folder bound to another project.
    ///
    /// That is its connections, a rename into it and a move into it; the words name the folder alone, nothing in it.
    private func checkReach(
        of renamed: Renaming,
        name: String?,
        folder: String?,
        for caller: Caller
    ) throws(Refusal) {
        guard let store = app?.connections else { throw Refusal(Self.gone) }
        if let from = renamed.from, !store.reaches(from, as: caller.reach) {
            throw Refusal("There is no connection \(from) to rename: connection_list shows them.")
        }
        if let name, let named = ConnectionName.folder(of: name),
            !store.snapshot.reaches(folder: named, as: caller.reach)
        {
            throw Refusal("\(Self.foreignFolder(named)) Choose another folder.")
        }
        let target = target(of: folder, store: store)
        if let target: String? = target, let target, !store.snapshot.reaches(folder: target, as: caller.reach) {
            throw Refusal("\(Self.foreignFolder(target)) Choose another folder.")
        }
        try checkBinding(of: renamed, name: name, target: target, store: store)
    }

    /// The folder `connection_save` files into: the folder of that name in any case, `nil` inside for the top level,
    /// `nil` for staying where it is.
    private func target(of folder: String?, store: ConnectionsStore) -> String?? {
        folder.map { folder -> String? in
            guard !folder.isEmpty else { return nil }
            let existing = store.snapshot.folders.first { $0.name.caseInsensitiveCompare(folder) == .orderedSame }
            return existing?.name ?? folder
        }
    }

    /// What one `connection_save` asks for, as the checks before it see it.
    private struct ConnectionSaveRequest {
        var renamed: Renaming
        /// The name it is saved under, the new one of a rename.
        var name: String?
        /// The folder it goes to: `""` for none, `nil` to stay.
        var folder: String?
        /// What it proposes to be, `nil` for a rename alone.
        var kind: ConnectionKind?
    }

    /// Refuses a rename or a move between folders bound differently, Scratch's too: it would carry the connection's
    /// Allow and values to agents and automations the user did not give them to.
    ///
    /// A new connection is not moved: it starts where it is filed.
    private func checkBinding(
        of renamed: Renaming,
        name: String?,
        target: String??,
        store: ConnectionsStore
    ) throws(Refusal) {
        func bindings(_ folder: String?) -> Set<String> {
            Set(folder.map { store.snapshot.bindings(ofFolder: $0).compactMap(ConnectionReach.key) } ?? [])
        }
        let existing = renamed.from ?? name.flatMap { store.entry(named: $0) == nil ? nil : $0 }
        guard let existing else { return }
        let source = ConnectionName.folder(of: existing)
        let renamedInto = name.flatMap(ConnectionName.folder(of:))
        let destination = target ?? renamedInto
        // The rename runs before the move, each on its own: the name it takes on the way counts too.
        let isSame = bindings(source) == bindings(destination) && bindings(source) == bindings(renamedInto)
        guard !isSame else { return }
        throw Refusal(
            "Only the user moves a connection between a folder bound to a project and another folder: ask them to "
                + "move it in Settings › Connections."
        )
    }

    /// Refuses a name that would clash with a connection the caller doesn't reach, without naming that connection.
    private func checkHiddenNames(of request: ConnectionSaveRequest, for caller: Caller) throws(Refusal) {
        guard let store = app?.connections else { throw Refusal(Self.gone) }
        guard let name = request.name else { return }
        let target = target(of: request.folder, store: store)
        let hidden = store.snapshot.shownConnections.filter { !store.reaches($0.name, as: caller.reach) }
        guard !hidden.isEmpty else { return }
        let kind = request.kind ?? store.entry(named: request.renamed.from ?? name)?.shown?.kind
        var candidates = [name]
        if let target { candidates.append(ConnectionName.full(ConnectionName.short(of: name), in: target)) }
        // A name there is takes no new name: nothing to clash.
        for candidate in candidates where store.entry(named: candidate) == nil {
            // A kind not known yet is checked both ways: a server's name and a plain secret's env name.
            for each in kind.map({ [$0] }) ?? [.secret, .ssh(SSHServer(host: "h", user: "u", key: .stored))] {
                guard ConnectionName.problem(naming: candidate, kind: each, among: hidden, folders: []) != nil else {
                    continue
                }
                throw Refusal(
                    "Couldn’t save: the name is taken by a connection in another project's folder. Choose another name."
                )
            }
        }
    }

    /// Why a folder bound to another project is closed to the caller, naming nothing in it.
    private static func foreignFolder(_ folder: String) -> String {
        "\(folder) is a folder of another project, which you, the agent, can't see or change."
    }

    private func rename(_ name: String, to newName: String) async throws(Refusal) {
        guard let store = app?.connections else { throw Refusal(Self.gone) }
        guard store.entry(named: name) != nil else {
            throw Refusal("There is no connection \(name) to rename: connection_list shows them.")
        }
        do throws(AutomationActionError) {
            try await store.rename(name, to: newName)
        } catch {
            throw Refusal(error.description)
        }
    }

    /// What `connection_save` tells the agent it did, before the secrets still to set.
    private static func savedNote(renamedFrom: String?, waits: Bool, proposed: Bool) -> String {
        let renamed = renamedFrom.map {
            "Renamed from \($0), with its values, its Allow and the automations that use it. "
        }
        let rest =
            if !waits {
                "Nothing changed that needs the user's Allow."
            } else if !proposed {
                "An earlier change to it still waits for the user's Allow: tell the user to click Allow in "
                    + "Settings › Connections."
            } else {
                "It is saved in a file on this Mac, not in your branch. It waits for the user's Allow and changes "
                    + "nothing until then: tell the user to click Allow in Settings › Connections."
            }
        return (renamed ?? "") + rest
    }

    /// What `new_name` of `connection_save` asks for.
    private struct Renaming {
        /// The connection renamed, `nil` when the call renames nothing.
        var from: String?

        /// True when the call renames and has nothing else to propose: `kind` alone changes nothing.
        func onlyRenames(_ arguments: [String: JSONValue]) -> Bool {
            from != nil && Set(arguments.keys).isSubset(of: ["name", "kind"])
        }
    }

    /// Takes `new_name` out of the arguments; a rename leaves `name` holding the new name.
    private static func renaming(in arguments: inout [String: JSONValue]) throws(Refusal) -> Renaming {
        guard let value = arguments.removeValue(forKey: AutomationMCPTools.newNameKey), value != .null else {
            return Renaming()
        }
        guard let newName = value.stringValue, !newName.isEmpty else { throw Refusal("`new_name` must be a name.") }
        guard let name = arguments["name"]?.stringValue, !name.isEmpty else {
            throw Refusal("`name` is required: the connection to rename.")
        }
        guard newName != name else { return Renaming() }
        arguments["name"] = .string(newName)
        return Renaming(from: name)
    }

    /// The folder `connection_save` asks for: `""` for none, `nil` to leave the connection where it is.
    private static func folder(in value: JSONValue?) throws(Refusal) -> String? {
        guard let value, value != .null else { return nil }
        guard let text = value.stringValue else { throw Refusal("`folder` must be text.") }
        if text.isEmpty { return "" }
        guard let name = ConnectionFolder.cleanName(text) else {
            throw Refusal("A folder needs a name; an empty `folder` takes the connection out of its folder.")
        }
        return name
    }

    /// Files a connection as `connection_save` asked: a folder of that name in any case takes it, else a new one.
    ///
    /// - Returns: The connection's full name in the folder.
    private func file(_ connection: String, in folder: String) async throws(Refusal) -> String {
        guard let store = app?.connections else { throw Refusal(Self.gone) }
        let current = store.snapshot.folder(of: connection)
        let renames: [ConnectionRename]
        do throws(AutomationActionError) {
            if folder.isEmpty {
                renames = current == nil ? [] : try await store.move(connection, to: nil)
            } else if let existing = store.snapshot.folders.first(where: {
                $0.name.caseInsensitiveCompare(folder) == .orderedSame
            }) {
                renames = existing.name == current ? [] : try await store.move(connection, to: existing.name)
            } else {
                renames = try await store.addFolder(folder, moving: connection)
            }
        } catch {
            throw Refusal("The connection is saved, but not filed: \(error.description)")
        }
        return renames.first { $0.from == connection }?.to ?? connection
    }

    private func missingSecrets(of connection: Connection) async -> [String] {
        var missing: [String] = []
        for secret in connection.secretNames {
            let isSet: Bool
            do throws(AutomationActionError) {
                isSet = try await app?.connections.hasValue(secret, in: connection.name) ?? false
            } catch {
                // Keychain can't tell: the user sees it on the page.
                isSet = false
            }
            if !isSet { missing.append(secret) }
        }
        return missing
    }

    private func listConnections(for caller: Caller) async -> MCPToolResult {
        guard let store = app?.connections else { return .error(Self.gone) }
        var items: [JSONValue] = []
        // In the order of the user's list, so the agent names them as the user sees them.
        for entry in store.snapshot.listed where store.reaches(entry.name, as: caller.reach) {
            items.append(await json(of: entry, in: store))
        }
        return MCPToolResult(text: AgentWorkspaceBroker.text(of: ["connections": .array(items)]))
    }

    /// A connection as the tools show it: settings can hold what was pasted, so only what names no value.
    private func json(of entry: ConnectionEntry, in store: ConnectionsStore) async -> JSONValue {
        var object: [String: JSONValue] = [
            "connection": .string(entry.name),
            "waits_for_allow": .bool(entry.change != nil),
        ]
        if let folder = store.snapshot.folder(of: entry.name) { object["folder"] = .string(folder) }
        guard let connection = entry.current ?? entry.allowed else { return .object(object) }
        switch connection.kind {
        case .mcpStdio(let server):
            object["kind"] = "mcp"
            object["command"] = .string(server.command)
        case .mcpHTTP(let server):
            object["kind"] = "mcp"
            if let host = URLComponents(string: server.url)?.host { object["host"] = .string(host) }
        case .ssh(let server):
            object["kind"] = "ssh"
            object["host"] = .string(server.host)
            object["user"] = .string(server.user)
            object["port"] = .number(Double(server.port))
        case .secret:
            object["kind"] = "secret"
        }
        let missing = await missingSecrets(of: connection)
        object["secrets"] = .array(
            connection.secretNames.map { ["name": .string($0), "set": .bool(!missing.contains($0))] }
        )
        if let tools = store.tools[entry.name] {
            object["tools"] = .array(tools.map { .string($0.name) })
        }
        return .object(object)
    }

    private static let gone = "Drakkar is closing."
}
