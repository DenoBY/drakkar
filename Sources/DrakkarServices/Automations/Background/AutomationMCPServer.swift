import DrakkarCore
import Foundation

/// The names around the server a run's agent reports through.
///
/// One server with the name of Drakkar's own: an automation turns on `drakkar.start_task` by that name, and an agent
/// sees all of a run's Drakkar tools under one prefix.
package enum AutomationInboxTools {
    /// The server's name in the agent's MCP config.
    package static let serverName = MCPProtocol.serverName
    /// The tool that reports a result.
    package static let report = "inbox_report"
    /// The tool that asks the user.
    package static let ask = "inbox_ask"
    /// The tool that starts a task in a workspace.
    package static let startTask = "start_task"
    /// The name of ``startTask`` among an automation's tools.
    package static let startTaskName = "\(serverName).\(startTask)"

    /// The tools every run has.
    static let always: [AgentHeadlessTool] = [
        .mcp(server: serverName, tool: report), .mcp(server: serverName, tool: ask),
    ]
}

/// Answers one stdio MCP server's messages on `MCPProtocol`, one message per line.
package struct MCPStdioResponder: Sendable {
    /// The names `tools/call` accepts.
    var knownTools: Set<String>
    var serverVersion: String
    var tools: @Sendable () async -> [MCPTool]
    var instructions: @Sendable () async -> String?
    var call: @Sendable (String, [String: JSONValue]) async -> MCPToolResult

    /// Returns the answer to one message, `nil` when it wants none.
    package func reply(to message: Data) async -> Data? {
        switch MCPProtocol.step(for: message, knownTools: knownTools) {
        case .accepted:
            return nil
        case .reply(let body), .rejected(let body):
            return body
        case .initialize(let id, let version):
            return MCPProtocol.initializeResponse(
                id: id,
                protocolVersion: version,
                serverVersion: serverVersion,
                instructions: await instructions()
            )
        case .listTools(let id):
            return MCPProtocol.toolsResponse(id: id, tools: await tools())
        case .callTool(let id, let name, let arguments):
            return MCPProtocol.callResponse(id: id, result: await call(name, arguments))
        }
    }

    /// Serves standard input and output until the agent closes them.
    ///
    /// - Parameters:
    ///   - input: Where messages come from.
    ///   - output: Where answers go.
    package func serve(input: FileHandle, output: FileHandle) async {
        let lineLimit = 16 * 1024 * 1024
        var line = Data()
        var isTooLong = false
        do {
            for try await byte in input.bytes {
                guard byte == 0x0A else {
                    if line.count < lineLimit { line.append(byte) } else { isTooLong = true }
                    continue
                }
                if !isTooLong, !line.isEmpty, let answer = await reply(to: line) {
                    try output.write(contentsOf: answer + Data([0x0A]))
                }
                line.removeAll(keepingCapacity: true)
                isTooLong = false
            }
        } catch {
            // The agent went away: there is nobody left to tell.
        }
    }
}

/// The MCP server of one run: `Drakkar mcp:run --run <id>`.
///
/// It writes Inbox items and requests atomically and holds nothing between calls: every call reads the run and
/// the automation afresh.
package struct AutomationMCPServer: Sendable {
    private let runID: UUID
    private let catalog: any AutomationCatalog
    private let connections: ConnectionsConfig
    private let runs: AutomationRunStore
    private let inbox: InboxFolder
    private let requests: AutomationRequestFolder
    private let modes: AutomationModeStore
    private let appIsRunning: @Sendable () -> Bool
    private let wakeApp: @Sendable () async -> Void
    private let settings: @Sendable () async -> Settings
    private let projects: @Sendable () async -> [String]
    private let now: @Sendable () -> Date
    private let serverVersion: String

    /// Creates the server of one run.
    ///
    /// - Parameters:
    ///   - runID: The run, from the command line.
    ///   - folder: Drakkar's Application Support folder.
    ///   - catalog: The automations.
    ///   - connections: The connections, whose names go in the instructions.
    ///   - appIsRunning: Whether the app holds the data folder.
    ///   - wakeApp: Starts the app in the background.
    ///   - settings: The settings on disk, read afresh.
    ///   - projects: The names in Drakkar's list of projects, read afresh.
    ///   - now: The current moment.
    ///   - serverVersion: Drakkar's version.
    package init(
        runID: UUID,
        folder: AppSupportFolder,
        catalog: any AutomationCatalog,
        connections: ConnectionsConfig,
        appIsRunning: @escaping @Sendable () -> Bool,
        wakeApp: @escaping @Sendable () async -> Void,
        settings: @escaping @Sendable () async -> Settings,
        projects: @escaping @Sendable () async -> [String] = { [] },
        now: @escaping @Sendable () -> Date = { Date() },
        serverVersion: String
    ) {
        self.runID = runID
        self.catalog = catalog
        self.connections = connections
        runs = AutomationRunStore(folder: folder)
        inbox = InboxFolder(folder: folder)
        requests = AutomationRequestFolder(folder: folder)
        modes = AutomationModeStore(folder: folder)
        self.appIsRunning = appIsRunning
        self.wakeApp = wakeApp
        self.settings = settings
        self.projects = projects
        self.now = now
        self.serverVersion = serverVersion
    }

    /// The responder that answers this server's messages.
    package var responder: MCPStdioResponder {
        MCPStdioResponder(
            knownTools: [AutomationInboxTools.report, AutomationInboxTools.ask, AutomationInboxTools.startTask],
            serverVersion: serverVersion,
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
        let names = automation?.projectPath == nil ? await projects() : nil
        var tools = [Self.reportTool(names: names), Self.askTool]
        if context?.isAllowed == true, automation?.tools.contains(AutomationInboxTools.startTaskName) == true {
            tools.append(Self.startTaskTool(names: names))
        }
        return tools
    }

    /// Names the connections this automation has turned off, only the names, so the agent can say what it missed.
    private func instructions() async -> String? {
        guard let automation = await allowedAutomation()?.entry.automation else { return nil }
        let turnedOn = Set(
            automation.tools.compactMap { name -> String? in
                guard case .mcp(let server, _)? = AgentHeadlessTool(name: name) else { return nil }
                return server
            }
        )
        let turnedOff = await connections.snapshot().entries.compactMap { entry -> String? in
            guard let connection = entry.allowed, connection.kind != .secret, !turnedOn.contains(entry.name) else {
                return nil
            }
            return entry.name
        }
        guard !turnedOff.isEmpty else { return nil }
        return "These connections are turned off for this automation, so you can't use them: "
            + turnedOff.joined(separator: ", ")
            + ". If the work can't be done without one of them, say so in your result."
    }

    /// The tool that reports a result.
    ///
    /// - Parameter names: The projects to suggest one of, `nil` when the automation has a project of its own.
    /// - Returns: The tool; a point of its plan can suggest a project only when the user has to choose one.
    private static func reportTool(names: [String]?) -> MCPTool {
        var point: [String: JSONValue] = [
            "title": ["type": "string", "description": "The problem or the step, in one line."],
            "detail": [
                "type": "string",
                "description": .string(
                    "The full analysis, in Markdown: what you saw and where, what to do, how to check it. Always fill "
                        + "it in: an agent started on this point gets only `title` and `detail`, so it must be enough "
                        + "to work from."
                ),
            ],
            "group": [
                "type": "string",
                "description": .string(
                    "The name of the group this problem belongs to, such as a service or an area. "
                        + "Groups show in the order they first appear."
                ),
            ],
            "severity": [
                "type": "string",
                "enum": .array(InboxPlanPoint.Severity.allCases.map { .string($0.rawValue) }),
                "description": .string(
                    "`urgent` only for what can't be put off, such as harm going on right now; "
                        + "`normal`, the default, for everything else."
                ),
            ],
            "state": [
                "type": "string",
                "description": "How it stands, in a few words: `happening now`, `3 times overnight`.",
            ],
            "tag": ["type": "string", "description": "A short label of what it concerns: `code`, `server`."],
            "summary": [
                "type": "string",
                "description": "What is wrong, in 1 or 2 sentences. Bold, `code` and links work here.",
            ],
            "solution": [
                "type": "string",
                "description": "What to do about it, in one sentence. Bold, `code` and links work here.",
            ],
            "repositories": [
                "type": "array",
                "items": ["type": "string"],
                "description": "In a project of several repositories: the ones this point touches, by name.",
            ],
        ]
        if let names {
            var suggested: [String: JSONValue] = [
                "type": "string",
                "description": "The project you think this point is for, by name. The user still chooses.",
            ]
            if !names.isEmpty { suggested["enum"] = .array(names.map(JSONValue.string)) }
            point["suggested_project"] = .object(suggested)
        }
        return MCPTool(
            name: AutomationInboxTools.report,
            description:
                "Report to the user. Call it for any result the user should see, once you have it. "
                + "If you have nothing to tell the user, end without calling it. "
                + "Give each problem you found a `plan` point of its own and fill in that point's fields, rather than "
                + "writing the problems out in `body`: the user reads, starts and sorts them one by one.",
            inputSchema: [
                "type": "object",
                "properties": [
                    "title": ["type": "string", "description": "One line that says what you found."],
                    "body": [
                        "type": "string",
                        "description": .string(
                            "Your overall conclusion, in Markdown. Don't repeat the problems of `plan` here. "
                                + "A line break stays a line break."
                        ),
                    ],
                    "plan": [
                        "type": "array",
                        "description": .string(
                            "The problems you found and the things to do next, each of which the user can "
                                + "send to an agent or the backlog. A point with any of `group`, `severity`, `state`, "
                                + "`tag`, `summary` or `solution` shows as a card of a problem; one with `title` and "
                                + "`detail` alone shows as a plain step."
                        ),
                        "items": ["type": "object", "properties": .object(point), "required": ["title"]],
                    ],
                    "kind": [
                        "type": "string",
                        "enum": ["report", "digest"],
                        "description":
                            "`digest` when the result is only to read; `report`, the default, for one to act on.",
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
                "context": ["type": "string", "description": "What the user needs to know to answer, in Markdown."],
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
        let body = arguments["body"]?.stringValue ?? ""
        var plan: [InboxPlanPoint] = []
        for point in arguments["plan"]?.arrayValue ?? [] {
            guard let title = Self.text(point["title"]) else { continue }
            var severity: InboxPlanPoint.Severity?
            if let value = point["severity"], value != .null {
                guard let known = value.stringValue.flatMap(InboxPlanPoint.Severity.init(rawValue:)) else {
                    return .error("severity of “\(title)” must be urgent or normal.")
                }
                severity = known
            }
            plan.append(
                InboxPlanPoint(
                    title: title,
                    detail: point["detail"]?.stringValue,
                    suggestedProject: Self.text(point["suggested_project"]),
                    repositories: (point["repositories"]?.arrayValue ?? []).compactMap(Self.text),
                    group: Self.text(point["group"]),
                    severity: severity,
                    state: Self.text(point["state"]),
                    tag: Self.text(point["tag"]),
                    summary: Self.text(point["summary"]),
                    solution: Self.text(point["solution"])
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
        let context = arguments["context"]?.stringValue ?? ""
        let kind = InboxItem.Kind.question(options: options, answer: nil)
        return deliver(Delivery(kind: kind, title: title, body: context), run: run, automation: automation)
    }

    /// Records the result and, unless the automation shows nothing but failures, puts it in the Inbox.
    private func deliver(_ delivery: Delivery, run: AutomationRun, automation: Automation) -> MCPToolResult {
        do throws(PersistenceError) {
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
            return .error("The result could not be saved: \(error)")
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
        guard await settings().agentsCanCreateWorkspaces else {
            return .error("Agents can't create workspaces: it's turned off in Drakkar's settings.")
        }
        var project: String?
        if automation.projectPath == nil {
            let names = await projects()
            let asked = Self.text(arguments["project"])
            project = names.first { $0.caseInsensitiveCompare(asked ?? "") == .orderedSame }
            guard project != nil else {
                return .error("project must be one of Drakkar's projects: \(names.joined(separator: ", ")).")
            }
        }
        do throws(PersistenceError) {
            let task = AutomationTaskRequest(runID: run.id, title: title, prompt: prompt, project: project)
            try requests.submit(.startTask(task), now: now())
        } catch {
            return .error("The task could not be asked for: \(error)")
        }
        if !appIsRunning(), modes.read() != .whileOpen { await wakeApp() }
        return MCPToolResult(text: "Drakkar starts this task in a workspace, or queues it while others run.")
    }

    private static func text(_ value: JSONValue?) -> String? {
        guard let text = value?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            return nil
        }
        return text
    }
}
