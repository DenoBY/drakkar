#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Why an automation tool does nothing; the message goes to the agent.
package struct AutomationToolRefusal: Error, Sendable, Hashable {
    package let message: String

    package init(_ message: String) {
        self.message = message
    }
}

package struct AutomationSaveTarget: Sendable, Hashable {
    package var machine: AutomationToolMachine
    /// The agent of a new automation whose save names none.
    package var newAgent: AgentKind
    /// The agents that can start on the machine, for a save that chooses one; `nil` when any that works there may be.
    package var startable: [AgentKind]?

    package init(machine: AutomationToolMachine, newAgent: AgentKind, startable: [AgentKind]? = nil) {
        self.machine = machine
        self.newAgent = startable.map { $0.leading(with: newAgent).first ?? newAgent } ?? newAgent
        self.startable = startable
    }
}

/// What the automation tools read from their arguments and tell the agent, the same wherever the agent runs: the Mac's
/// window answers its agents, a machine's engine the agents of its server.
package enum AutomationToolAnswers {
    /// The most of a run's result, and of its tasks, an answer holds.
    package static let resultLimit = 50_000

    /// The fields of `automation_save` that go to `automation.json` as they are; `secret_from` of an agent that knows
    /// it from before reads as `secret(<connection>)` among the tools (``Automation/parse(_:)``).
    private static let settingsKeys: Set<String> = [
        "name", "when", "missed_within_hours", "run_first", "run_after", "secret_from", "show_in_inbox", "agent",
        "model", "tools", "tasks_at_once",
    ]

    // MARK: - Reading

    /// An automation as the tools show it: its settings as its file has them, and how it stands.
    ///
    /// - Parameters:
    ///   - entry: The automation's row.
    ///   - projectName: The name of the project at a folder, as the caller's side lists it.
    /// - Returns: Its fields.
    package static func json(of entry: AutomationEntry, projectName: (String) -> String) -> JSONValue {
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
        if let lastRun = entry.lastRun { object["last_run"] = .string(time(lastRun)) }
        guard let automation = entry.automation else { return .object(object) }
        object.merge(settings(of: automation, projectName: projectName)) { _, setting in setting }
        if let asked = entry.asked, !asked.isNew {
            var change = settings(of: asked.automation, projectName: projectName)
            change["name"] = .string(asked.automation.name)
            change["files"] = .array(
                asked.request.changes.filter { !Automation.isSettingsFile($0.path) }.map { file in
                    ["path": .string(file.path), "change": .string(file.kind.word)]
                }
            )
            object["change_waiting_for_allow"] = .object(change)
        }
        return .object(object)
    }

    private static func settings(of automation: Automation, projectName: (String) -> String) -> [String: JSONValue] {
        let fields = automation.fields
        var object = fields.filter { key, _ in
            ["when", "run_first", "run_after", "show_in_inbox", "agent", "model", "tools"].contains(key)
        }
        // The file leaves out the default; the list names it.
        object["tasks_at_once"] = .number(Double(automation.tasksAtOnce))
        if let path = automation.projectPath {
            object["project"] = .string(projectName(path))
            object["project_folder"] = .string(path)
        }
        return object
    }

    /// The key a window gives the row of the automation in folder `slug` on another machine than its own Mac.
    package static func rowKey(_ slug: String, onMachine id: String) -> String {
        "\(slug)@\(id)"
    }

    /// A moment as the tools tell it.
    package static func time(_ date: Date) -> String {
        date.formatted(Date.ISO8601FormatStyle(timeZone: .current))
    }

    /// Finds an automation among those the caller reaches, by its folder, then its name; others might as well not be
    /// there.
    ///
    /// - Throws: ``AutomationToolRefusal`` when none is named or none of them is it.
    package static func entry(_ reference: String?, among entries: [AutomationEntry]) throws(AutomationToolRefusal)
        -> AutomationEntry
    {
        guard let reference, !reference.isEmpty else { throw AutomationToolRefusal("`automation` is required.") }
        let found =
            entries.first { $0.slug == reference }
            ?? entries.first { $0.displayName.equalsIgnoringCase(reference) }
        guard let found else {
            throw AutomationToolRefusal(
                "No automation \(reference) here; automation_list shows the ones you can reach."
            )
        }
        return found
    }

    /// The id of the automation of `entry`; a broken automation has none: it can't be run, nor its runs read.
    package static func automationID(of entry: AutomationEntry) throws(AutomationToolRefusal) -> UUID {
        guard let id = entry.automation?.id else {
            throw AutomationToolRefusal(
                "\(entry.slug) can't run: \(entry.brokenReason ?? "its settings can't be read")."
            )
        }
        return id
    }

    /// The `limit` of `automation_runs`.
    package static func runsLimit(_ value: JSONValue?) throws(AutomationToolRefusal) -> Int {
        guard let value else { return AutomationMCPTools.runsListed }
        let most = AutomationMCPTools.mostRunsListed
        guard let count = value.intValue, (1...most).contains(count) else {
            throw AutomationToolRefusal("`limit` is a whole number from 1 to \(most).")
        }
        return count
    }

    /// What `automation_runs` and `automation_result` both tell of `run`: how it stands, when, and why it failed.
    package static func outline(of run: AutomationRun) -> [String: JSONValue] {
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
    ///
    /// - Parameters:
    ///   - run: The run.
    ///   - result: Its result as its agent wrote it, `nil` for none.
    ///   - plan: The tasks it reported.
    /// - Returns: Its fields.
    package static func details(of run: AutomationRun, result: String?, plan: [InboxPlanPoint]) -> [String: JSONValue] {
        var fields = outline(of: run)
        if !run.permissionDenials.isEmpty {
            fields["tools_refused"] = .array(run.permissionDenials.map(JSONValue.string))
        }
        if let result {
            fields["result"] = .string(String(result.prefix(resultLimit)))
            if result.count > resultLimit { fields["result_cut"] = true }
        }
        guard !plan.isEmpty else { return fields }
        let (tasks, isCut) = tasksJSON(plan)
        fields["tasks"] = .array(tasks)
        if isCut { fields["tasks_cut"] = true }
        return fields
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

    /// The run `automation_result` tells of: the one asked for, or the last one.
    ///
    /// - Parameters:
    ///   - entry: The automation.
    ///   - asked: The `run` argument, `nil` for the last run.
    ///   - runs: Its runs, newest first.
    /// - Returns: The run and the key it goes under, `nil` when it has none.
    /// - Throws: ``AutomationToolRefusal`` for a run it does not have.
    package static func resultRun(of entry: AutomationEntry, asked: JSONValue?, runs: [AutomationRun])
        throws(AutomationToolRefusal) -> (key: String, run: AutomationRun)?
    {
        guard let asked else { return runs.first.map { ("last_run", $0) } }
        guard let reference = asked.stringValue else {
            throw AutomationToolRefusal("`run` is a run's id from automation_runs.")
        }
        guard let runID = UUID(uuidString: reference), let run = runs.first(where: { $0.id == runID }) else {
            throw AutomationToolRefusal(
                "Drakkar has no run \(reference) of \(entry.slug); automation_runs lists its runs."
            )
        }
        return ("run", run)
    }

    /// The answer of `automation_result`.
    ///
    /// - Parameters:
    ///   - entry: The automation.
    ///   - count: How many runs it has.
    ///   - details: The fields of ``resultRun(of:asked:runs:)`` under its key, `nil` when it has no runs.
    /// - Returns: The answer.
    package static func result(
        of entry: AutomationEntry,
        count: Int,
        details: (key: String, fields: [String: JSONValue])?
    ) -> JSONValue {
        var object: [String: JSONValue] = ["automation": .string(entry.slug), "runs": .number(Double(count))]
        if let details {
            object[details.key] = .object(details.fields)
        } else {
            object["note"] = "It has no runs yet; one just asked for can take a moment to start."
        }
        return .object(object)
    }

    /// The answer of `automation_runs`.
    ///
    /// - Parameters:
    ///   - entry: The automation.
    ///   - runs: The runs listed, newest first.
    ///   - tasks: How many tasks each run reported, by run.
    /// - Returns: The answer.
    package static func runs(of entry: AutomationEntry, _ runs: some Sequence<AutomationRun>, tasks: [UUID: Int])
        -> JSONValue
    {
        let items = runs.map { run in
            var fields = outline(of: run)
            fields["id"] = .string(run.id.uuidString.lowercased())
            fields["task_count"] = .number(Double(tasks[run.id] ?? 0))
            return JSONValue.object(fields)
        }
        return ["automation": .string(entry.slug), "runs": .array(items)]
    }

    /// The answer of `automation_run` once the run is asked for.
    package static func started(_ entry: AutomationEntry) -> JSONValue {
        let starting = "Drakkar is starting it, which can take a moment; automation_result tells how it goes."
        let waiting =
            " It runs as it was: your change still waits for the user's Allow in Settings › Automations."
        return [
            "automation": .string(entry.slug),
            "started": true,
            "note": .string(entry.asked == nil ? starting : starting + waiting),
        ]
    }

    /// The refusal of `automation_run` for an automation already running.
    package static func runningAlready(_ entry: AutomationEntry) -> AutomationToolRefusal {
        AutomationToolRefusal("\(entry.displayName) is running already; automation_result tells how it goes.")
    }

    /// The refusal of `automation_run` for a version the user has not allowed.
    package static func waitsForAllow(_ name: String) -> AutomationToolRefusal {
        AutomationToolRefusal(
            "\(name) waits for the user's Allow, and nothing of it runs until then: tell the user to click Allow "
                + "in Settings › Automations, and call again when they come back to you."
        )
    }

    // MARK: - Saving

    /// Refuses a field `automation_save` does not take, and `project` from the agent of a project.
    ///
    /// - Parameters:
    ///   - arguments: The call's arguments.
    ///   - inProject: Whether the caller works in a project, which keeps what it saves.
    /// - Throws: ``AutomationToolRefusal`` naming the field.
    package static func refuseUnknownKeys(of arguments: [String: JSONValue], inProject: Bool)
        throws(AutomationToolRefusal)
    {
        if arguments[AutomationMCPTools.projectKey] != nil, inProject {
            throw AutomationToolRefusal(
                "An automation you, the agent, save stays in the project you work in: leave out `project`. "
                    + "Other projects' automations are for Scratch."
            )
        }
        let keys = AutomationMCPTools.saveKeys.union([AutomationMCPTools.projectKey])
        if let unknown = arguments.keys.sorted().first(where: { !keys.contains($0) }) {
            throw AutomationToolRefusal("`\(unknown)` isn't a field of automation_save.")
        }
    }

    /// The settings the call asks for: those of `existing` with the fields it gives, checked as if read from the file.
    ///
    /// - Parameters:
    ///   - arguments: The call's arguments.
    ///   - existing: The automation it changes, `nil` for a new one.
    ///   - projectPath: The folder of the caller's project, which a new automation belongs to; `nil` in Scratch.
    ///   - project: What `automation.json` holds for the `project` argument Scratch's agent gave, `nil` for none.
    ///   - target: Where it runs, and who runs it when the call names no one.
    /// - Returns: The settings.
    /// - Throws: ``AutomationToolRefusal`` naming what does not read.
    package static func settings(
        from arguments: [String: JSONValue],
        replacing existing: Automation?,
        projectPath: String?,
        project: JSONValue?,
        for target: AutomationSaveTarget
    ) throws(AutomationToolRefusal) -> Automation {
        var object = try startingSettings(from: arguments, replacing: existing, projectPath: projectPath)
        if existing == nil { object["agent"] = .string(target.newAgent.rawValue) }
        // A model is its agent's own.
        if let agent = arguments["agent"], agent != object["agent"] { object["model"] = nil }
        for key in settingsKeys {
            if let value = arguments[key] { object[key] = value }
        }
        // Only tools that would turn nothing on, or `bash` with a command of its own: the file's own reading lets one
        // saved earlier keep running with what it names, and a call that leaves `tools` out keeps them.
        let names = arguments["tools"]?.arrayValue?.compactMap(\.stringValue) ?? []
        if let problem = AutomationToolName.problem(in: names) { throw AutomationToolRefusal(problem) }
        if let project { object[AutomationMCPTools.projectKey] = project }
        let automation: Automation
        do {
            automation = try Automation.parse(try JSONEncoder().encode(JSONValue.object(object)))
        } catch let error as AutomationFileError {
            throw AutomationToolRefusal(ErrorText.of(error))
        } catch {
            throw AutomationToolRefusal("The settings can't be read: \(ErrorText.of(error))")
        }
        try check(automation.agent, tools: names, for: target)
        return automation
    }

    /// A save that repeats the agent it has changes the rest even while that agent can't start.
    package static func choosesAgent(_ arguments: [String: JSONValue], replacing existing: Automation?) -> Bool {
        guard let existing else { return true }
        return arguments["agent"].map { $0.stringValue != existing.agent.rawValue } ?? false
    }

    /// Refuses an agent that runs no automations on the machine or can't start there, and the tools of `names` that are another
    /// agent's own.
    private static func check(_ agent: AgentKind, tools names: [String], for target: AutomationSaveTarget)
        throws(AutomationToolRefusal)
    {
        let machine = target.machine
        let able = AgentKind.offered(for: .automations, onServer: machine == .server)
        guard able.contains(agent) else {
            throw AutomationToolRefusal(
                "\(agent.rawValue) runs no automations on \(machine.name) yet; `agent` can be: "
                    + "\(able.map(\.rawValue).joined(separator: ", "))."
            )
        }
        if let startable = target.startable, !startable.contains(agent) {
            let others = startable.map(\.rawValue).joined(separator: ", ")
            throw AutomationToolRefusal(
                "\(agent.rawValue) is not installed or not signed in on \(machine.name); "
                    + (others.isEmpty
                        ? "no agent is. Ask the user to set one up in Settings › Machines."
                        : "`agent` can be: \(others).")
            )
        }
        let own = agent.definition?.automationTools ?? []
        let foreign = names.first { name in
            switch AutomationToolName(name) {
            case .network?, .webSearch?, .webFetch?, .subagents?: !own.map(\.name).contains(name)
            case .anyCommand?, .command?, .server?, .secret?, nil: false
            }
        }
        if let foreign {
            throw AutomationToolRefusal(
                "\(foreign) is not a tool of \(agent.rawValue), whose own are: "
                    + "\(own.map(\.name).joined(separator: ", "))."
            )
        }
    }

    /// What a save starts from: the settings of `existing`, or those of a new automation of the caller's project.
    private static func startingSettings(
        from arguments: [String: JSONValue],
        replacing existing: Automation?,
        projectPath: String?
    ) throws(AutomationToolRefusal) -> [String: JSONValue] {
        if let existing {
            let fields = existing.fields
            guard !fields.isEmpty else {
                throw AutomationToolRefusal("Drakkar could not read the automation's settings.")
            }
            return fields
        }
        guard arguments["name"]?.stringValue?.isEmpty == false else {
            throw AutomationToolRefusal("`name` is required for a new automation.")
        }
        guard arguments["prompt"]?.stringValue?.isEmpty == false else {
            throw AutomationToolRefusal("`prompt` is required for a new automation.")
        }
        var object: [String: JSONValue] = ["id": .string(UUID().uuidString.lowercased()), "when": ["kind": "manual"]]
        if let projectPath { object["project"] = .string(projectPath) }
        return object
    }

    /// Why `name` can't be an automation's, `nil` when it can.
    ///
    /// - Parameters:
    ///   - name: The name asked for.
    ///   - names: The names taken: those of every automation the user sees, on any machine, but the one renamed.
    /// - Returns: The reason, in the words of the place that shows it.
    package static func nameProblem(_ name: String, takenBy names: [String]) -> String? {
        let wanted = name.trimming(.whitespacesAndNewlines)
        guard !wanted.isEmpty else { return "Couldn’t save: the name is empty" }
        return names.contains { $0.equalsIgnoringCase(wanted) }
            ? "Couldn’t save: there is already an automation named \(wanted)" : nil
    }

    /// The refusal of a change to an automation of another machine than the window's own Mac, which the agent's
    /// author would not be known on.
    ///
    /// - Parameters:
    ///   - name: The automation.
    ///   - machine: The machine, as the user knows it.
    /// - Returns: The refusal.
    package static func runsElsewhere(_ name: String, on machine: String) -> AutomationToolRefusal {
        AutomationToolRefusal(
            "\(name) runs on \(machine): you, the agent, can change only this Mac's automations. Ask the user to "
                + "change it in Automations, or ask an agent on \(machine)."
        )
    }

    /// The folder of a project as an automation names it, with no `/` at its end.
    package static func projectPath(of root: URL) -> String {
        PathKey.plain(root)
    }

    /// The changes `files` and `delete_files` ask for, checked before anything is written.
    ///
    /// - Throws: ``AutomationToolRefusal`` for the first one that may not be made.
    package static func fileEdits(from arguments: [String: JSONValue]) throws(AutomationToolRefusal)
        -> [AutomationFolderEdit]
    {
        var edits: [AutomationFolderEdit] = []
        for file in arguments["files"]?.arrayValue ?? [] {
            guard let path = file["path"]?.stringValue, let text = file["text"]?.stringValue else {
                throw AutomationToolRefusal("Each of `files` needs its `path` and `text`.")
            }
            try checkFile(path)
            edits.append(.write(path: path, data: Data(text.utf8), executable: file["executable"]?.boolValue))
        }
        for path in arguments["delete_files"]?.arrayValue ?? [] {
            guard let path = path.stringValue else { throw AutomationToolRefusal("`delete_files` is a list of paths.") }
            try checkFile(path)
            edits.append(.delete(path: path))
        }
        return edits
    }

    private static func checkFile(_ path: String) throws(AutomationToolRefusal) {
        if let problem = Automation.scriptProblem(path) { throw AutomationToolRefusal("\(path) \(problem).") }
        if Automation.isSettingsFile(path) {
            throw AutomationToolRefusal("\(Automation.fileName) changes only through the fields of automation_save.")
        }
    }

    /// The answer of `automation_save`.
    ///
    /// - Parameters:
    ///   - entry: The row as saved.
    ///   - created: Whether the call made it.
    ///   - machine: Where the folder is, as the agent is told: `this Mac`, `this server`.
    /// - Returns: The answer.
    package static func saved(_ entry: AutomationEntry, created: Bool, on machine: String) -> JSONValue {
        let isAsked = entry.asked.map { !$0.isNew } ?? false
        let where_ = "It is saved in \(entry.folder.path(percentEncoded: false)) on \(machine), not in your branch."
        let note: String
        switch entry.status {
        case _ where isAsked:
            let problem = entry.asked?.problem.map { " Once allowed it can't run: \($0)" } ?? ""
            note = AgentRequestText.notYet(of: "the automation", in: "Settings › Automations") + problem
        case .waitsForAllow:
            note =
                "\(where_) It waits for the user's Allow and does not run until then: tell the user to click Allow in "
                + "Settings › Automations, and call automation_run when they come back to you."
        case .runnable:
            note = "Nothing changed that needs the user's Allow. \(where_)"
        case .broken(let reason):
            note = "\(where_) It can't run: \(reason)"
        }
        return [
            "automation": .string(entry.slug),
            "name": .string(entry.displayName),
            "created": .bool(created),
            "waits_for_allow": .bool(entry.allowRequest != nil || isAsked),
            "note": .string(note),
        ]
    }
}
