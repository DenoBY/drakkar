import Foundation

/// A point of a report's plan.
package struct InboxPlanPoint: Sendable, Hashable, Codable {
    /// What became of a point the user took.
    package struct Taken: Sendable, Hashable, Codable {
        /// The project it went to.
        package var project: String
        /// The workspace an agent works in, `nil` when the point went to the backlog.
        package var workspace: String?
        /// The workspace's folder, `nil` when the point went to the backlog.
        package var workspacePath: String?
        /// The task's number in the backlog, `nil` when an agent took the point.
        package var backlogTask: Int?
        /// Root folder of the project it went to.
        package var projectPath: String?

        package init(
            project: String,
            workspace: String? = nil,
            workspacePath: String? = nil,
            backlogTask: Int? = nil,
            projectPath: String? = nil
        ) {
            self.project = project
            self.workspace = workspace
            self.workspacePath = workspacePath
            self.backlogTask = backlogTask
            self.projectPath = projectPath
        }
    }

    package var title: String
    package var detail: String?
    package var taken: Taken?
    /// The project the agent thinks this is for, by name: only a label, it never picks a project by itself.
    package var suggestedProject: String?
    /// The repositories of a folder of several the point touches, by name.
    package var repositories: [String]

    private enum CodingKeys: String, CodingKey {
        case title, detail, taken, repositories
        case suggestedProject = "suggested_project"
    }

    package init(
        title: String,
        detail: String? = nil,
        taken: Taken? = nil,
        suggestedProject: String? = nil,
        repositories: [String] = []
    ) {
        self.title = title
        self.detail = detail
        self.taken = taken
        self.suggestedProject = suggestedProject
        self.repositories = repositories
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        title = try container.decode(String.self, forKey: .title)
        detail = try container.decodeIfPresent(String.self, forKey: .detail)
        taken = try container.decodeIfPresent(Taken.self, forKey: .taken)
        suggestedProject = try container.decodeIfPresent(String.self, forKey: .suggestedProject)
        repositories = try container.decodeIfPresent([String].self, forKey: .repositories) ?? []
    }
}

/// An answer the agent offers to its question.
package struct InboxOption: Sendable, Hashable, Codable {
    package var label: String
    /// What happens when the user picks it.
    package var outcome: String

    package init(label: String, outcome: String) {
        self.label = label
        self.outcome = outcome
    }
}

/// A task an automation started by itself in a workspace of its own.
package struct InboxStartedTask: Sendable, Hashable, Codable {
    /// How the task is getting on.
    package enum Status: String, Sendable, Hashable, Codable, CaseIterable {
        case queued
        case working
        case done
        case needsYou = "needs_you"
    }

    package var title: String
    /// The workspace, `nil` while the task waits in the queue.
    package var workspace: String?
    /// The workspace's folder, by which its agent is found; `nil` while the task waits in the queue.
    package var path: String?
    package var status: Status

    package init(title: String, workspace: String? = nil, path: String? = nil, status: Status) {
        self.title = title
        self.workspace = workspace
        self.path = path
        self.status = status
    }
}

/// What an automation asked to start, kept with the task's item so that `Run again` can start it anew.
package struct InboxTaskRequest: Sendable, Hashable, Codable {
    package var title: String
    /// What the workspace's agent is told to do.
    package var prompt: String
    /// The run that asked.
    package var runID: UUID
    /// Root folder of the project whose setup is not allowed, when that is why the task did not start.
    package var setupNotAllowedIn: String?

    private enum CodingKeys: String, CodingKey {
        case title, prompt
        case runID = "run_id"
        case setupNotAllowedIn = "setup_not_allowed_in"
    }

    package init(title: String, prompt: String, runID: UUID, setupNotAllowedIn: String? = nil) {
        self.title = title
        self.prompt = prompt
        self.runID = runID
        self.setupNotAllowedIn = setupNotAllowedIn
    }
}

/// The row that sends the user to an automation's Tools: the agent lacked a tool on this run.
package struct InboxReasonRow: Sendable, Hashable {
    /// The tool's exact name; `nil` when the agent described it in words instead, which is no name to show.
    package var tool: String?

    /// Creates the row of what the run or the agent called a tool.
    ///
    /// - Parameter named: The name; the agent's own words count as no name.
    package init(named: String) {
        let isName = named.count <= Self.longestName && named.unicodeScalars.allSatisfy(Self.nameCharacters.contains)
        tool = isName && !named.isEmpty ? named : nil
    }

    /// The row's text.
    package var text: String {
        tool.map { "Agent wasn't allowed to use \($0)" } ?? "The agent needed a tool it can't use here"
    }

    /// True for what the automation's Tools can list: a connection's tool, `jira.search`, and not a built-in
    /// one such as `Bash`, which has no row there.
    package var isConnectionTool: Bool {
        tool?.contains(".") == true
    }

    private static let longestName = 80
    private static let nameCharacters = CharacterSet(
        charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._:-"
    )
}

/// A result of a run in the Inbox: what `inbox/<item>.json` holds.
package struct InboxItem: Sendable, Hashable, Codable {
    /// What the item is, with what only that kind has.
    package enum Kind: Sendable, Hashable {
        /// A result with a plan to act on; `startedTasks` are the tasks the run started.
        case report(plan: [InboxPlanPoint], startedTasks: [InboxStartedTask])
        /// The agent waits for the user: `answer` is the label picked, `nil` until then.
        case question(options: [InboxOption], answer: String?)
        /// A result that is only read.
        case digest
        /// Drakkar's own record of a failed run; `lastOutput` is the end of what the run printed.
        case failure(reason: String, lastOutput: String?)
        /// A task the automation started.
        case started(InboxStartedTask)
    }

    package var id: UUID
    package var automationID: UUID
    /// The automation's name when the item was written; the automation may be gone later.
    package var automationName: String
    /// Root folder of the automation's project, `nil` for none.
    package var projectPath: String?
    /// The run behind it, `nil` for a started task's own item.
    package var runID: UUID?
    /// The agent's session, for answering and continuing; `nil` when there is none to resume.
    package var sessionID: String?
    package var createdAt: Date
    package var title: String
    /// The text under the title, as Markdown.
    package var body: String
    package var kind: Kind
    /// Tools the agent itself said it needed.
    package var missingTools: [String]
    /// Tools the agent asked for and was refused.
    package var deniedTools: [String]
    package var durationSeconds: Double?
    package var tokens: AutomationTokens?
    package var isSeen: Bool
    /// When it went to Archive, `nil` while in the Inbox.
    package var archivedAt: Date?
    /// The task behind the item, `nil` for an item of a run's own result.
    package var taskRequest: InboxTaskRequest?

    package init(
        id: UUID,
        automationID: UUID,
        automationName: String,
        projectPath: String? = nil,
        runID: UUID? = nil,
        sessionID: String? = nil,
        createdAt: Date,
        title: String,
        body: String = "",
        kind: Kind,
        missingTools: [String] = [],
        deniedTools: [String] = [],
        durationSeconds: Double? = nil,
        tokens: AutomationTokens? = nil,
        isSeen: Bool = false,
        archivedAt: Date? = nil,
        taskRequest: InboxTaskRequest? = nil
    ) {
        self.id = id
        self.automationID = automationID
        self.automationName = automationName
        self.projectPath = projectPath
        self.runID = runID
        self.sessionID = sessionID
        self.createdAt = createdAt
        self.title = title
        self.body = body
        self.kind = kind
        self.missingTools = missingTools
        self.deniedTools = deniedTools
        self.durationSeconds = durationSeconds
        self.tokens = tokens
        self.isSeen = isSeen
        self.archivedAt = archivedAt
        self.taskRequest = taskRequest
    }

    /// One row for each tool the agent lacked, refused ones first, without repeats.
    package var reasonRows: [InboxReasonRow] {
        var seen = Set<InboxReasonRow>()
        return (deniedTools + missingTools).map(InboxReasonRow.init(named:)).filter { seen.insert($0).inserted }
    }

    /// Reads an item.
    ///
    /// - Throws: `AutomationFileError` with the reason.
    package static func parse(_ data: Data) throws(AutomationFileError) -> InboxItem {
        try AutomationJSON.decode(InboxItem.self, from: data, file: "inbox item")
    }

    /// Writes an item with sorted keys.
    ///
    /// - Throws: `EncodingError` from `JSONEncoder`.
    package func encoded() throws -> Data {
        try AutomationJSON.encode(self)
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case automationID = "automation_id"
        case automationName = "automation_name"
        case projectPath = "project"
        case runID = "run_id"
        case sessionID = "session_id"
        case createdAt = "created_at"
        case title, body, kind, plan, options, answer, reason, task
        case startedTasks = "started_tasks"
        case lastOutput = "last_output"
        case missingTools = "missing_tools"
        case deniedTools = "denied_tools"
        case durationSeconds = "duration_seconds"
        case tokens
        case isSeen = "seen"
        case archivedAt = "archived_at"
        case taskRequest = "task_request"
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        automationID = try container.decode(UUID.self, forKey: .automationID)
        automationName = try container.decode(String.self, forKey: .automationName)
        projectPath = try container.decodeIfPresent(String.self, forKey: .projectPath)
        runID = try container.decodeIfPresent(UUID.self, forKey: .runID)
        sessionID = try container.decodeIfPresent(String.self, forKey: .sessionID)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        title = try container.decode(String.self, forKey: .title)
        body = try container.decodeIfPresent(String.self, forKey: .body) ?? ""
        kind = try Self.decodeKind(from: container)
        missingTools = try container.decodeIfPresent([String].self, forKey: .missingTools) ?? []
        deniedTools = try container.decodeIfPresent([String].self, forKey: .deniedTools) ?? []
        durationSeconds = try container.decodeIfPresent(Double.self, forKey: .durationSeconds)
        tokens = try container.decodeIfPresent(AutomationTokens.self, forKey: .tokens)
        isSeen = try container.decodeIfPresent(Bool.self, forKey: .isSeen) ?? false
        archivedAt = try container.decodeIfPresent(Date.self, forKey: .archivedAt)
        taskRequest = try container.decodeIfPresent(InboxTaskRequest.self, forKey: .taskRequest)
    }

    private static func decodeKind(from container: KeyedDecodingContainer<CodingKeys>) throws -> Kind {
        switch try container.decode(String.self, forKey: .kind) {
        case "report":
            return .report(
                plan: try container.decodeIfPresent([InboxPlanPoint].self, forKey: .plan) ?? [],
                startedTasks: try container.decodeIfPresent([InboxStartedTask].self, forKey: .startedTasks) ?? []
            )
        case "question":
            return .question(
                options: try container.decode([InboxOption].self, forKey: .options),
                answer: try container.decodeIfPresent(String.self, forKey: .answer)
            )
        case "digest":
            return .digest
        case "failure":
            return .failure(
                reason: try container.decode(String.self, forKey: .reason),
                lastOutput: try container.decodeIfPresent(String.self, forKey: .lastOutput)
            )
        case "started":
            return .started(try container.decode(InboxStartedTask.self, forKey: .task))
        default:
            throw DecodingError.dataCorruptedError(
                forKey: .kind,
                in: container,
                debugDescription: "must be one of: report, question, digest, failure, started"
            )
        }
    }

    package func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(automationID, forKey: .automationID)
        try container.encode(automationName, forKey: .automationName)
        try container.encodeIfPresent(projectPath, forKey: .projectPath)
        try container.encodeIfPresent(runID, forKey: .runID)
        try container.encodeIfPresent(sessionID, forKey: .sessionID)
        try container.encode(createdAt, forKey: .createdAt)
        try container.encode(title, forKey: .title)
        try container.encode(body, forKey: .body)
        switch kind {
        case .report(let plan, let startedTasks):
            try container.encode("report", forKey: .kind)
            try container.encode(plan, forKey: .plan)
            try container.encode(startedTasks, forKey: .startedTasks)
        case .question(let options, let answer):
            try container.encode("question", forKey: .kind)
            try container.encode(options, forKey: .options)
            try container.encodeIfPresent(answer, forKey: .answer)
        case .digest:
            try container.encode("digest", forKey: .kind)
        case .failure(let reason, let lastOutput):
            try container.encode("failure", forKey: .kind)
            try container.encode(reason, forKey: .reason)
            try container.encodeIfPresent(lastOutput, forKey: .lastOutput)
        case .started(let task):
            try container.encode("started", forKey: .kind)
            try container.encode(task, forKey: .task)
        }
        try container.encode(missingTools, forKey: .missingTools)
        try container.encode(deniedTools, forKey: .deniedTools)
        try container.encodeIfPresent(durationSeconds, forKey: .durationSeconds)
        try container.encodeIfPresent(tokens, forKey: .tokens)
        try container.encode(isSeen, forKey: .isSeen)
        try container.encodeIfPresent(archivedAt, forKey: .archivedAt)
        try container.encodeIfPresent(taskRequest, forKey: .taskRequest)
    }
}
