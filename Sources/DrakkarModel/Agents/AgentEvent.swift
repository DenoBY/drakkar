#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Something an agent running in a Drakkar pane did, as its adapter tells it: a session started, a prompt
/// came, a tool runs, the turn ended.
///
/// The adapter of each agent reads the agent's own events (Claude Code's hooks) and turns them into these;
/// the stores follow agents only through them.
package struct AgentEvent: Sendable, Hashable, Codable {
    /// What happened.
    package enum Kind: Sendable, Hashable, Codable {
        /// A session started in the agent, or went on in it after a `/clear`, a resume or a compaction.
        case sessionStarted(reason: SessionStartReason, title: String?)
        case sessionEnded(reason: SessionEndReason)
        /// A prompt came: the user's, or the agent's own that wakes it with the result of its background work.
        /// `line` is the user's prompt as one line, for the name of a session that has no title yet; `nil` for a
        /// wake and for a prompt of nothing but pastes and files.
        case promptSubmitted(by: PromptAuthor, title: String?, line: String? = nil)
        /// The agent works, such as on a tool; `activity` is what it runs, ready to show, `nil` when the
        /// event does not tell and what it ran before still holds.
        case working(activity: String?)
        /// The agent waits for the user: a question, a permission prompt. `activity` is what it was about to
        /// run, `ask` what it asks.
        case needsUser(activity: String?, ask: AgentAsk.Draft?)
        /// A call that runs a subagent returned; the agent works on.
        case helperLaunched(HelperLaunch)
        /// The agent's turn ended; `work` is what still runs in the background, `nil` when the event does not
        /// tell.
        case turnEnded(lastMessage: String?, work: BackgroundWork?)
        /// The agent's turn ended in an error, such as a server error; `signedOut` true when the agent is not signed
        /// in, the machine's trouble rather than the agent's (optional on the wire, as every added field).
        case turnFailed(
            error: String?,
            details: String?,
            lastMessage: String?,
            work: BackgroundWork?,
            signedOut: Bool? = nil
        )
        /// The agent's turn ended at the usage limit of the user's subscription: it works on once the limit
        /// starts over.
        case limitReached(lastMessage: String?, work: BackgroundWork?)
        case subagentStarted
        /// The subagent of the event ended its turn; `maybeInCopy` is true when it may have worked in a copy of
        /// its own, a guess.
        case subagentEnded(work: BackgroundWork?, maybeInCopy: Bool)
    }

    package var agent: AgentKind
    /// The Drakkar pane the agent runs in; `nil` when the event did not say.
    package var paneID: String?
    package var sessionID: String
    /// The subagent that fired the event, `nil` for the agent itself.
    package var subagentID: String?
    /// When Drakkar got the event; the order of events against other sources of status goes by it.
    package var receivedAt: Date?
    /// The folder the agent or subagent works in.
    package var cwd: URL?
    package var worktreeAdd: WorktreeAddCommand?
    package var workFolders: [String]?
    package var tasksEndedByWake: Set<String>?
    package var kind: Kind

    package init(
        agent: AgentKind,
        paneID: String? = nil,
        sessionID: String,
        subagentID: String? = nil,
        receivedAt: Date? = nil,
        cwd: URL? = nil,
        worktreeAdd: WorktreeAddCommand? = nil,
        workFolders: [String]? = nil,
        tasksEndedByWake: Set<String>? = nil,
        kind: Kind
    ) {
        self.agent = agent
        self.paneID = paneID
        self.sessionID = sessionID
        self.subagentID = subagentID
        self.receivedAt = receivedAt
        self.cwd = cwd
        self.worktreeAdd = worktreeAdd
        self.workFolders = workFolders
        self.tasksEndedByWake = tasksEndedByWake
        self.kind = kind
    }

    /// The status this event puts the agent in, `nil` when it says nothing about the status.
    package var status: AgentStatus? {
        switch kind {
        case .promptSubmitted, .working, .helperLaunched: .working
        case .needsUser: .needsYou
        case .turnEnded: .done
        case .turnFailed: .error
        case .limitReached: .limit(resetsAt: nil)
        case .sessionStarted, .sessionEnded, .subagentStarted, .subagentEnded: nil
        }
    }

    /// The background work the event lists, `nil` when it lists none.
    package var work: BackgroundWork? {
        switch kind {
        case .turnEnded(_, let work), .turnFailed(_, _, _, let work, _), .limitReached(_, let work),
            .subagentEnded(let work, _):
            work
        default: nil
        }
    }

    /// True for the end of a turn, done, failed or at the usage limit.
    package var endsTurn: Bool {
        switch kind {
        case .turnEnded, .turnFailed, .limitReached: true
        default: false
        }
    }

    /// True for the start of a session.
    package var startsSession: Bool {
        if case .sessionStarted = kind { return true }
        return false
    }

    var resumesSession: Bool {
        if case .sessionStarted(reason: .resume, _) = kind { return true }
        return false
    }

    /// True for the end of a session.
    package var endsSession: Bool {
        if case .sessionEnded = kind { return true }
        return false
    }

    /// True for the user's prompt; the agent's own prompt that wakes it is not one.
    package var isUserPrompt: Bool {
        if case .promptSubmitted(by: .user, _, _) = kind { return true }
        return false
    }

    /// True for any prompt, the user's or the one that wakes the agent.
    package var isPrompt: Bool {
        if case .promptSubmitted = kind { return true }
        return false
    }

    /// The moment a starting session or subagent may get context; `nil` for other events.
    package var contextMoment: AgentContextMoment? {
        switch kind {
        case .sessionStarted: .sessionStart
        case .subagentStarted: .subagentStart
        default: nil
        }
    }

    /// The title the session has, from the start of a session or a prompt; `nil` when the event names none.
    package var sessionTitle: String? {
        switch kind {
        case .sessionStarted(_, let title), .promptSubmitted(_, let title, _): title
        default: nil
        }
    }

    package var userPromptLine: String? {
        if case .promptSubmitted(by: .user, _, let line) = kind { line } else { nil }
    }
}

/// Why a session started.
package enum SessionStartReason: Sendable, Hashable, Codable {
    /// A new agent, or a reason the agent does not name.
    case startup
    case resume
    /// `/clear` ended the last session in the same agent.
    case clear
    /// The conversation was compacted into a new session.
    case compact
    /// A session forked from another.
    case fork

    /// True when the session takes over from the last one in the same agent.
    ///
    /// That is a `/clear`, a resume or a compaction; a fork or a startup is a session of its own.
    package var agentGoesOn: Bool {
        [.resume, .clear, .compact].contains(self)
    }
}

/// Why a session ended.
package enum SessionEndReason: Sendable, Hashable, Codable {
    /// `/clear`: another session goes on in the same agent.
    case clear
    /// A resume: another session goes on in the same agent.
    case resume
    /// The agent itself ended, or a reason it does not name.
    case exit

    /// True when the agent goes on in another session.
    package var agentGoesOn: Bool {
        self != .exit
    }
}

/// Who wrote a prompt.
package enum PromptAuthor: Sendable, Hashable, Codable {
    case user
    /// The agent's own prompt that wakes it with the result of its background work, such as a finished
    /// background subagent or shell.
    case wake
}

/// When an agent may get context added to what it reads.
package enum AgentContextMoment: Sendable, Hashable {
    /// A session of the agent starts.
    case sessionStart
    /// A subagent of it starts.
    case subagentStart
    /// A prompt came, before the agent reads it.
    case prompt
}

/// A call of the agent that runs a subagent, as it returned.
package struct HelperLaunch: Sendable, Hashable, Codable {
    /// How the subagent runs once the call returned.
    package enum Run: Sendable, Hashable, Codable {
        /// It finished: the call returned its answer.
        case finished
        /// It goes on in the background, queued or running.
        case background
        /// Anything else the agent tells.
        case other
    }

    /// The subagent the call ran; `nil` when the agent did not say.
    package var subagent: String?
    /// The copy the subagent worked in; `nil` without one, or when the agent did not say.
    package var copy: URL?
    package var run: Run

    package init(subagent: String? = nil, copy: URL? = nil, run: Run = .other) {
        self.subagent = subagent
        self.copy = copy
        self.run = run
    }
}

/// What still runs in the background of an agent's session, as the end of a turn lists it.
package struct BackgroundWork: Sendable, Hashable, Codable {
    /// Subagents running or about to, by id.
    package var agents: Set<String>
    /// The other tasks still running, by id.
    package var tasks: [String: RunningTask]
    /// True when background work of the agent is over and its notice waits for the end of the turn this event ends:
    /// the agent wakes with it right after.
    package var wakeExpected: Bool
    /// Subagents that gave their caller their final result and ended their turn since: what they left running
    /// in the background, themselves too, is not waited for. `nil` when the agent did not tell (optional on the
    /// wire, as every added field).
    package var delivered: Set<String>?

    package init(
        agents: Set<String> = [],
        tasks: [String: RunningTask] = [:],
        wakeExpected: Bool = false,
        delivered: Set<String>? = nil
    ) {
        self.agents = agents
        self.tasks = tasks
        self.wakeExpected = wakeExpected
        self.delivered = delivered
    }

    /// The subagents in flight: running themselves, or waiting for a running task they started.
    package var agentsInFlight: Set<String> {
        agents.union(tasks.values.compactMap(\.owner))
    }

    /// True while the work keeps the agent's turn going: a subagent or task in flight, or a task that just ended
    /// and wakes the agent; a subagent that gave its final result holds nothing, nor does what it left running, nor a
    /// shell of the agent's own that never ends.
    package var holds: Bool {
        let delivered = delivered ?? []
        return wakeExpected || !agentsInFlight.subtracting(delivered).isEmpty
            || tasks.values.contains { $0.owner.map { !delivered.contains($0) } ?? !$0.neverEnds }
    }
}

/// A background task of an agent other than a subagent, as the end of a turn lists it.
package struct RunningTask: Sendable, Hashable, Codable {
    package var kind: BackgroundTaskKind
    /// The command of a shell; `nil` for other kinds or when the agent does not tell.
    package var command: String?
    /// The subagent that started the task, `nil` for the agent's own or when unknown.
    ///
    /// Such a subagent waits for the task out of ``BackgroundWork/agents`` and goes on once it is done.
    package var owner: String?
    /// When the task is over at the latest, even with no event that tells: the agent stops a task with a time
    /// limit once it is up. `nil` for a task with no limit, or when the agent did not tell.
    package var deadline: Date?

    package init(kind: BackgroundTaskKind, command: String? = nil, owner: String? = nil, deadline: Date? = nil) {
        self.kind = kind
        self.command = command
        self.owner = owner
        self.deadline = deadline
    }

    /// True for a shell whose command never ends on its own, such as `caffeinate -di`: it wakes nobody.
    package var neverEnds: Bool {
        kind == .shell && command.map(EndlessCommand.matches) == true
    }
}

/// How soon an agent follows up its own events, which Drakkar waits for before it takes them as final.
package struct AgentTimings: Sendable, Hashable {
    /// How long an agent whose last background work ended, or whose end of turn was sent the reports of its
    /// workspaces, may take to wake up with them before its turn counts as over.
    package var wakeGrace: Duration
    /// How long an agent launched with its prompt may start before that prompt is submitted.
    package var promptGrace: Duration
    package var startGrace: Duration?

    package init(wakeGrace: Duration, promptGrace: Duration, startGrace: Duration? = nil) {
        self.wakeGrace = wakeGrace
        self.promptGrace = promptGrace
        self.startGrace = startGrace
    }
}
