import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The MCP server of one run, which its agent starts as a program of its machine's: `Drakkar mcp:run --run <id>` on a
/// Mac, `drakkar-host mcp-run --run <id>` on a server.
///
/// It writes Inbox items and requests atomically and holds nothing between calls: every call reads the run and the
/// automation afresh.
package struct AutomationRunServer: Sendable {
    /// What only the machine knows, which its composition root fills in.
    package struct Machine: Sendable {
        /// The names in the machine's list of projects, read afresh.
        package var projects: @Sendable () async -> [String]
        /// Whether the user lets agents create workspaces, read afresh.
        package var canCreateWorkspaces: @Sendable () async -> Bool
        /// Starts the app in the background, where there is one to start.
        package var wakeApp: @Sendable () async -> Void
        /// Drakkar's version.
        package var serverVersion: String

        package init(
            projects: @escaping @Sendable () async -> [String],
            canCreateWorkspaces: @escaping @Sendable () async -> Bool,
            wakeApp: @escaping @Sendable () async -> Void,
            serverVersion: String
        ) {
            self.projects = projects
            self.canCreateWorkspaces = canCreateWorkspaces
            self.wakeApp = wakeApp
            self.serverVersion = serverVersion
        }
    }

    private let runID: UUID
    private let catalog: any AutomationCatalog
    private let connections: any AutomationConnectionSource
    /// Calls the connections the automation turned on, for its agent.
    private let gateway: any ConnectionGateway
    private let runs: AutomationRunStore
    private let inbox: InboxFolder
    private let requests: AutomationRequestFolder
    private let modes: AutomationModeStore
    private let appIsRunning: @Sendable () -> Bool
    private let machine: Machine
    private let now: @Sendable () -> Date

    /// Creates the server of one run.
    ///
    /// - Parameters:
    ///   - runID: The run, from the command line.
    ///   - parts: The machine's parts of automations, as its scheduler has them.
    ///   - machine: What else only the machine knows.
    package init(runID: UUID, parts: AutomationRunnerParts, machine: Machine) {
        self.runID = runID
        let places = parts.places
        catalog = parts.store()
        connections = parts.connections
        gateway = parts.connections.gateway(forRun: runID)
        runs = AutomationRunStore(places: places, log: parts.log)
        inbox = InboxFolder(places: places)
        requests = AutomationRequestFolder(places: places, log: parts.log)
        modes = AutomationModeStore(places: places)
        appIsRunning = parts.appIsRunning
        self.machine = machine
        now = parts.now
    }

    /// Stops the servers the run's gateway started, as the run's server ends.
    package func stopConnections() async {
        await gateway.stopAll()
    }

    /// The responder that answers this server's messages.
    package var responder: MCPStdioResponder {
        MCPStdioResponder(
            knownTools: [
                AutomationInboxTools.report, AutomationInboxTools.ask, AutomationInboxTools.startTask,
                AutomationMCPTools.connectionList, AutomationMCPTools.connectionCall,
            ],
            serverVersion: machine.serverVersion,
            tools: tools,
            instructions: instructions,
            call: call
        )
    }

    // MARK: - What the agent sees

    /// The run a call belongs to, and its automation as it is on disk now.
    private struct RunContext {
        var run: AutomationRun
        var entry: AutomationEntry

        /// Whether the version on disk is the one allowed.
        var isAllowed: Bool {
            if case .runnable = entry.status { return true }
            return false
        }
    }

    /// What a tool leaves for the user.
    private struct Delivery {
        var kind: InboxItem.Kind
        var title: String
        var body: String
    }

    private func allowedAutomation() async -> RunContext? {
        guard let run = runs.find(runID),
            let entry = await catalog.list().first(where: { $0.automation?.id == run.automationID })
        else { return nil }
        return RunContext(run: run, entry: entry)
    }

    private func tools() async -> [MCPTool] {
        let context = await allowedAutomation()
        let automation = context?.entry.automation
        let names = automation?.projectPath == nil ? await machine.projects() : nil
        var tools = [Self.reportTool(names: names), Self.askTool]
        if context?.isAllowed == true, automation?.tools.contains(AutomationInboxTools.startTaskName) == true {
            tools.append(Self.startTaskTool(names: names))
        }
        if context?.isAllowed == true, let automation,
            !(await connections.connectionServers(of: automation)).isEmpty
        {
            tools.append(Self.connectionListTool)
            tools.append(ConnectionCallTool.definition(isAutomation: true))
        }
        return tools
    }

    /// How the agent reaches what it turned on, and the names of the connections turned off, so it can say what it
    /// missed.
    private func instructions() async -> String? {
        guard let context = await allowedAutomation(), let automation = context.entry.automation else { return nil }
        var parts: [String] = []
        if context.isAllowed {
            let servers = await connections.connectionServers(of: automation)
            if let words = AutomationConnectionWords.instructions(servers: servers, secrets: automation.turnedOnSecrets)
            {
                parts.append(words)
            }
        }
        let turnedOff = await connections.turnedOff(for: automation)
        if !turnedOff.isEmpty {
            parts.append(
                "These connections are turned off for this automation, so you can't use them: "
                    + turnedOff.joined(separator: ", ")
                    + ". If the work can't be done without one of them, say so in your result."
            )
        }
        return parts.isEmpty ? nil : parts.joined(separator: "\n\n")
    }

    /// `connection_list` of a run: the connections it turned on a tool of, with those tools and their arguments.
    private static let connectionListTool = MCPTool(
        name: AutomationMCPTools.connectionList,
        description: "List the connections this automation turned on, each with the tools you may call through "
            + "\(AutomationMCPTools.connectionCall) and the arguments each takes (`input_schema`).",
        inputSchema: ["type": "object", "properties": [:], "additionalProperties": false]
    )

    /// Answers `connection_list` and `connection_call` of the allowed version.
    ///
    /// Only what it turned on, through the run's gateway; a session that goes on after its run calls them too. An SSH
    /// connection's file tools copy to and from `data`.
    private func connectionTool(
        _ name: String,
        _ arguments: [String: JSONValue],
        automation: Automation,
        data: URL
    ) async -> MCPToolResult {
        let caller = ConnectionCaller.automation(tools: automation.toolSet, folder: data.path(percentEncoded: false))
        guard name == AutomationMCPTools.connectionList else {
            switch ConnectionCallTool.request(from: arguments) {
            case .failure(let refusal):
                return .error(refusal.description)
            case .success(let request):
                return await gateway.call(
                    request.connection,
                    tool: request.tool,
                    arguments: request.arguments,
                    for: caller
                )
            }
        }
        var items: [JSONValue] = []
        for server in await connections.connectionServers(of: automation) {
            var object: [String: JSONValue] = ["connection": .string(server)]
            do throws(ConnectionCallRefusal) {
                object["tools"] = ConnectionCallTool.json(of: try await gateway.tools(of: server, for: caller))
            } catch {
                object["tools_problem"] = .string(ErrorText.of(error))
            }
            items.append(.object(object))
        }
        for secret in automation.turnedOnSecrets {
            items.append(["connection": .string(secret), "env": .string(ConnectionEnv.variable(of: secret))])
        }
        guard let data = try? JSONEncoder().encode(JSONValue.object(["connections": .array(items)])),
            let text = String(bytes: data, encoding: .utf8)
        else { return .error("The list could not be written.") }
        return MCPToolResult(text: text)
    }

    /// The tool that reports a result.
    ///
    /// The schema stands on its own: the agent of a run reads nothing else about the report.
    ///
    /// - Parameter names: The projects to suggest one of, `nil` when the automation has a project of its own.
    /// - Returns: The tool; an item of its tasks can suggest a project only when the user has to choose one.
    private static func reportTool(names: [String]?) -> MCPTool {
        var item: [String: JSONValue] = [
            "title": ["type": "string", "description": "The problem or the task, in one line."],
            "detail": [
                "type": "string",
                "description": .string(
                    "The full analysis in Markdown, with real line breaks rather than `\\n` escapes; an agent started "
                        + "on this item gets only it and `title`."
                ),
            ],
            "group": [
                "type": "string",
                "description": "The group it is listed under, such as a service or an area, in order of first use.",
            ],
            "severity": [
                "type": "string",
                "enum": .array(InboxPlanPoint.Severity.allCases.map { .string($0.rawValue) }),
                "description": .string(
                    "`urgent` for harm going on right now, `high` for what should be done soon, `normal` (the default) "
                        + "for the rest."
                ),
            ],
            "tag": ["type": "string", "description": "A short label of what it concerns, such as `code` or `server`."],
            "summary": ["type": "string", "description": "What is wrong, in 1 or 2 sentences of inline Markdown."],
            "solution": ["type": "string", "description": "What to do about it, in one sentence of inline Markdown."],
            "repositories": [
                "type": "array",
                "items": ["type": "string"],
                "description": "In a project of several repositories, the ones it touches, by name.",
            ],
        ]
        if let names {
            var suggested: [String: JSONValue] = [
                "type": "string",
                "description": "The project you think it is for, by name; the user still chooses.",
            ]
            if !names.isEmpty { suggested["enum"] = .array(names.map(JSONValue.string)) }
            item["suggested_project"] = .object(suggested)
        }
        return MCPTool(
            name: AutomationInboxTools.report,
            description:
                "Report to the user. Call it for any result the user should see, once you have it. "
                + "If you have nothing to tell the user, end without calling it. "
                + "Give each problem you found an item of `tasks` of its own and fill in its fields, rather than "
                + "writing the problems out in `body`: the user reads, starts and sorts them one by one.",
            inputSchema: [
                "type": "object",
                "properties": [
                    "title": ["type": "string", "description": "One line that says what you found."],
                    "body": [
                        "type": "string",
                        "description": .string(
                            "Your overall conclusion in Markdown, without the problems of `tasks`. Write real line "
                                + "breaks, not `\\n` escapes."
                        ),
                    ],
                    "tasks": [
                        "type": "array",
                        "description": .string(
                            "The problems found and the things to do; any of `group`, `severity`, `tag`, `summary` or "
                                + "`solution` makes an item a problem's card."
                        ),
                        "items": ["type": "object", "properties": .object(item), "required": ["title"]],
                    ],
                    "kind": [
                        "type": "string",
                        "enum": ["report", "digest"],
                        "description": "`digest` for a result only to read; `report` (the default) for one to act on.",
                    ],
                ],
                "required": ["title"],
            ]
        )
    }

    private static let askTool = MCPTool(
        name: AutomationInboxTools.ask,
        description:
            "Ask the user a question you can't go on without, then end your turn. "
            + "When the user answers, your session goes on with the answer.",
        inputSchema: [
            "type": "object",
            "properties": [
                "title": ["type": "string", "description": "The question."],
                "context": [
                    "type": "string",
                    "description":
                        "What the user needs to know to answer, in Markdown with real line breaks, not `\\n` escapes.",
                ],
                "options": [
                    "type": "array",
                    "description": "The answers to choose from.",
                    "items": [
                        "type": "object",
                        "properties": [
                            "label": ["type": "string"],
                            "outcome": ["type": "string", "description": "What you will do when this is picked."],
                        ],
                        "required": ["label", "outcome"],
                    ],
                ],
            ],
            "required": ["title", "options"],
        ]
    )

    /// The tool that starts a task.
    ///
    /// - Parameter names: The projects to name one of, `nil` when the automation has a project of its own.
    /// - Returns: The tool, with a `project` argument only when the agent has to name one.
    private static func startTaskTool(names: [String]?) -> MCPTool {
        var properties: [String: JSONValue] = [
            "title": ["type": "string", "description": "What the task is, in one line."],
            "prompt": ["type": "string", "description": "What the workspace's agent should do."],
        ]
        var required: [JSONValue] = ["title", "prompt"]
        if let names {
            properties["project"] = [
                "type": "string",
                "description": "The project to work in, by name.",
                "enum": .array(names.map(JSONValue.string)),
            ]
            required.append("project")
        }
        return MCPTool(
            name: AutomationInboxTools.startTask,
            description:
                "Start a task in a new workspace of \(names == nil ? "this automation's project" : "a project you name"), "
                + "with an agent of its own. Drakkar queues it when several run. Whether it gets merged is up to your "
                + "instructions.",
            inputSchema: ["type": "object", "properties": .object(properties), "required": .array(required)]
        )
    }

    // MARK: - Calls

    private func call(_ name: String, _ arguments: [String: JSONValue]) async -> MCPToolResult {
        guard let context = await allowedAutomation(), let automation = context.entry.automation else {
            return .error("This automation's run is no longer known to Drakkar.")
        }
        if name == AutomationMCPTools.connectionList || name == AutomationMCPTools.connectionCall {
            guard context.isAllowed else {
                return .error("This automation changed and waits for Allow: its connections wait too.")
            }
            let data = context.entry.folder.appending(path: AutomationHashParts.dataFolder, directoryHint: .isDirectory)
            return await connectionTool(name, arguments, automation: automation, data: data)
        }
        guard context.run.status == .running else {
            return .error("This run has ended, so its results no longer go to the user.")
        }
        switch name {
        case AutomationInboxTools.report:
            return report(arguments, run: context.run, automation: automation)
        case AutomationInboxTools.ask:
            return ask(arguments, run: context.run, automation: automation)
        case AutomationInboxTools.startTask:
            guard context.isAllowed, automation.tools.contains(AutomationInboxTools.startTaskName) else {
                return .error("This automation doesn't have \(AutomationInboxTools.startTaskName) on.")
            }
            return await startTask(arguments, run: context.run, automation: automation)
        default:
            return .error("Unknown tool: \(name)")
        }
    }

    private func report(_ arguments: [String: JSONValue], run: AutomationRun, automation: Automation) -> MCPToolResult {
        guard let title = Self.text(arguments["title"]) else { return .error("title is required.") }
        let body = Self.markdown(arguments["body"]) ?? ""
        var plan: [InboxPlanPoint] = []
        // `plan` is what agents sent before `tasks`.
        for point in arguments["tasks"]?.arrayValue ?? arguments["plan"]?.arrayValue ?? [] {
            guard let title = Self.text(point["title"]) else { continue }
            var severity: InboxPlanPoint.Severity?
            if let value = point["severity"], value != .null {
                guard let known = value.stringValue.flatMap(InboxPlanPoint.Severity.init(rawValue:)) else {
                    return .error("severity of “\(title)” must be \(Self.severityNames).")
                }
                severity = known
            }
            plan.append(
                InboxPlanPoint(
                    title: title,
                    detail: Self.markdown(point["detail"]),
                    suggestedProject: Self.text(point["suggested_project"]),
                    repositories: (point["repositories"]?.arrayValue ?? []).compactMap(Self.text),
                    group: Self.text(point["group"]),
                    severity: severity,
                    tag: Self.text(point["tag"]),
                    summary: Self.text(point["summary"]).map(AgentMarkdown.withLineBreaks),
                    solution: Self.text(point["solution"]).map(AgentMarkdown.withLineBreaks)
                )
            )
        }
        let isDigest = arguments["kind"]?.stringValue == "digest"
        let kind: InboxItem.Kind = isDigest ? .digest : .report(plan: plan, startedTasks: [])
        return deliver(
            Delivery(kind: kind, title: title, body: body),
            run: run,
            automation: automation
        )
    }

    private func ask(_ arguments: [String: JSONValue], run: AutomationRun, automation: Automation) -> MCPToolResult {
        guard let title = Self.text(arguments["title"]) else { return .error("title is required.") }
        let options = (arguments["options"]?.arrayValue ?? []).compactMap { option -> InboxOption? in
            guard let label = Self.text(option["label"]), let outcome = Self.text(option["outcome"]) else { return nil }
            return InboxOption(label: label, outcome: outcome)
        }
        guard !options.isEmpty else {
            return .error("options needs at least one answer, each with a label and an outcome.")
        }
        let context = Self.markdown(arguments["context"]) ?? ""
        let kind = InboxItem.Kind.question(options: options, answer: nil)
        return deliver(Delivery(kind: kind, title: title, body: context), run: run, automation: automation)
    }

    /// Records the result and, unless the automation shows nothing but failures, puts it in the Inbox.
    private func deliver(_ delivery: Delivery, run: AutomationRun, automation: Automation) -> MCPToolResult {
        do throws(AutomationStoreError) {
            try runs.markReported(run)
            try runs.writeResult("# \(delivery.title)\n\n\(delivery.body)\n", of: run)
            guard automation.showInInbox.showsResult(failed: false, agentReported: true) else {
                return MCPToolResult(text: "Recorded in this automation's Runs; it shows the user only failures.")
            }
            try inbox.write(
                InboxItem(
                    id: UUID(),
                    automationID: automation.id,
                    automationName: automation.name,
                    agent: run.ranBy,
                    projectPath: automation.projectPath,
                    runID: run.id,
                    sessionID: run.sessionID,
                    createdAt: now(),
                    title: delivery.title,
                    body: delivery.body,
                    kind: delivery.kind
                )
            )
        } catch {
            return .error("The result could not be saved: \(error.agentSentence)")
        }
        return MCPToolResult(text: "The user will see this in the Inbox.")
    }

    private func startTask(
        _ arguments: [String: JSONValue],
        run: AutomationRun,
        automation: Automation
    ) async -> MCPToolResult {
        guard let title = Self.text(arguments["title"]), let prompt = Self.text(arguments["prompt"]) else {
            return .error("title and prompt are required.")
        }
        guard await machine.canCreateWorkspaces() else {
            return .error("Agents can't create workspaces: it's turned off in Drakkar's settings.")
        }
        var project: String?
        if automation.projectPath == nil {
            let names = await machine.projects()
            let asked = Self.text(arguments["project"])
            project = names.first { $0.equalsIgnoringCase(asked ?? "") }
            guard project != nil else {
                return .error("project must be one of Drakkar's projects: \(names.joined(separator: ", ")).")
            }
        }
        do throws(AutomationStoreError) {
            let task = AutomationTaskRequest(runID: run.id, title: title, prompt: prompt, project: project)
            try requests.submit(.startTask(task), now: now())
        } catch {
            return .error("The task could not be asked for: \(error.agentSentence)")
        }
        if !appIsRunning(), modes.read() != .whileOpen { await machine.wakeApp() }
        return MCPToolResult(text: "Drakkar starts this task in a workspace, or queues it while others run.")
    }

    /// `urgent, high or normal`.
    private static let severityNames: String = {
        let names = InboxPlanPoint.Severity.allCases.map(\.rawValue)
        return names.dropLast().joined(separator: ", ") + " or " + (names.last ?? "")
    }()

    /// Reads Markdown the agent sent, with real line breaks even when it escaped them twice.
    ///
    /// Unescaped here, where an agent's text comes in, so that the Inbox, the run's result and anyone they go to get
    /// the same text.
    private static func markdown(_ value: JSONValue?) -> String? {
        value?.stringValue.map(AgentMarkdown.withLineBreaks)
    }

    private static func text(_ value: JSONValue?) -> String? {
        guard let text = value?.stringValue?.trimming(.whitespacesAndNewlines), !text.isEmpty else {
            return nil
        }
        return text
    }
}
