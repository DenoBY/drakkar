#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A Claude Code hook event delivered to Drakkar, decoded from the hook's JSON input.
package struct ClaudeHookEvent: Sendable, Hashable {
    package var name: Name
    package var sessionID: String
    /// The Drakkar pane the agent runs in, from `DRAKKAR_AGENT_ID`; the hook sender adds it, not Claude Code.
    package var agentID: String?
    /// The subagent that fired the event (`agent_id`), `nil` for the main agent.
    package var subagentID: String?
    package var cwd: URL?
    package var transcript: URL?
    /// Tool of `PreToolUse`, `PostToolUse` and `PermissionRequest`.
    package var toolName: String?
    /// What the tool is asked to do, from `tool_input`; `nil` when the event has none.
    package var toolInput: ToolInput?
    package var returnedInput: [String: JSONValue]?
    /// Kind of a `Notification`, such as `permission_prompt` or `idle_prompt`.
    package var notificationType: String?
    /// Text of a `Notification` or an `Elicitation`.
    package var message: String?
    /// Error class of a `StopFailure`, such as `rate_limit` or `overloaded`.
    package var error: String?
    /// Details of a `StopFailure`, such as `429 Too Many Requests`.
    package var errorDetails: String?
    /// Why the session started: `startup`, `resume`, `clear`, `compact`, `fork`; on `UserPromptSubmit`,
    /// who wrote the prompt: `user`, `sdk`, or `system` and others for one Claude Code injected.
    package var source: String?
    /// Why the session ended: `clear`, `logout`, `prompt_input_exit`, `other`.
    package var reason: String?
    /// Custom title set by `/rename` or `--name`, on `SessionStart` and `UserPromptSubmit`.
    package var sessionTitle: String?
    /// Prompt of a `UserPromptSubmit`.
    package var prompt: String?
    /// The agent's last message of the turn, from `last_assistant_message` of `Stop` and `StopFailure`.
    package var lastAssistantMessage: String?
    /// MCP server of an `Elicitation`.
    package var mcpServerName: String?
    /// The copy a subagent worked in, from `tool_response.worktreePath` of `PostToolUse` for `Agent`.
    package var toolWorktreePath: URL?
    /// The subagent an `Agent` call ran, from `tool_response.agentId` of its `PostToolUse`.
    package var toolAgentID: String?
    /// The background task a tool call started: `tool_response.backgroundTaskId` of a `Bash` call run in
    /// the background, `taskId` of a `Monitor` call.
    package var startedTaskID: String?
    /// How long that task may run before Claude Code stops it: the time limit of a `Monitor` call; `nil` for
    /// a task with none, such as a background `Bash` call or a persistent monitor.
    package var startedTaskTimeLimit: Duration?
    /// `tool_response.status`: `completed` once an `Agent` call's subagent finished; a background
    /// one is still running when its call returns.
    package var toolStatus: String?
    /// When the hook server read the request; the order of events against other sources of status
    /// goes by it, not by when the app got to the event.
    package var receivedAt: Date?
    /// The session's background subagents still in flight, by `agent_id`, from `background_tasks` of
    /// `Stop` and `SubagentStop`; `nil` when the event has no such list (another event, an older
    /// Claude Code).
    package var backgroundAgents: Set<String>?
    /// The session's other background tasks still running, such as shells, by id, from the same list;
    /// `nil` when the event has none.
    package var backgroundTasks: [String: BackgroundTaskKind]?
    /// The commands of the running shells of that list, by id; `nil` when the event has none.
    package var backgroundCommands: [String: String]?
    /// Every entry of that list, running or not, as the log shows it; `nil` when the event has none.
    package var backgroundEntries: [BackgroundTaskEntry]?
    /// The prompts the session scheduled for itself (`CronCreate`, `ScheduleWakeup`, `/loop`) that are still
    /// due, from `session_crons` of `Stop` and `SubagentStop`; `nil` when the event has no such list.
    package var sessionCrons: [SessionCron]?

    package init(
        name: Name,
        sessionID: String,
        agentID: String? = nil,
        subagentID: String? = nil,
        cwd: URL? = nil,
        transcript: URL? = nil,
        toolName: String? = nil,
        toolInput: ToolInput? = nil,
        returnedInput: [String: JSONValue]? = nil,
        notificationType: String? = nil,
        message: String? = nil,
        error: String? = nil,
        errorDetails: String? = nil,
        source: String? = nil,
        reason: String? = nil,
        sessionTitle: String? = nil,
        prompt: String? = nil,
        lastAssistantMessage: String? = nil,
        mcpServerName: String? = nil,
        toolWorktreePath: URL? = nil,
        toolAgentID: String? = nil,
        startedTaskID: String? = nil,
        startedTaskTimeLimit: Duration? = nil,
        toolStatus: String? = nil,
        backgroundAgents: Set<String>? = nil,
        backgroundTasks: [String: BackgroundTaskKind]? = nil,
        backgroundCommands: [String: String]? = nil,
        backgroundEntries: [BackgroundTaskEntry]? = nil,
        sessionCrons: [SessionCron]? = nil
    ) {
        self.name = name
        self.sessionID = sessionID
        self.agentID = agentID
        self.subagentID = subagentID
        self.cwd = cwd
        self.transcript = transcript
        self.toolName = toolName
        self.toolInput = toolInput
        self.returnedInput = returnedInput
        self.notificationType = notificationType
        self.message = message
        self.error = error
        self.errorDetails = errorDetails
        self.source = source
        self.reason = reason
        self.sessionTitle = sessionTitle
        self.prompt = prompt
        self.lastAssistantMessage = lastAssistantMessage
        self.mcpServerName = mcpServerName
        self.toolWorktreePath = toolWorktreePath
        self.toolAgentID = toolAgentID
        self.startedTaskID = startedTaskID
        self.startedTaskTimeLimit = startedTaskTimeLimit
        self.toolStatus = toolStatus
        self.backgroundAgents = backgroundAgents
        self.backgroundTasks = backgroundTasks
        self.backgroundCommands = backgroundCommands
        self.backgroundEntries = backgroundEntries
        self.sessionCrons = sessionCrons
    }

    /// Decodes the JSON a hook receives on stdin or as an HTTP body.
    ///
    /// Unknown fields are ignored and a field of an unexpected type is dropped.
    ///
    /// - Parameters:
    ///   - data: The hook input.
    ///   - agentID: The Drakkar pane the request came from.
    /// - Throws: `ClaudeHookEventError` when the data is not JSON, has no event name, or its session id is
    ///   missing or not a UUID.
    package init(json data: Data, agentID: String? = nil) throws(ClaudeHookEventError) {
        guard let raw = JSONDecoder.decodeLine(Raw.self, from: data) else { throw .invalidJSON }
        guard let name = raw.string("hook_event_name"), !name.isEmpty else { throw .missingField("hook_event_name") }
        guard let sessionID = raw.string("session_id"), !sessionID.isEmpty else { throw .missingField("session_id") }
        // Any command of the agent can post a hook, and the id ends up after `--resume`: only a real id is one.
        guard UUID(uuidString: sessionID) != nil else { throw .invalidField("session_id") }
        let isMonitor = raw.string("tool_name") == "Monitor"
        self.init(
            name: Name(name),
            sessionID: sessionID,
            agentID: agentID,
            subagentID: raw.string("agent_id"),
            cwd: raw.string("cwd").flatMap { URL(absolutePath: $0, isDirectory: true) },
            transcript: raw.string("transcript_path").flatMap { URL(absolutePath: $0, isDirectory: false) },
            toolName: raw.string("tool_name"),
            toolInput: raw.input,
            returnedInput: raw.returnedInput,
            notificationType: raw.string("notification_type"),
            message: raw.string("message"),
            error: raw.string("error"),
            errorDetails: raw.string("error_details"),
            source: raw.string("source"),
            reason: raw.string("reason"),
            sessionTitle: raw.string("session_title"),
            prompt: raw.string("prompt"),
            lastAssistantMessage: raw.string("last_assistant_message"),
            mcpServerName: raw.string("mcp_server_name"),
            toolWorktreePath: raw.response["worktreePath"].flatMap { URL(absolutePath: $0, isDirectory: true) },
            toolAgentID: raw.response["agentId"],
            startedTaskID: raw.response["backgroundTaskId"] ?? (isMonitor ? raw.response["taskId"] : nil),
            startedTaskTimeLimit: isMonitor ? raw.monitorTimeLimit : nil,
            toolStatus: raw.response["status"],
            backgroundAgents: raw.backgroundAgents,
            backgroundTasks: raw.backgroundTasks,
            backgroundCommands: raw.backgroundCommands,
            backgroundEntries: raw.backgroundEntries,
            sessionCrons: raw.sessionCrons
        )
    }

    /// The background task a `Monitor` call started, which `background_tasks` calls a shell.
    package var monitorTaskID: String? {
        toolName == "Monitor" ? startedTaskID : nil
    }

    /// The status this event puts the agent in, `nil` when it says nothing about the status.
    ///
    /// `Notification` is never used: it arrives 6–60 seconds late and would undo newer events.
    package var agentStatus: AgentStatus? {
        switch name {
        case .userPromptSubmit, .postToolUse, .postToolUseFailure, .elicitationResult:
            .working
        case .preToolUse:
            toolName == "AskUserQuestion" ? .needsYou : .working
        case .permissionRequest, .elicitation:
            .needsYou
        case .stop:
            .done
        case .stopFailure:
            .error
        case .sessionStart, .sessionEnd, .notification, .subagentStart, .subagentStop, .other:
            nil
        }
    }

    /// True for a `UserPromptSubmit` Claude Code made itself to wake the agent: the result of a
    /// background subagent, shell or monitor, or a stopped task.
    ///
    /// Such a prompt is the `<task-notification>` XML Claude Code queues for the agent; a Claude Code
    /// that sends `source` says `system` (or another machine source) too. Claude Code 2.1.303 sends no
    /// `source`, so the text tells.
    package var isInjectedPrompt: Bool {
        guard name == .userPromptSubmit else { return false }
        if let source, source != "user", source != "sdk" { return true }
        let text = prompt?.drop { $0.isWhitespace } ?? ""
        return text.hasPrefix(Self.taskNotificationTag)
    }

    package var noticedTaskIDs: Set<String> {
        guard name == .userPromptSubmit, let prompt else { return [] }
        let afterTags = prompt.split(separator: "<task-id>", omittingEmptySubsequences: false).dropFirst()
        let ids = afterTags.compactMap { $0.split(separator: "<", omittingEmptySubsequences: false).first }
        return Set(ids.map(String.init))
    }

    /// Claude Code's notice of a line of a monitor that goes on has no `<status>`.
    package var finishedTaskIDs: Set<String> {
        guard isInjectedPrompt, let prompt else { return [] }
        let notices = prompt.split(separator: Self.taskNotificationTag).filter { $0.contains("<status>") }
        return Set(
            notices.compactMap { notice in
                let afterTag = notice.split(separator: "<task-id>", omittingEmptySubsequences: false).dropFirst().first
                return afterTag?.split(separator: "<", omittingEmptySubsequences: false).first.map(String.init)
            }
        )
    }

    /// How Claude Code's prompt of a finished background task starts.
    private static let taskNotificationTag = "<task-notification>"

    /// Top-level string fields of the hook input, what `tool_input` asks, the string fields of
    /// `tool_response` and the running entries of `background_tasks`; other objects are not needed.
    private struct Raw: Decodable {
        var fields: [String: String] = [:]
        /// `nil` when `tool_input` is absent or not an object.
        var input: ToolInput?
        var returnedInput: [String: JSONValue]?
        /// String fields of `tool_response`; empty when it is absent or not an object.
        var response: [String: String] = [:]
        /// Ids of the running or pending subagents of `background_tasks`; `nil` when it is absent.
        var backgroundAgents: Set<String>?
        /// The other running or pending tasks of `background_tasks` by id; `nil` when it is absent.
        var backgroundTasks: [String: BackgroundTaskKind]?
        /// The commands of the running shells among them, by id; `nil` when the list is absent.
        var backgroundCommands: [String: String]?
        /// Every entry of `background_tasks`; `nil` when it is absent.
        var backgroundEntries: [BackgroundTaskEntry]?
        /// The entries of `session_crons` with an id; `nil` when it is absent.
        var sessionCrons: [SessionCron]?
        /// `timeout_ms` and `persistent` of `tool_input`, as a `Monitor` call asks.
        private var askedTimeoutMs: Double?
        private var askedPersistent: Bool?
        /// `timeoutMs` and `persistent` of `tool_response`, as Claude Code took a `Monitor` call.
        private var timeoutMs: Double?
        private var persistent: Bool?

        /// The longest a monitor runs, whatever `timeout_ms` asks.
        private static let monitorTimeoutCapMs = 1_800_000.0

        init(from decoder: any Decoder) throws {
            let input = try decoder.container(keyedBy: AnyKey.self)
            for key in input.allKeys {
                if let value = input.lenient(String.self, key.stringValue) {
                    fields[key.stringValue] = value
                }
            }
            if let toolInput = try? input.nestedContainer(keyedBy: AnyKey.self, forKey: AnyKey("tool_input")) {
                self.input = ToolInput(toolInput)
                askedTimeoutMs = toolInput.lenient(Double.self, "timeout_ms")
                askedPersistent = toolInput.lenient(Bool.self, "persistent")
            }
            if [.postToolUse, .postToolUseFailure].contains(fields["hook_event_name"].map(Name.init)) {
                returnedInput = input.lenient([String: JSONValue].self, "tool_input")
            }
            // A `tool_response` of another shape, such as a string, only costs these fields.
            if let output = try? input.nestedContainer(keyedBy: AnyKey.self, forKey: AnyKey("tool_response")) {
                for key in output.allKeys {
                    if let value = output.lenient(String.self, key.stringValue) {
                        response[key.stringValue] = value
                    }
                }
                timeoutMs = output.lenient(Double.self, "timeoutMs")
                persistent = output.lenient(Bool.self, "persistent")
            }
            if var tasks = try? input.nestedUnkeyedContainer(forKey: AnyKey("background_tasks")) {
                readBackgroundTasks(&tasks)
            }
            if var crons = try? input.nestedUnkeyedContainer(forKey: AnyKey("session_crons")) {
                sessionCrons = Self.crons(&crons)
            }
        }

        /// The entries of a `session_crons` list that have an id.
        private static func crons(_ list: inout UnkeyedDecodingContainer) -> [SessionCron] {
            var crons: [SessionCron] = []
            while !list.isAtEnd {
                guard let entry = try? list.nestedContainer(keyedBy: AnyKey.self) else {
                    _ = try? list.decode(Skipped.self)
                    continue
                }
                guard let id = entry.lenient(String.self, "id") else { continue }
                crons.append(SessionCron(id: id, prompt: entry.lenient(String.self, "prompt")))
            }
            return crons
        }

        /// How long a `Monitor` call's task runs before Claude Code stops it: the `timeoutMs` Claude Code took,
        /// else the `timeout_ms` asked for, either capped as Claude Code caps it; `nil` for a persistent monitor or
        /// when neither tells.
        var monitorTimeLimit: Duration? {
            guard persistent != true, askedPersistent != true,
                let ms = (timeoutMs ?? askedTimeoutMs).map({ min($0, Self.monitorTimeoutCapMs) }), ms.isFinite, ms > 0
            else { return nil }
            return .milliseconds(ms)
        }

        /// Takes the running subagents and other tasks of the `background_tasks` list.
        private mutating func readBackgroundTasks(_ tasks: inout UnkeyedDecodingContainer) {
            var agents: Set<String> = []
            var others: [String: BackgroundTaskKind] = [:]
            var commands: [String: String] = [:]
            var entries: [BackgroundTaskEntry] = []
            while !tasks.isAtEnd {
                guard let task = try? tasks.nestedContainer(keyedBy: AnyKey.self) else {
                    _ = try? tasks.decode(Skipped.self)
                    continue
                }
                entries.append(
                    BackgroundTaskEntry(
                        id: task.lenient(String.self, "id"),
                        type: task.lenient(String.self, "type"),
                        status: task.lenient(String.self, "status"),
                        description: task.lenient(String.self, "description")
                    )
                )
                if let id = Self.runningSubagent(task) {
                    agents.insert(id)
                } else if let id = task.lenient(String.self, "id"), let kind = Self.runningTask(task) {
                    others[id] = kind
                    if kind == .shell, let command = task.lenient(String.self, "command") { commands[id] = command }
                }
            }
            backgroundAgents = agents
            backgroundTasks = others
            backgroundCommands = commands
            backgroundEntries = entries
        }

        /// The id of a task entry that is a subagent still running or about to; shells, monitors,
        /// workflows, a backgrounded main session and observers are not agents of the pane's agent.
        private static func runningSubagent(_ task: KeyedDecodingContainer<AnyKey>) -> String? {
            let agentType = task.lenient(String.self, "agent_type")
            // `type` is a label (`subagent`), or the raw kind when Claude Code has no label for it.
            guard let id = task.lenient(String.self, "id"),
                ["subagent", "local_agent"].contains(task.lenient(String.self, "type")),
                ["running", "pending"].contains(task.lenient(String.self, "status")),
                agentType != "main-session",
                !isObserver(task, agentType: agentType)
            else { return nil }
            return id
        }

        /// The kind of a task entry that is no subagent and still runs or is about to; `nil` for one
        /// nothing waits for.
        private static func runningTask(_ task: KeyedDecodingContainer<AnyKey>) -> BackgroundTaskKind? {
            guard ["running", "pending"].contains(task.lenient(String.self, "status")) else { return nil }
            // The Monitor tool's task is a `local_bash` one, labelled `shell` too.
            switch task.lenient(String.self, "type") {
            case "shell", "local_bash": return .shell
            case "monitor", "monitor_mcp", "monitor_ws":
                // An artifact watch only wakes the agent on a comment sent to it, so nothing waits for it.
                return isArtifactWatch(task) ? nil : .monitor
            case "workflow", "local_workflow": return .workflow
            case "subagent", "local_agent":
                // A backgrounded main session or an observer: not the agent's own work.
                return nil
            case "dream", "auto-mode scan", "auto_mode_scan", "memory import", "local_memory_import":
                // Claude Code's own housekeeping: it never wakes the agent, so nothing waits for it.
                return nil
            case nil:
                return nil
            default:
                return .other
            }
        }

        /// Whether a monitor entry is Claude Code's watch of a published artifact: its live updates or
        /// its presence.
        private static func isArtifactWatch(_ task: KeyedDecodingContainer<AnyKey>) -> Bool {
            // The entry has no `ambient` flag, and a Monitor tool on a websocket is listed the same; only
            // Claude Code writes these descriptions. An MCP monitor also has `server`.
            guard task.lenient(String.self, "server") == nil,
                let description = task.lenient(String.self, "description")
            else { return false }
            return description.hasPrefix("live updates for artifact ") || description.hasPrefix("presence on artifact ")
        }

        /// Whether a subagent entry is an observer: it watches an agent's turns and never wakes it, so
        /// nothing waits for it.
        private static func isObserver(_ task: KeyedDecodingContainer<AnyKey>, agentType: String?) -> Bool {
            // The entry has no flag for it; an observer's description is `<agent_type>@<observed agent>`.
            guard let agentType, let description = task.lenient(String.self, "description") else { return false }
            return description.hasPrefix(agentType + "@")
        }

        /// Any JSON value, read only to move past it.
        fileprivate struct Skipped: Decodable {
            init(from decoder: any Decoder) throws {}
        }

        func string(_ key: String) -> String? {
            fields[key]
        }
    }
}

extension ClaudeHookEvent {
    /// A prompt a session scheduled for itself, once or recurring, as `session_crons` lists it: Claude Code
    /// submits the prompt when it is due, as if typed, and drops a one-shot one once it fired.
    package struct SessionCron: Sendable, Hashable {
        package var id: String
        /// The prompt, cut to its first 1000 characters and a `… [+N chars]` note when longer.
        package var prompt: String?

        package init(id: String, prompt: String? = nil) {
            self.id = id
            self.prompt = prompt
        }

        /// Whether `submitted`, the text of a prompt, is this one fired.
        package func fired(as submitted: String) -> Bool {
            guard let prompt else { return false }
            guard let cut = prompt.firstMatch(of: /… \[\+\d+ chars\]$/) else {
                return submitted == prompt
            }
            return submitted.hasPrefix(prompt[..<cut.range.lowerBound])
        }
    }

    /// An entry of `background_tasks` as listed, for the log; its command is not kept.
    package struct BackgroundTaskEntry: Sendable, Hashable {
        package var id: String?
        /// `type`, such as `shell`, `monitor` or `subagent`.
        package var type: String?
        /// `status`, such as `running` or `completed`.
        package var status: String?
        package var description: String?

        package init(id: String?, type: String?, status: String?, description: String?) {
            self.id = id
            self.type = type
            self.status = status
            self.description = description
        }
    }

    /// The fields of `tool_input` that tell what a tool is asked to do; the rest are not read.
    package struct ToolInput: Sendable, Hashable {
        /// The `question` of each of `questions`, as `AskUserQuestion` asks them.
        package var questions: [String] = []
        /// The shell command of `Bash`.
        package var command: String?
        /// `file_path`, or `notebook_path` of `NotebookEdit`.
        package var filePath: String?
        /// The address of `WebFetch`.
        package var url: String?
        /// The query of `WebSearch`.
        package var query: String?
        package var pattern: String?

        package init(
            questions: [String] = [],
            command: String? = nil,
            filePath: String? = nil,
            url: String? = nil,
            query: String? = nil,
            pattern: String? = nil
        ) {
            self.questions = questions
            self.command = command
            self.filePath = filePath
            self.url = url
            self.query = query
            self.pattern = pattern
        }

        fileprivate init(_ input: KeyedDecodingContainer<AnyKey>) {
            command = input.lenient(String.self, "command")
            filePath = input.lenient(String.self, "file_path") ?? input.lenient(String.self, "notebook_path")
            url = input.lenient(String.self, "url")
            query = input.lenient(String.self, "query")
            pattern = input.lenient(String.self, "pattern")
            guard var list = try? input.nestedUnkeyedContainer(forKey: AnyKey("questions")) else { return }
            while !list.isAtEnd {
                guard let entry = try? list.nestedContainer(keyedBy: AnyKey.self) else {
                    _ = try? list.decode(Raw.Skipped.self)
                    continue
                }
                if let question = entry.lenient(String.self, "question") { questions.append(question) }
            }
        }
    }
}
