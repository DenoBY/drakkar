#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A point of a report's plan: a thing to do or, with any of its fields of a problem filled in, a problem found.
package struct InboxPlanPoint: Sendable, Hashable, Codable {
    /// How long a problem can wait, most pressing first.
    package enum Severity: String, Sendable, Hashable, Codable, CaseIterable {
        case urgent
        /// Important, but it can wait a little.
        case high
        case normal
    }

    /// What became of a point the user took.
    package struct Taken: Sendable, Hashable, Codable {
        /// Where a point went.
        package enum Place: Sendable, Hashable {
            case backlog
            /// A workspace an agent works in.
            case workspace(name: String)
            /// The main checkout, which an agent works in on `branch`.
            ///
            /// `branch` is `nil` when there was none to name: a detached HEAD, a folder of several repositories.
            case mainCheckout(branch: String?)
        }

        /// The main checkout an agent took the point in.
        package struct MainCheckout: Sendable, Hashable, Codable {
            /// What was checked out when the agent started, `nil` when no one branch was.
            package var branch: String?

            package init(branch: String?) {
                self.branch = branch
            }
        }

        /// How the agent on a point is getting on, as far as Drakkar last knew.
        package enum Status: String, Sendable, Hashable, Codable {
            case working
            /// It waits for the user, or stopped without finishing.
            case needsYou = "needs_you"
            /// It stopped by itself, which does not say the task is solved.
            case finished

            /// The status of an agent known to work no longer: one that was working did not finish.
            package var stopped: Status {
                self == .working ? .needsYou : self
            }
        }

        /// The project it went to.
        package var project: String
        /// The workspace an agent works in, `nil` when the point went elsewhere.
        package var workspace: String?
        /// The workspace's folder, `nil` when the point went elsewhere.
        package var workspacePath: String?
        /// The task's number in the backlog, `nil` when an agent took the point.
        package var backlogTask: Int?
        /// Root folder of the project it went to.
        package var projectPath: String?
        /// True once the workspace is merged: the work is done, so deleting the workspace frees nothing.
        package var isMerged: Bool
        /// Set when an agent works on the point in the main checkout, with no workspace of its own.
        package var mainCheckout: MainCheckout?
        /// The agent's pane, `nil` until Drakkar first saw it; restored on launch, it comes back under a new id.
        package var paneID: UUID?
        /// The agent's session, `nil` until it is known: what finds the pane after a restore, and the session once
        /// the pane closed.
        package var sessionID: String?
        /// The agent's last known status; a file without one reads as working.
        package var status: Status

        private enum CodingKeys: String, CodingKey {
            case project, workspace, workspacePath, backlogTask, projectPath, isMerged
            case mainCheckout, paneID, sessionID, status
        }

        package init(
            project: String,
            workspace: String? = nil,
            workspacePath: String? = nil,
            backlogTask: Int? = nil,
            projectPath: String? = nil,
            isMerged: Bool = false,
            mainCheckout: MainCheckout? = nil,
            paneID: UUID? = nil,
            sessionID: String? = nil,
            status: Status = .working
        ) {
            self.project = project
            self.workspace = workspace
            self.workspacePath = workspacePath
            self.backlogTask = backlogTask
            self.projectPath = projectPath
            self.isMerged = isMerged
            self.mainCheckout = mainCheckout
            self.paneID = paneID
            self.sessionID = sessionID
            self.status = status
        }

        package init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            project = try container.decode(String.self, forKey: .project)
            workspace = try container.decodeIfPresent(String.self, forKey: .workspace)
            workspacePath = try container.decodeIfPresent(String.self, forKey: .workspacePath)
            backlogTask = try container.decodeIfPresent(Int.self, forKey: .backlogTask)
            projectPath = try container.decodeIfPresent(String.self, forKey: .projectPath)
            isMerged = try container.decodeIfPresent(Bool.self, forKey: .isMerged) ?? false
            // What this Drakkar cannot read costs only itself, not the report.
            mainCheckout = (try? container.decodeIfPresent(MainCheckout.self, forKey: .mainCheckout)) ?? nil
            paneID = (try? container.decodeIfPresent(UUID.self, forKey: .paneID)) ?? nil
            sessionID = (try? container.decodeIfPresent(String.self, forKey: .sessionID)) ?? nil
            status = (try? container.decodeIfPresent(Status.self, forKey: .status)) ?? .working
        }

        /// Where the point went.
        package var place: Place {
            if let mainCheckout { return .mainCheckout(branch: mainCheckout.branch) }
            if let name = workspace ?? workspacePath.map({ URL(filePath: $0).lastPathComponent }) {
                return .workspace(name: name)
            }
            return .backlog
        }

        /// True when an agent took the point, wherever it runs.
        package var hasAgent: Bool {
            place != .backlog
        }

        /// Where the link of a point an agent took leads.
        package enum Link: Sendable, Hashable {
            case workspace
            case session
        }

        /// The link this point shows, `nil` for none: a merged workspace's point, or a point of the backlog.
        ///
        /// - Parameter hasLivePane: True while a pane still has the point's agent.
        /// - Returns: A workspace leads to itself, but once its agent finished and its pane closed all that is left
        ///   to see is the session.
        package func link(hasLivePane: Bool) -> Link? {
            if isMerged { return nil }
            switch place {
            case .backlog: return nil
            case .mainCheckout: return .session
            case .workspace: return status == .finished && !hasLivePane ? .session : .workspace
            }
        }

        /// True for a point whose agent is in pane `pane`, or on session `old` when it is not `nil`: it follows
        /// ``BacklogEvent/sessionMoved(pane:from:to:)``.
        func followsSession(pane: UUID, from old: String?) -> Bool {
            paneID == pane || (old != nil && sessionID == old)
        }

        /// The point after its workspace moved to another machine of the project, to its folder in the place there.
        ///
        /// Its pane opens anew there, and its session goes on under the same id.
        package func moved(to workspacePath: String, projectPath: String) -> Taken {
            var moved = self
            moved.workspacePath = workspacePath
            moved.projectPath = projectPath
            moved.paneID = nil
            return moved
        }
    }

    /// What the Delete of a point's workspace freed, while that Delete can be undone.
    package struct Released: Sendable, Hashable, Codable {
        /// The trash batch of the Delete.
        package var batch: UUID
        /// What comes back with its Undo.
        package var taken: Taken

        package init(batch: UUID, taken: Taken) {
            self.batch = batch
            self.taken = taken
        }
    }

    package var title: String
    package var detail: String?
    package var taken: Taken?
    package var released: Released?
    /// The project the agent thinks this is for, by name: only a label, it never picks a project by itself.
    package var suggestedProject: String?
    /// The repositories of a folder of several the point touches, by name.
    package var repositories: [String]
    /// The group the problem is listed in, by name.
    package var group: String?
    package var severity: Severity?
    /// A short label of the agent's: `code`.
    package var tag: String?
    /// What is wrong, as inline Markdown.
    package var summary: String?
    /// What to do about it, as inline Markdown.
    package var solution: String?

    private enum CodingKeys: String, CodingKey {
        case title, detail, taken, released, repositories, group, severity, tag, summary, solution
        case suggestedProject = "suggested_project"
    }

    package init(
        title: String,
        detail: String? = nil,
        taken: Taken? = nil,
        released: Released? = nil,
        suggestedProject: String? = nil,
        repositories: [String] = [],
        group: String? = nil,
        severity: Severity? = nil,
        tag: String? = nil,
        summary: String? = nil,
        solution: String? = nil
    ) {
        self.title = title
        self.detail = detail
        self.taken = taken
        self.released = released
        self.suggestedProject = suggestedProject
        self.repositories = repositories
        self.group = group
        self.severity = severity
        self.tag = tag
        self.summary = summary
        self.solution = solution
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        title = try container.decode(String.self, forKey: .title)
        // A report saved before its tool unescaped what the agent sent reads as the tool now writes it.
        detail = try container.decodeIfPresent(String.self, forKey: .detail).map(AgentMarkdown.withLineBreaks)
        taken = try container.decodeIfPresent(Taken.self, forKey: .taken)
        // A release this Drakkar cannot read costs only its Undo, not the report.
        released = (try? container.decodeIfPresent(Released.self, forKey: .released)) ?? nil
        suggestedProject = try container.decodeIfPresent(String.self, forKey: .suggestedProject)
        repositories = try container.decodeIfPresent([String].self, forKey: .repositories) ?? []
        group = try container.decodeIfPresent(String.self, forKey: .group)
        severity = try container.decodeIfPresent(Severity.self, forKey: .severity)
        tag = try container.decodeIfPresent(String.self, forKey: .tag)
        summary = try container.decodeIfPresent(String.self, forKey: .summary).map(AgentMarkdown.withLineBreaks)
        solution = try container.decodeIfPresent(String.self, forKey: .solution).map(AgentMarkdown.withLineBreaks)
    }

    /// True when the point is a problem found, not a plain thing to do.
    ///
    /// Any of ``group``, ``severity``, ``tag``, ``summary`` and ``solution`` filled in makes it one.
    package var isProblem: Bool {
        severity != nil || [group, tag, summary, solution].contains { $0?.isEmpty == false }
    }

    /// Moves the point as an event of its workspace or of a Delete says.
    ///
    /// - Parameters:
    ///   - event: What happened.
    ///   - pathKey: Normalizes a folder's path the way the event's paths are.
    package mutating func apply(_ event: BacklogEvent, pathKey: (String) -> String) {
        let workspace = taken?.workspacePath.map(pathKey)
        switch event {
        case .merged(let path, _, _) where path == workspace:
            taken?.isMerged = true
        case .mergedIntoParent(let path, _) where path == workspace:
            taken?.isMerged = true
        case .mergeUndone(let path) where path == workspace:
            taken?.isMerged = false
        case .deleted(let path, let batch) where path == workspace && taken?.isMerged == false:
            released = batch.flatMap { batch in taken.map { Released(batch: batch, taken: $0) } }
            taken = nil
        case .deletionUndone(let batch) where released?.batch == batch:
            // Taken again meanwhile: the new owner stays.
            if taken == nil {
                taken = released?.taken
                // Its Delete stopped the agent, and it is back only as a stopped one; one that had finished stays so.
                if let status = taken?.status { taken?.status = status.stopped }
            }
            released = nil
        case .batchPurged(let batch) where released?.batch == batch:
            released = nil
        case .sessionMoved(let pane, let old, let session) where taken?.followsSession(pane: pane, from: old) == true:
            taken?.paneID = pane
            taken?.sessionID = session
        default:
            break
        }
    }

    /// The analysis to read, `nil` when there is none.
    package var analysis: String? {
        detail?.isEmpty == false ? detail : nil
    }
}

/// How a report's card lists its plan, by the points' places in the plan.
package struct InboxPlanLayout: Sendable, Hashable {
    /// Problems listed under a name, or under none.
    package struct Group: Sendable, Hashable {
        /// The group's name, `nil` for the problems with none.
        package var name: String?
        /// The points, urgent ones first, then high, then normal.
        package var points: [Int]

        package init(name: String?, points: [Int]) {
            self.name = name
            self.points = points
        }
    }

    /// How many problems of each severity the report found.
    package struct Counts: Sendable, Hashable {
        package var urgent: Int
        package var high: Int
        package var normal: Int

        package init(urgent: Int, high: Int, normal: Int) {
            self.urgent = urgent
            self.high = high
            self.normal = normal
        }
    }

    /// The problems: those with no group first, then the groups as they first appear in the report.
    package var groups: [Group]
    /// The points that are not problems, in the plan's order.
    package var plain: [Int]
    /// `nil` when no point says how urgent it is.
    package var counts: Counts?

    /// Lays out `plan`.
    package init(plan: [InboxPlanPoint]) {
        let problems = plan.indices.filter { plan[$0].isProblem }
        plain = plan.indices.filter { !plan[$0].isProblem }
        var names: [String?] = problems.contains { plan[$0].group == nil } ? [nil] : []
        for index in problems {
            if let name = plan[index].group, !names.contains(name) { names.append(name) }
        }
        groups = names.map { name in
            let members = problems.filter { plan[$0].group == name }
            // One with no severity is normal; each severity keeps the report's order.
            let points = InboxPlanPoint.Severity.allCases.flatMap { severity in
                members.filter { (plan[$0].severity ?? .normal) == severity }
            }
            return Group(name: name, points: points)
        }
        let urgent = problems.count { plan[$0].severity == .urgent }
        let high = problems.count { plan[$0].severity == .high }
        counts =
            problems.contains { plan[$0].severity != nil }
            ? Counts(urgent: urgent, high: high, normal: problems.count - urgent - high) : nil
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

    /// True while the task holds a place of its automation's Tasks at once: working, or waiting for the user.
    package var holdsPlace: Bool {
        status == .working || status == .needsYou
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

/// The row of a tool the agent was refused on this run, which can send the user to the automation's Tools.
package struct InboxReasonRow: Sendable, Hashable {
    package var tool: String

    /// Creates the row of a refused tool.
    package init(tool: String) {
        self.tool = tool
    }

    /// The row's text.
    package var text: String {
        "Agent wasn't allowed to use \(tool)"
    }

    /// True for a tool with a row in the automation's Tools: a connection's tool, `jira.search`, or one of the
    /// agent's own there, such as `bash`; not one such as `Edit`, which has no row.
    package var hasToolsRow: Bool {
        AutomationToolName(tool) != nil
    }
}

/// A result of a run in the Inbox: what `inbox/<item>.json` holds.
///
/// An item of a kind or with a value this Drakkar does not know, such as one a newer Drakkar wrote, does not read: the
/// Inbox leaves it out and never writes it, and the other items read on.
package struct InboxItem: Sendable, Hashable, Codable {
    /// What the item is, with what only that kind has.
    package enum Kind: Sendable, Hashable {
        /// A result with a plan to act on; `startedTasks` are the tasks the run started.
        case report(plan: [InboxPlanPoint], startedTasks: [InboxStartedTask])
        /// The agent waits for the user: `answer` is the label picked, `nil` until then.
        case question(options: [InboxOption], answer: String?)
        /// A result that is only read.
        case digest
        /// Drakkar's own record of a failed run; `lastOutput` is the end of what the run printed, `errorCode` the
        /// kind of the failure as the agent or Drakkar names it, `nil` for one without a name.
        case failure(reason: String, lastOutput: String?, errorCode: String? = nil)
        /// A task the automation started.
        case started(InboxStartedTask)
    }

    package var id: UUID
    package var automationID: UUID
    /// The automation's name when the item was written; the automation may be gone later.
    package var automationName: String
    /// The agent whose run it tells of, which alone can go on with ``sessionID``.
    package var agent: AgentKind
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
    /// Tools the agent asked for and was refused.
    package var deniedTools: [String]
    package var durationSeconds: Double?
    package var tokens: AutomationTokens?
    package var isSeen: Bool
    /// When it went to Archive, `nil` while in the Inbox.
    package var archivedAt: Date?
    /// The task behind the item, `nil` for an item of a run's own result.
    package var taskRequest: InboxTaskRequest?

    /// The points of a report's plan; none for any other kind.
    package var planPoints: [InboxPlanPoint] {
        if case .report(let plan, _) = kind { plan } else { [] }
    }

    /// Moves the points of a report as an event of a workspace or of a Delete says.
    ///
    /// - Parameters:
    ///   - event: What happened.
    ///   - pathKey: Normalizes a folder's path the way the event's paths are.
    /// - Returns: True when a point changed.
    @discardableResult
    package mutating func apply(_ event: BacklogEvent, pathKey: (String) -> String) -> Bool {
        guard case .report(var plan, let started) = kind else { return false }
        let before = plan
        for index in plan.indices { plan[index].apply(event, pathKey: pathKey) }
        guard plan != before else { return false }
        kind = .report(plan: plan, startedTasks: started)
        return true
    }

    package init(
        id: UUID,
        automationID: UUID,
        automationName: String,
        // swiftlint:disable:next default_agent_fallback - an item without the key names no agent
        agent: AgentKind = .impliedAgent,
        projectPath: String? = nil,
        runID: UUID? = nil,
        sessionID: String? = nil,
        createdAt: Date,
        title: String,
        body: String = "",
        kind: Kind,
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
        self.agent = agent
        self.projectPath = projectPath
        self.runID = runID
        self.sessionID = sessionID
        self.createdAt = createdAt
        self.title = title
        self.body = body
        self.kind = kind
        self.deniedTools = deniedTools
        self.durationSeconds = durationSeconds
        self.tokens = tokens
        self.isSeen = isSeen
        self.archivedAt = archivedAt
        self.taskRequest = taskRequest
    }

    /// One row for each tool the agent was refused, without repeats.
    package var reasonRows: [InboxReasonRow] {
        var seen = Set<String>()
        return deniedTools.filter { seen.insert($0).inserted }.map(InboxReasonRow.init(tool:))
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
        case agent
        case projectPath = "project"
        case runID = "run_id"
        case sessionID = "session_id"
        case createdAt = "created_at"
        case title, body, kind, plan, options, answer, reason, task
        case startedTasks = "started_tasks"
        case lastOutput = "last_output"
        case errorCode = "error_code"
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
        // swiftlint:disable:next default_agent_fallback - an item without the key names no agent
        agent = try container.decodeIfPresent(AgentKind.self, forKey: .agent) ?? .impliedAgent
        projectPath = try container.decodeIfPresent(String.self, forKey: .projectPath)
        runID = try container.decodeIfPresent(UUID.self, forKey: .runID)
        sessionID = try container.decodeIfPresent(String.self, forKey: .sessionID)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        title = try container.decode(String.self, forKey: .title)
        // An item saved before its tool unescaped what the agent sent reads as the tool now writes it.
        body = AgentMarkdown.withLineBreaks(try container.decodeIfPresent(String.self, forKey: .body) ?? "")
        kind = try Self.decodeKind(from: container)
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
                lastOutput: try container.decodeIfPresent(String.self, forKey: .lastOutput),
                errorCode: try container.decodeIfPresent(String.self, forKey: .errorCode)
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
        if agent != .impliedAgent { try container.encode(agent, forKey: .agent) }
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
        case .failure(let reason, let lastOutput, let errorCode):
            try container.encode("failure", forKey: .kind)
            try container.encode(reason, forKey: .reason)
            try container.encodeIfPresent(lastOutput, forKey: .lastOutput)
            try container.encodeIfPresent(errorCode, forKey: .errorCode)
        case .started(let task):
            try container.encode("started", forKey: .kind)
            try container.encode(task, forKey: .task)
        }
        try container.encode(deniedTools, forKey: .deniedTools)
        try container.encodeIfPresent(durationSeconds, forKey: .durationSeconds)
        try container.encodeIfPresent(tokens, forKey: .tokens)
        try container.encode(isSeen, forKey: .isSeen)
        try container.encodeIfPresent(archivedAt, forKey: .archivedAt)
        try container.encodeIfPresent(taskRequest, forKey: .taskRequest)
    }
}
