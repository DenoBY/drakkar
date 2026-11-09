#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// How the program of a pane ended.
package struct PaneExit: Sendable, Hashable {
    package var code: Int32
    package var date: Date

    package init(code: Int32, date: Date) {
        self.code = code
        self.date = date
    }
}

/// How an agent's turn ended, as its ended or failed turn told.
package struct AgentTurnEnd: Sendable, Hashable {
    /// Its last message, `nil` when the event gave none.
    package var message: String?
    /// What failed, for a failed turn: its details, else its error class.
    package var failure: String?
    package var date: Date

    package init(message: String?, failure: String?, date: Date) {
        self.message = message
        self.failure = failure
        self.date = date
    }
}

/// The status of one agent's turn as the facts about it tell: its events, the background work they list, the
/// shells found to serve, the deadlines of its tasks, its session registry, the start of its program, its exit and
/// the end of its usage limit.
///
/// The same type follows an agent wherever it is followed: the engine of the agent's machine and the window both
/// apply each fact to it, so they show one status. Each fact comes with its time; what waits for a time to pass
/// (the agent's wake, its prompt, the registry's idle, a deadline, a limit's end) is the caller's to wait for.
package struct AgentTurn: Sendable, Hashable {
    /// Status from the agent's events and the facts after them.
    package var status: AgentStatus = .idle
    /// From launch until the agent's first event: it shows as working.
    ///
    /// An agent launched with its prompt starts until that prompt is submitted, past its session start.
    package var isStarting = false
    /// True from a launch with its prompt already sent until the agent's first event after its session start.
    package var startsWithPrompt = false
    /// Set for a moment after the registry made the agent idle, until its next event: the end of its turn may
    /// come just after.
    package var idleSettle: UUID?
    /// The tool the agent waits on or runs, such as `Bash`.
    package var statusDetail: String?
    /// What the agent asks of the user while it needs them, from the event that asked; `nil` when that event did
    /// not tell.
    package var ask: AgentAsk?
    /// The agent's session.
    package var sessionID: String?
    /// The session the agent ended to go on in another one, which its next session start names.
    package var leftSession: String?
    /// When an agent event last set ``status``; the agent's session registry only overrides what is older.
    package var hookStatusDate: Date?
    /// The agent's subagents and other background tasks that run, and the subagent that asks.
    package var background = AgentBackground()
    /// How the agent's last turn ended, from its last ended or failed turn.
    package var lastTurnEnd: AgentTurnEnd?
    /// Set when the agent's own turn ended at the usage limit, until its status is reported.
    package var reachedLimit = false
    /// Set when the agent went idle because its usage limit started over, until its next event: that idle is no
    /// Esc, and the work it stopped is not over.
    package var limitEnded = false
    /// Set after the agent's process ended.
    package var exit: PaneExit?
    /// How many times a fact set ``status`` as news, ``statusSetAt`` the last: a change the agent's work made, not
    /// the registry's guess.
    package private(set) var statusSets = 0
    /// When a fact last set ``status`` as news.
    package private(set) var statusSetAt: Date?

    package init() {}

    /// ``status`` as it shows: a code of 0 is the usual `/exit`, idle; a starting agent works.
    package var ownStatus: AgentStatus {
        if exit?.code == 0 { return .idle }
        return isStarting ? .working : status
    }

    /// True when `event` is of the agent's session, or starts the session it goes on in after a `/clear`, a resume
    /// or a compaction, or after it ended its session for a fork of it (`/branch`).
    ///
    /// Another session can carry the pane's id, such as a background copy the agent forked: its events must not
    /// move the status or the session. An agent with no session yet takes any.
    package func owns(_ event: AgentEvent) -> Bool {
        guard let sessionID, event.sessionID != sessionID else { return true }
        guard case .sessionStarted(let reason, _) = event.kind else { return false }
        // A background copy starts as a fork too, while the agent's session goes on.
        return reason.agentGoesOn || (reason == .fork && leftSession == sessionID)
    }

    /// The agent's program starts: `withPrompt` when its prompt goes with it, so it starts until that prompt is
    /// submitted.
    package mutating func launch(withPrompt: Bool) {
        isStarting = true
        startsWithPrompt = withPrompt
        status = .idle
        background = AgentBackground()
    }

    /// Takes one of the agent's events, or one of its subagents'.
    ///
    /// - Parameters:
    ///   - event: The event.
    ///   - ask: What the event asks of the user, ready to show.
    ///   - limitResetsAt: When a usage limit that ends the turn starts over, `nil` when unknown.
    ///   - now: The time of the event when it does not tell its own.
    package mutating func apply(_ event: AgentEvent, ask: AgentAsk?, limitResetsAt: Date?, now: Date) {
        // An event says what the registry's idle only guessed.
        idleSettle = nil
        limitEnded = false
        // Idle between its session's start and its prompt, a workspace's agent would release the agent that
        // created the workspace for a moment, and that agent's wait for the report would end with nothing.
        if !event.startsSession || !startsWithPrompt {
            isStarting = false
            startsWithPrompt = false
        }
        applyStatus(of: event, ask: ask, limitResetsAt: limitResetsAt, now: now)
        // What a subagent runs is not the agent's; its question set its own detail.
        if event.subagentID != nil { return }
        applyOwn(event, now: now)
    }

    /// Takes the session, what the agent runs and how its turn ended from one of its own events.
    private mutating func applyOwn(_ event: AgentEvent, now: Date) {
        switch event.kind {
        case .sessionStarted:
            sessionID = event.sessionID
        case .sessionEnded(let reason) where reason.agentGoesOn:
            leftSession = event.sessionID
        case .promptSubmitted:
            sessionID = event.sessionID
        case .working(let activity?), .needsUser(let activity?, _):
            statusDetail = activity
        case .turnEnded(let message, _):
            statusDetail = nil
            lastTurnEnd = AgentTurnEnd(message: message, failure: nil, date: now)
        case .turnFailed(let error, let details, let message, _):
            statusDetail = error
            lastTurnEnd = AgentTurnEnd(message: message, failure: details ?? error, date: now)
        case .limitReached(let message, _):
            statusDetail = nil
            lastTurnEnd = AgentTurnEnd(message: message, failure: nil, date: now)
            reachedLimit = true
        default:
            break
        }
    }

    /// Takes the status one of the agent's events or one of its subagents' says.
    private mutating func applyStatus(of event: AgentEvent, ask: AgentAsk?, limitResetsAt: Date?, now: Date) {
        if let id = event.subagentID {
            applySubagentStatus(of: event, id: id, ask: ask, now: now)
            return
        }
        let wasAsked = background.asking != nil
        noteBackground(inOwn: event)
        guard var reported = event.status else {
            if event.endsSession, wasAsked || status.isWaiting { setStatus(.idle, at: event, now: now) }
            return
        }
        if reported.isLimit { reported = .limit(resetsAt: limitResetsAt) }
        let own = background.resting(reported)
        // A subagent's question stays up over the agent's own work; it goes on under it. The agent's own
        // question shows and stays once the subagent's is answered.
        if background.asking != nil {
            background.statusUnderAsk = own
            background.askUnder = own == .needsYou ? ask : nil
            guard own == .needsYou else { return }
        }
        setStatus(own, at: event, now: now)
        self.ask = own == .needsYou ? ask : nil
    }

    /// Takes what an event of the agent itself tells about its subagents and its turn.
    private mutating func noteBackground(inOwn event: AgentEvent) {
        switch event.kind {
        case .promptSubmitted(by: .user, _):
            // The user's prompt: a lost end of a subagent or a task's end must not keep the agent waiting;
            // the next list tells which still run. The agent's own prompt that wakes it with a background
            // task's result continues the work.
            background = background.forgettingWork()
        case .promptSubmitted:
            background.woke()
        case .sessionEnded:
            background = AgentBackground()
        case .helperLaunched(let launch) where launch.run == .finished:
            // The call returned its subagent's answer, even when the subagent's end got lost.
            if let id = launch.subagent {
                background.stop(id)
                background.forgetTasks(of: id)
            }
        case .turnEnded(_, let work), .turnFailed(_, _, _, let work), .limitReached(_, let work):
            if let work {
                background.take(work.agents)
                background.take(tasksOf: work)
            }
            background.endTurn(wakeExpected: work?.wakeExpected ?? false)
            // A turn ends only once a foreground subagent's question is over: one still up is a
            // background subagent's.
            if let asker = background.asking, !background.running.contains(asker) { _ = background.endAsk() }
        default:
            break
        }
    }

    /// Takes an event of subagent `id`: its start and stop count, a question makes the agent need the user, the
    /// asker's next event takes that back.
    private mutating func applySubagentStatus(of event: AgentEvent, id: String, ask: AgentAsk?, now: Date) {
        switch event.kind {
        case .subagentStarted:
            background.start(id)
        case .subagentEnded(let work, _):
            background.stop(id)
            if let work {
                background.take(work.agents, stopping: id)
                background.take(tasksOf: work)
            }
        case .turnFailed, .limitReached:
            // An API error ended it; no end of the subagent follows.
            background.stop(id)
        default:
            break
        }
        if case .needsUser(let activity, _) = event.kind {
            background.ask(id, over: status, asking: self.ask)
            statusDetail = activity
            setStatus(.needsYou, at: event, now: now)
            self.ask = ask
            return
        }
        if background.asking == id {
            // Answered, or the asker went on or stopped another way.
            let under = background.askUnder
            let back = background.resting(background.endAsk() ?? .working)
            setStatus(back, at: event, now: now)
            self.ask = back == .needsYou ? under : nil
        } else if let under = background.statusUnderAsk {
            background.statusUnderAsk = background.resting(under)
        } else if status.isWaiting, background.resting(status) != status {
            setStatus(background.resting(status), at: event, now: now)
        }
    }

    /// Takes `ids`, background shells of the agent found to serve at `now`: an agent whose turn is over and that
    /// waited only for them is done, one that waits for more waits for the rest.
    package mutating func noteServers(_ ids: Set<String>, now: Date) {
        background.noteServers(ids)
        if let under = background.statusUnderAsk {
            background.statusUnderAsk = background.resting(under)
        } else if status.isWaiting {
            let rested = background.hasWork ? background.resting(status) : .done
            guard rested != status else { return }
            set(rested, at: now)
        }
    }

    /// Takes the background tasks whose deadline is not after `now` as over: an agent whose turn is over and that
    /// waited only for them is done, or waits to wake when one of them was its own.
    ///
    /// - Returns: The ids of the tasks it took as over.
    package mutating func expireTasks(at now: Date) -> Set<String> {
        let over = background.expire(at: now)
        guard !over.isEmpty else { return [] }
        if let under = background.statusUnderAsk {
            background.statusUnderAsk = background.resting(under)
        } else if status.isWaiting {
            let rested = background.resting(.done)
            if rested != status { set(rested, at: now) }
        }
        return over
    }

    /// The agent's last background subagent stopped and the agent did not take up its result by `now`: the turn
    /// is over.
    package mutating func finishWaiting(now: Date) {
        guard status == .waiting(agents: 0) else { return }
        set(.done, at: now)
    }

    /// The usage limit the agent was at started over at `now`: it is idle.
    package mutating func endLimit(now: Date) {
        set(.idle, at: now)
        limitEnded = true
    }

    /// The agent's process ended with `code` at `now`.
    package mutating func noteExit(code: Int32, now: Date) {
        exit = PaneExit(code: code, date: now)
        isStarting = false
        // A gone agent has no idle to settle: a pending settle would keep it busy until the grace ends.
        idleSettle = nil
        // ``ownStatus`` shows code 0 as idle. The code may be the one of the `login` wrapper, so a crash that the
        // wrapper reports as 0 looks the same.
        set(.exited(code: code), at: now)
    }

    /// The agent typed in a shell is gone: nothing of its turn is left.
    package mutating func leaveShell() {
        status = .idle
        background = AgentBackground()
        statusDetail = nil
        ask = nil
        sessionID = nil
    }

    /// Takes the status the agent reports for its process where its events say nothing: Esc ends no turn, and an
    /// answered permission prompt no event until the tool is done.
    ///
    /// Only a working agent or one that asks changes, and only to a status that changed after its last event. The
    /// entry tells about the agent's own loop, so not while it waits for its background subagents, nor while one
    /// of those asks: the loop is idle then. A subagent that asks while the loop works is answered (busy) or
    /// refused with Esc (idle) as the agent's own question is.
    ///
    /// - Parameter live: The running process of the agent's session.
    package mutating func adopt(_ live: AgentPresence) {
        guard exit == nil, !isStarting, status == .working || status == .needsYou,
            background.asking == nil || background.statusUnderAsk == .working, live.sessionID == sessionID,
            let changed = live.statusUpdatedAt, let hook = hookStatusDate, changed > hook
        else { return }
        let reported: AgentStatus? =
            switch live.status {
            case .busy: .working
            case .waiting: .needsYou
            case .idle: .idle
            case .unknown: nil
            }
        guard let reported, reported != status else { return }
        if background.asking != nil {
            // Its question is over: the loop is not waiting for the user any more.
            _ = background.endAsk()
        }
        status = reported
        // What it worked on or waited for is over.
        if reported == .idle { statusDetail = nil }
        // Asked without an event, it did not tell what for.
        ask = nil
    }

    private mutating func setStatus(_ new: AgentStatus, at event: AgentEvent, now: Date) {
        hookStatusDate = event.receivedAt ?? now
        set(new, at: hookStatusDate ?? now)
    }

    private mutating func set(_ new: AgentStatus, at date: Date) {
        status = new
        statusSets += 1
        statusSetAt = date
    }
}

extension AgentStatus {
    /// True while the agent's turn is over and its background subagents or other tasks, or the workspaces
    /// it created still work.
    package var isWaiting: Bool {
        if case .waiting = self { return true }
        return false
    }
}
