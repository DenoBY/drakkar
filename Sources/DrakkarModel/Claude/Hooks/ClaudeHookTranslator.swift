#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

extension SubagentCopyNames {
    /// The names Claude Code gives the copies `WorktreeCreate` asks for: `agent-<agent_id>` for a subagent,
    /// `wf_<run id>-<n>` for a workflow's agent (`isolation: "worktree"`), which says nothing of the agent's
    /// id.
    package static let claude = SubagentCopyNames(agentPrefix: "agent-", workflowPrefix: "wf_")
}

extension AgentTimings {
    /// Claude Code wakes an agent with the result of its background work, or with the reports its async
    /// `Stop` hook got, within a second, and submits the prompt it was launched with within a second of
    /// `SessionStart`.
    ///
    /// `SessionStart` comes within a second of its launch, on a loaded machine and for a long session too; the rest of the
    /// start grace is the login shell's before it. No hook runs before the user trusts the folder.
    package static let claude = AgentTimings(
        wakeGrace: .seconds(3),
        promptGrace: .seconds(30),
        startGrace: .seconds(20)
    )
}

/// Turns Claude Code's hook events into ``AgentEvent``s, in the order they came.
///
/// It keeps what one hook event alone does not tell:
/// - `background_tasks` lists a subagent's shells and monitors as its session's, with no owner. A subagent
///   that ends its turn while one of its own runs drops out of the list (Claude Code marks it `completed`)
///   and starts again with the same `agent_id` once that task is done. Only the subagent's own `PostToolUse`
///   of the call that started the task names it, so the translator gives each listed task its owner.
/// - The list calls the task of the `Monitor` tool a shell; its `PostToolUse` tells it is a monitor.
/// - A task the agent started in its turn (`backgroundTaskId`, a monitor's `taskId`) and missing from the
///   list of the `Stop` that ends the turn ended in it: Claude Code wakes the agent with its result. So did one the
///   last `Stop` listed, unless the prompt that woke the agent brought its notice (`<task-id>`).
/// - Claude Code hands the agent the notice of a subagent's end with the next tool result, else in a prompt of its own
///   right after the turn: a subagent that stopped after the last tool result wakes the agent.
/// - A monitor is stopped once its time limit is up, and no hook tells of it: a monitor of a subagent that
///   is over wakes nobody, so no later list drops it. Its `PostToolUse` tells the limit, and the translator
///   gives the listed task its deadline.
/// - `session_crons` lists the prompts the session scheduled for itself; they are the agent's own background
///   work, listed with its tasks until a list without them. Claude Code submits a due one as if typed, with no
///   `source`: a prompt of the main agent that is the text of one listed is its wake, not the user's.
/// - A background subagent gives its caller its final result with the `SubagentHandback` tool. One that ends its
///   turn after it while a task it forgot runs, such as a loop that never ends, stays in flight until someone stops
///   it: from that end until its next event it is ``BackgroundWork/delivered``.
package struct ClaudeHookTranslator: Sendable {
    /// When a task with a time limit is over at the latest, and its session.
    private struct Deadline: Sendable {
        let session: String
        let at: Date
    }

    private var owners = BackgroundTaskOwners()
    /// The session of each task the `Monitor` tool started, by task id.
    private var monitors: [String: String] = [:]
    /// The deadline of each task with a time limit, by task id.
    private var deadlines: [String: Deadline] = [:]
    /// The background tasks the agent itself started since its last `Stop` or prompt, by session.
    private var startedInTurn: [String: Set<String>] = [:]
    private var listedAtStop: [String: Set<String>] = [:]
    private var untoldSubagents: [String: Set<String>] = [:]
    /// The session crons of the last list, by session.
    private var crons: [String: [ClaudeHookEvent.SessionCron]] = [:]
    /// The subagents that gave their final result, by id.
    private var handbacks: [String: Handback] = [:]

    /// A subagent's final result given to its caller.
    private struct Handback: Sendable {
        let session: String
        /// True once the subagent ended the turn it gave the result in.
        var ended = false
    }

    /// The tool a background subagent gives its caller its final result with.
    private static let handbackTool = "SubagentHandback"

    /// How long past its time limit a task still counts as running: Claude Code stops it, and wakes the agent
    /// with the notice, within seconds; that wake, when it comes, ends the wait the usual way.
    package static let deadlineMargin = Duration.seconds(10)

    /// What the last event translated has to log, until ``takeLog()``.
    private var pendingLog: AgentHookLog?

    package init() {}

    /// What the last event translated has to log, once: the model logs nothing itself.
    package mutating func takeLog() -> AgentHookLog? {
        defer { pendingLog = nil }
        return pendingLog
    }

    /// Returns the agent event `event` tells, `nil` for one Drakkar does not follow.
    package mutating func translate(_ event: ClaudeHookEvent) -> AgentEvent? {
        note(event)
        let kind = kind(of: event)
        forget(after: event)
        let finished = event.subagentID == nil ? event.finishedTaskIDs : []
        return kind.map {
            AgentEvent(
                agent: .claude,
                paneID: event.agentID,
                sessionID: event.sessionID,
                subagentID: event.subagentID,
                receivedAt: event.receivedAt,
                cwd: event.cwd,
                worktreeAdd: Self.worktreeAdd(of: event),
                workFolders: Self.workFolders(of: event),
                tasksEndedByWake: finished.isEmpty ? nil : finished,
                kind: $0
            )
        }
    }

    private static func worktreeAdd(of event: ClaudeHookEvent) -> WorktreeAddCommand? {
        guard event.toolName == "Bash", let command = event.toolInput?.command, WorktreeAddCommand.matches(command)
        else { return nil }
        switch event.name {
        case .preToolUse: return .started
        case .postToolUse, .postToolUseFailure: return .ended
        default: return nil
        }
    }

    private static func workFolders(of event: ClaudeHookEvent) -> [String]? {
        let folders: [String]
        switch (event.name, event.toolName) {
        case (.preToolUse, "Bash"):
            folders = event.toolInput?.command.map { CommandFolders.worked(by: $0, in: event.cwd) } ?? []
        case (.postToolUse, let tool?) where ToolNames.editTools.contains(tool):
            let cwd = event.cwd.map(PathKey.lexical)
            folders = [event.toolInput?.filePath.flatMap { CommandFolders.file($0, in: cwd) }].compactMap(\.self)
        default: return nil
        }
        return folders.isEmpty ? nil : folders
    }

    /// Forgets what it keeps of `session`, whose process is gone without its `SessionEnd`, such as one of a
    /// pane that closed or was killed.
    package mutating func forget(session: String) {
        owners.forget(session: session)
        monitors = monitors.filter { $0.value != session }
        deadlines = deadlines.filter { $0.value.session != session }
        startedInTurn[session] = nil
        listedAtStop[session] = nil
        untoldSubagents[session] = nil
        crons[session] = nil
        handbacks = handbacks.filter { $0.value.session != session }
    }

    /// Takes the task `event` says was started, and who started it.
    private mutating func note(_ event: ClaudeHookEvent) {
        if let monitor = event.monitorTaskID { monitors[monitor] = event.sessionID }
        // The call returned after its task started, so the limit is up before this deadline. Without the time the
        // event was read, the deadline is not known.
        if let task = event.startedTaskID, let limit = event.startedTaskTimeLimit, let start = event.receivedAt {
            deadlines[task] = Deadline(session: event.sessionID, at: start + (limit + Self.deadlineMargin).timeInterval)
        }
        owners.note(event)
        noteHandback(event)
        noteNotices(event)
        // A subagent's task wakes that subagent, not the agent.
        if event.subagentID == nil, let task = event.startedTaskID {
            startedInTurn[event.sessionID, default: []].insert(task)
        }
        // The main agent's end of turn lists them all, none when it has no list; a subagent's only when it has one.
        if event.name == .stop, event.subagentID == nil {
            crons[event.sessionID] = event.sessionCrons.flatMap { $0.isEmpty ? nil : $0 }
        } else if event.name == .subagentStop, let list = event.sessionCrons {
            crons[event.sessionID] = list.isEmpty ? nil : list
        }
    }

    /// Takes a subagent's final result given to its caller, the end of that turn, and its next event, which wakes
    /// it again, such as when a task it left running ended or a message resumed it.
    private mutating func noteHandback(_ event: ClaudeHookEvent) {
        guard let agent = event.subagentID else { return }
        if event.name == .postToolUse, event.toolName == Self.handbackTool {
            handbacks[agent] = Handback(session: event.sessionID)
        } else if event.name == .subagentStop {
            handbacks[agent]?.ended = true
        } else if handbacks[agent]?.ended == true {
            handbacks[agent] = nil
        }
    }

    private mutating func noteNotices(_ event: ClaudeHookEvent) {
        let session = event.sessionID
        if let subagent = event.subagentID {
            if event.name == .subagentStop {
                untoldSubagents[session, default: []].insert(subagent)
            } else {
                untoldSubagents[session]?.remove(subagent)
            }
            return
        }
        switch event.name {
        case .postToolUse, .postToolUseFailure:
            untoldSubagents[session] = nil
        case .stopFailure:
            untoldSubagents[session] = nil
            listedAtStop[session] = nil
        case .userPromptSubmit where isWake(event):
            let told = event.noticedTaskIDs
            untoldSubagents[session]?.subtract(told)
            if told.isEmpty { listedAtStop[session] = nil } else { listedAtStop[session]?.subtract(told) }
        case .userPromptSubmit:
            untoldSubagents[session] = nil
            listedAtStop[session] = nil
        default:
            break
        }
    }

    /// Whether `event` is a prompt that wakes the agent: one of Claude Code's, such as a background task's
    /// result, or the main agent's session cron that came due.
    private func isWake(_ event: ClaudeHookEvent) -> Bool {
        guard event.name == .userPromptSubmit else { return false }
        if event.isInjectedPrompt { return true }
        guard event.subagentID == nil, let prompt = event.prompt else { return false }
        return crons[event.sessionID]?.contains { $0.fired(as: prompt) } ?? false
    }

    /// Forgets what `event` ends: the session, the turn, a subagent's tasks.
    private mutating func forget(after event: ClaudeHookEvent) {
        let session = event.sessionID
        switch event.name {
        case .sessionEnd:
            forget(session: session)
        case .sessionStart
        where event.subagentID == nil && [.startup, .resume].contains(Self.startReason(event.source)):
            // A new process runs the session: the tasks of an earlier one ended with it.
            forget(session: session)
        case .userPromptSubmit where event.subagentID == nil && !isWake(event):
            startedInTurn[session] = nil
        case .stop where event.subagentID == nil, .stopFailure where event.subagentID == nil:
            startedInTurn[session] = nil
        case .postToolUse
        where event.subagentID == nil && event.toolStatus == "completed"
            && Self.subagentTools.contains(event.toolName ?? ""):
            // The `Agent` call returned its subagent's answer: what it started is the session's own now.
            if let agent = event.toolAgentID { owners.forget(agent: agent) }
        default:
            break
        }
    }

    /// A prompt: the agent's wake, or the user's with its words as one line.
    private func promptKind(of event: ClaudeHookEvent) -> AgentEvent.Kind {
        guard !isWake(event) else { return .promptSubmitted(by: .wake, title: event.sessionTitle) }
        let line = event.prompt.flatMap(TranscriptText.promptLine)
        return .promptSubmitted(by: .user, title: event.sessionTitle, line: line)
    }

    private mutating func kind(of event: ClaudeHookEvent) -> AgentEvent.Kind? {
        let main = event.subagentID == nil
        switch event.name {
        case .sessionStart:
            return .sessionStarted(reason: Self.startReason(event.source), title: event.sessionTitle)
        case .sessionEnd:
            return .sessionEnded(reason: Self.endReason(event.reason))
        case .userPromptSubmit:
            return promptKind(of: event)
        case .preToolUse, .permissionRequest, .elicitation, .postToolUse, .postToolUseFailure, .elicitationResult:
            return Self.toolKind(of: event)
        case .stop:
            return .turnEnded(lastMessage: event.lastAssistantMessage, work: main ? work(of: event) : nil)
        case .stopFailure where event.error == Self.usageLimitError:
            return .limitReached(lastMessage: event.lastAssistantMessage, work: main ? work(of: event) : nil)
        case .stopFailure:
            return .turnFailed(
                error: event.error,
                details: event.errorDetails,
                lastMessage: event.lastAssistantMessage,
                work: main ? work(of: event) : nil,
                signedOut: event.error == Self.signedOutError ? true : nil
            )
        case .subagentStart:
            return .subagentStarted
        case .subagentStop:
            // A background `Agent` call's `PostToolUse` names no copy (Claude Code 2.1.302), but its subagent
            // stops in it, or in a folder inside it.
            let inCopy = event.subagentID.map { SubagentCopyNames.claude.mayBeCopy(event.cwd, of: $0) } ?? false
            return .subagentEnded(work: work(of: event), maybeInCopy: inCopy)
        case .notification, .other:
            return nil
        }
    }

    /// The kind of an event around a tool call or an MCP server's question.
    private static func toolKind(of event: ClaudeHookEvent) -> AgentEvent.Kind {
        if event.agentStatus == .needsYou {
            return .needsUser(activity: event.activity, ask: event.ask)
        }
        switch event.name {
        case .preToolUse:
            return .working(activity: event.activity)
        case .postToolUse where subagentTools.contains(event.toolName ?? ""):
            let run = Self.run(event.toolStatus)
            return .helperLaunched(HelperLaunch(subagent: event.toolAgentID, copy: event.toolWorktreePath, run: run))
        default:
            return .working(activity: nil)
        }
    }

    /// The error class of a `StopFailure` at the usage limit of the user's subscription.
    private static let usageLimitError = "rate_limit"
    /// The error class of a `StopFailure` whose agent is not signed in.
    private static let signedOutError = "authentication_failed"

    /// The tools whose call runs a subagent.
    private static let subagentTools: Set<String> = ["Agent", "Task"]

    /// Takes the list of `event` as the truth about which tasks of its session run.
    ///
    /// - Returns: The background work the list shows, each task with its kind and owner; `nil` when the
    ///   event has no list.
    private mutating func work(of event: ClaudeHookEvent) -> BackgroundWork? {
        guard event.backgroundAgents != nil || event.backgroundTasks != nil else { return nil }
        let listed = event.backgroundTasks ?? [:]
        let session = event.sessionID
        owners.take(running: Set(listed.keys), session: session)
        monitors = monitors.filter { $0.value != session || listed[$0.key] != nil }
        deadlines = deadlines.filter { $0.value.session != session || listed[$0.key] != nil }
        var tasks = listed.reduce(into: [String: RunningTask]()) { tasks, entry in
            let (id, kind) = entry
            tasks[id] = RunningTask(
                kind: monitors[id] != nil ? .monitor : kind,
                command: event.backgroundCommands?[id],
                owner: owners.agent(of: id),
                deadline: deadlines[id]?.at
            )
        }
        for cron in crons[session] ?? [] { tasks[Self.cronTaskPrefix + cron.id] = RunningTask(kind: .cron) }
        let inFlight = (event.backgroundAgents ?? []).union(tasks.values.compactMap(\.owner))
        handbacks = handbacks.filter { $0.value.session != session || inFlight.contains($0.key) }
        let delivered = Set(handbacks.filter { $0.value.session == session && $0.value.ended }.keys)
        pendingLog = Self.log(event, tasks: tasks)
        // A failed turn wakes nobody.
        let wakes = event.name == .stop && event.subagentID == nil && event.backgroundTasks != nil
        let awaited = wakes ? (startedInTurn[session] ?? []).union(listedAtStop[session] ?? []) : []
        // One whose own task still runs is not over: its notice follows that task's end.
        let untold = wakes ? (untoldSubagents[session] ?? []).subtracting(tasks.values.compactMap(\.owner)) : []
        if event.name == .stop, event.subagentID == nil {
            listedAtStop[session] = Set(listed.keys.filter { owners.agent(of: $0) == nil })
        }
        return BackgroundWork(
            agents: event.backgroundAgents ?? [],
            tasks: tasks,
            wakeExpected: !awaited.isSubset(of: listed.keys) || !untold.isEmpty,
            delivered: delivered.isEmpty ? nil : delivered
        )
    }

    /// The start of the id of a session cron among the tasks, which keeps it apart from a task's own id.
    private static let cronTaskPrefix = "cron:"

    /// The log of the `background_tasks` list of `event`: each entry's type, id, status and description, with the
    /// owner and deadline of a running task, then the session crons; commands and prompts are never logged.
    private static func log(_ event: ClaudeHookEvent, tasks: [String: RunningTask]) -> AgentHookLog {
        let entries = (event.backgroundEntries ?? []).map { entry in
            let id = entry.id ?? "?"
            let task = tasks[id]
            let owner = task?.owner.map { " owner \($0)" } ?? ""
            let deadline = task?.deadline.map { " until \($0.formatted(.iso8601))" } ?? ""
            return (
                "\(entry.type ?? "?") \(id) \(entry.status ?? "?")\(owner)\(deadline)",
                entry.description ?? ""
            )
        }
        let crons = tasks.keys.filter { $0.hasPrefix(cronTaskPrefix) }.sorted()
        let listed = (entries.map(\.0) + crons).joined(separator: "; ")
        let descriptions = entries.map(\.1).joined(separator: "; ")
        let source = event.subagentID.map { "subagent \($0)" } ?? "agent"
        return AgentHookLog(
            message: "\(event.name.rawName) of \(source) lists [\(listed)]",
            detail: "described [\(descriptions)]"
        )
    }

    private static func startReason(_ source: String?) -> SessionStartReason {
        switch source {
        case "resume": .resume
        case "clear": .clear
        case "compact": .compact
        case "fork": .fork
        default: .startup
        }
    }

    private static func endReason(_ reason: String?) -> SessionEndReason {
        switch reason {
        case "clear": .clear
        case "resume": .resume
        default: .exit
        }
    }

    /// How a subagent runs once its `Agent` call returned with `status`.
    private static func run(_ status: String?) -> HelperLaunch.Run {
        switch status {
        case "completed": .finished
        case "async_launched": .background
        default: .other
        }
    }
}
