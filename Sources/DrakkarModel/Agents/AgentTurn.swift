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

/// A fact about an agent's turn besides its events: what the window did with its pane, or what came of a wait, a check
/// or the agent's session registry.
///
/// Whoever learns a fact applies it to its own ``AgentTurn`` and tells it on: the window tells the engine of its
/// machine what it did with a pane (`agent.turn`), the engine tells its subscribers what its waits and checks found
/// (the `agents` topic), so both turns take the same facts in the same order.
package enum AgentTurnFact: Sendable, Hashable, Codable {
    /// The agent's program starts on `session` when it is known; `withPrompt` when its prompt goes with it.
    case launched(withPrompt: Bool, session: String?)
    /// The start of the agent's program asks the user this before the agent runs; `nil` once it is answered.
    case startAsks(String?)
    /// The agent's program could not start.
    case launchFailed
    /// The agent's program was not found.
    case programMissing
    /// The agent's process ended with `code`.
    case exited(code: Int32)
    /// The pane's workspace was deleted: its agent ended and starts no more there.
    case retired
    /// The agent typed in a shell pane is gone; the pane is a shell again.
    case shellLeft
    /// The prompt the agent was launched with did not come within its grace after the session start.
    case promptLapsed
    /// The agent did not wake within its grace after its last background work ended; `since` is the time of the
    /// event that made it wait, which a later event replaces.
    case wakeLapsed(since: Date?)
    /// The agent's session registry tells what its process does; `settle` names the wait for an end of turn after an
    /// idle it made of a busy agent.
    case registry(AgentPresence, settle: UUID)
    /// The wait `settle` for an end of turn after the registry's idle passed without an event.
    case idleSettled(UUID)
    /// The background tasks with a deadline not after the date are over.
    case tasksExpired(at: Date)
    /// The background shells found to serve.
    case serversFound(Set<String>)
    /// The usage limit the agent was at started over.
    case limitEnded
    /// The question of this subagent was answered away from the agent's terminal: no event tells it before the work it
    /// allowed is over.
    case subagentAnswered(String)
    /// The agent's own question was answered away from its terminal, at this time, so that it goes on: its session
    /// registry may tell it late or not at all.
    case askAnswered(at: Date)
    /// One count of the workspaces the agent created (``AgentTurn/takeChildren(_:now:)``).
    case children(ChildHolds)
    /// The agent's end of turn waits for reports of the workspaces it created and messages of other agents.
    case reportWaitOpened
    /// The agent's wait for reports ended with nothing.
    case reportWaitEnded
    /// The agent's end of turn has nothing to wait for: no workspace it created is left, nor the agent that created
    /// its own.
    case reportWakeClosed
    /// The answer `id` sent the agent's end of turn reports of its workspaces.
    case reportsSent(UUID)
    /// The answer `id` sent the agent only messages of other agents.
    case messagesSent(UUID)
    /// The wake the answer `id` sent did not come: the agent never got it, or did not wake within its grace.
    case reportWakeLapsed(UUID)
    /// The host ended the agent when `isEnded`, else the window that runs its terminal ends it.
    case idleLapsed(isEnded: Bool)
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
    package private(set) var startQuestion: String?
    /// True from a launch with its prompt already sent until the agent's first event after its session start.
    package var startsWithPrompt = false
    /// Set for a moment after the registry made the agent idle, until its next event: the end of its turn may
    /// come just after.
    package var idleSettle: UUID?
    /// The tool the agent waits on or runs, such as `swift test`.
    package var statusDetail: String?
    /// What the agent asks of the user while it needs them, from the event that asked; `nil` when that event did
    /// not tell.
    package var ask: AgentAsk?
    /// The agent's session.
    package var sessionID: String?
    /// The session the agent ended to go on in another one, which its next session start names.
    package var leftSession: String?
    /// The session of the program that ran here before this one: its late events must not name the session of an agent
    /// that has not told its own yet.
    package private(set) var pastSession: String?
    /// When an agent event last set ``status``; the agent's session registry only overrides what is older.
    package var hookStatusDate: Date?
    /// The agent's subagents and other background tasks that run, and the subagent that asks.
    package var background = AgentBackground()
    package private(set) var workFolders = AgentWorkFolders()
    /// How the agent's last turn ended, from its last ended or failed turn.
    package var lastTurnEnd: AgentTurnEnd?
    /// What the workspaces the agent created hold of its turn, and the wake their reports bring it.
    package var hold = AgentHold()
    /// Set when the agent's own turn ended at the usage limit, until its status is reported.
    package var reachedLimit = false
    package internal(set) var userAnswer = UserAnswer.none
    package var isLaunchedByAgent = false
    /// Set when the agent went idle because its usage limit started over, until its next event: that idle is no
    /// Esc, and the work it stopped is not over.
    package var limitEnded = false
    /// Set after the agent's process ended.
    package var exit: PaneExit?
    /// Set once the pane's workspace was deleted: its agent ended and starts no more there.
    package var isRetired = false
    /// How many times a fact set ``status`` as news, ``statusSetAt`` the last: a change the agent's work made, not
    /// the registry's guess.
    package private(set) var statusSets = 0
    /// When a fact last set ``status`` as news.
    package private(set) var statusSetAt: Date?

    package init() {}

    package var isRunning: Bool { exit == nil && !isRetired }

    /// ``status`` as it shows: a retired agent and a code of 0, the usual `/exit`, are idle; a starting agent works.
    package var ownStatus: AgentStatus {
        if isRetired || exit?.code == 0 { return .idle }
        return isStarting ? (startQuestion == nil ? .working : .needsYou) : status
    }

    /// Takes a fact besides the agent's events at `now`.
    ///
    /// - Returns: False when the fact no longer holds and changed nothing, such as a wait that a later event ended.
    @discardableResult
    package mutating func take(_ fact: AgentTurnFact, now: Date) -> Bool {
        taking(fact, now: now).changed
    }

    /// Takes a fact besides the agent's events at `now`, as ``take(_:now:)`` does.
    ///
    /// - Returns: Whether the fact changed the turn, and what a count of the workspaces the agent created changed of
    ///   its hold (``takeChildren(_:now:)``), ``ChildHoldsChange/none`` for any other fact: their release may end the
    ///   turn, which the Delete it deferred follows (``DeferredDeleteStep/after(_:)``).
    package mutating func taking(_ fact: AgentTurnFact, now: Date) -> (changed: Bool, hold: ChildHoldsChange) {
        let before = self
        var hold = ChildHoldsChange.none
        switch fact {
        case .launched(let withPrompt, let session):
            launch(withPrompt: withPrompt, session: session)
        case .startAsks(let question):
            askAtStart(question)
        case .launchFailed:
            isStarting = false
            status = .error
        case .programMissing:
            isStarting = false
            status = .notFound
        case .exited(let code):
            noteExit(code: code, now: now)
        case .retired:
            isRetired = true
            workFolders = AgentWorkFolders()
        case .shellLeft:
            leaveShell()
        case .children(let children):
            hold = takeChildren(children, now: now)
        case _ where fact.isOfHold:
            takeHold(fact)
        default:
            takeFound(fact, now: now)
        }
        return (self != before, hold)
    }

    /// Takes what the reports of the workspaces the agent created do to its turn (``AgentHold``).
    private mutating func takeHold(_ fact: AgentTurnFact) {
        switch fact {
        case .reportWaitOpened: openReportWait()
        case .reportWaitEnded: endReportWait()
        case .reportWakeClosed: closeReportWake()
        case .reportsSent(let id): sendReports(id)
        case .messagesSent(let id): sendReports(id, onlyMessages: true)
        case .reportWakeLapsed(let id): lapseReportWake(id)
        default: break
        }
    }

    /// Takes what a wait or a check found; one that a later event outran changes nothing.
    private mutating func takeFound(_ fact: AgentTurnFact, now: Date) {
        switch fact {
        case .promptLapsed where startsWithPrompt:
            isStarting = false
            startsWithPrompt = false
        case .wakeLapsed(let since) where status == .waiting(agents: 0) && hookStatusDate == since:
            finishWaiting(now: now)
        case .registry(let live, let settle):
            let wasBusy = ownStatus.isBusy
            adopt(live)
            if status == .idle, wasBusy, !isStarting { idleSettle = settle }
        case .idleSettled(let settle) where idleSettle == settle:
            idleSettle = nil
        case .tasksExpired(let date):
            _ = expireTasks(at: date)
        case .serversFound(let ids):
            noteServers(ids, now: now)
        case .limitEnded where status.limitResetsAt != nil:
            endLimit(now: now)
        case .subagentAnswered, .askAnswered:
            takeAnswer(fact, now: now)
        default:
            break
        }
    }

    private mutating func takeAnswer(_ fact: AgentTurnFact, now: Date) {
        switch fact {
        case .subagentAnswered(let id) where background.asking == id:
            let back = endSubagentAsk()
            set(back, at: now)
        case .askAnswered(let date) where background.asking != nil:
            background.answerUnder(at: date)
        case .askAnswered(let date)
        where status == .needsYou && hookStatusDate.map { $0 < date } != false:
            ask = nil
            hookStatusDate = date
            set(.working, at: date)
        default:
            break
        }
    }

    /// True when `event` is of the agent's session, or starts the session it goes on in after a `/clear`, a resume
    /// or a compaction, or after it ended its session for a fork of it (`/branch`).
    ///
    /// Another session can carry the pane's id, such as a background copy the agent forked: its events must not
    /// move the status or the session. An agent with no session yet takes any but the past one's.
    package func owns(_ event: AgentEvent) -> Bool {
        guard let sessionID else { return event.sessionID != pastSession || event.resumesSession }
        guard event.sessionID != sessionID else { return true }
        guard case .sessionStarted(let reason, _) = event.kind else { return false }
        // A background copy starts as a fork too, while the agent's session goes on.
        return reason.agentGoesOn || (reason == .fork && leftSession == sessionID)
    }

    /// The agent's program starts, on `session` when it is known, else on the one its first event tells: `withPrompt`
    /// when its prompt goes with it, so it starts until that prompt is submitted.
    package mutating func launch(withPrompt: Bool, session: String? = nil) {
        isStarting = true
        askAtStart(nil)
        startsWithPrompt = withPrompt
        isLaunchedByAgent = false
        userAnswer = .none
        status = .idle
        background = AgentBackground()
        workFolders = AgentWorkFolders()
        exit = nil
        isRetired = false
        leaveSession()
        sessionID = session
    }

    private mutating func askAtStart(_ question: String?) {
        let asked = isStarting ? question : nil
        guard asked != startQuestion else { return }
        startQuestion = asked
        ask = asked.map { AgentAsk(verb: .answer, subject: $0) }
    }

    package mutating func takeRecord(hold: AgentHold, background standing: StandingBackground?) {
        self.hold = hold
        workFolders = AgentWorkFolders()
        if let standing { background.take(standing) }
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
        if event.subagentID == nil { followAnswer(event) }
        askAtStart(nil)
        // Idle between its session's start and its prompt, a workspace's agent would release the agent that
        // created the workspace for a moment, and that agent's wait for the report would end with nothing.
        if !event.startsSession || !startsWithPrompt {
            isStarting = false
            startsWithPrompt = false
        }
        applyStatus(of: event, ask: ask, limitResetsAt: limitResetsAt, now: now)
        workFolders.follow(event, in: background)
        // What a subagent runs is not the agent's; its question set its own detail.
        if event.subagentID != nil { return }
        applyOwn(event, now: now)
    }

    /// Takes the session, what the agent runs and how its turn ended from one of its own events.
    private mutating func applyOwn(_ event: AgentEvent, now: Date) {
        if sessionID == nil, !event.endsSession { sessionID = event.sessionID }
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
        case .turnFailed(let error, let details, let message, _, _):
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
            background.goOnUnder(own, asking: ask, since: event.receivedAt ?? now)
            guard own == .needsYou else { return }
        }
        setStatus(own, at: event, now: now)
        self.ask = own == .needsYou ? ask : nil
    }

    /// Takes what an event of the agent itself tells about its subagents and its turn.
    private mutating func noteBackground(inOwn event: AgentEvent) {
        switch event.kind {
        case .promptSubmitted(by: .user, _, _):
            // The user's prompt: a lost end of a subagent or a task's end must not keep the agent waiting;
            // the next list tells which still run. The agent's own prompt that wakes it with a background
            // task's result continues the work.
            background = background.forgettingWork()
        case .promptSubmitted:
            background.woke(withEndOf: event.tasksEndedByWake ?? [])
        case .sessionEnded:
            background = AgentBackground()
        case .helperLaunched(let launch):
            if let id = launch.subagent { background.take(launch.run, afterCallOf: id) }
        case .turnEnded(_, let work), .turnFailed(_, _, _, let work, _), .limitReached(_, let work):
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
            background.wentOn(id)
        }
        if case .needsUser(let activity, _) = event.kind {
            background.ask(id, over: status, asking: self.ask, since: hookStatusDate)
            statusDetail = activity
            setStatus(.needsYou, at: event, now: now)
            self.ask = ask
            return
        }
        if background.asking == id {
            // Answered, or the asker went on or stopped another way.
            let back = endSubagentAsk()
            setStatus(back, at: event, now: now)
        } else if let under = background.statusUnderAsk {
            background.statusUnderAsk = background.resting(under)
        } else if status.isWaiting, background.resting(status) != status {
            setStatus(background.resting(status), at: event, now: now)
        }
    }

    private mutating func endSubagentAsk() -> AgentStatus {
        let under = background.askUnder
        let back = background.resting(background.endAsk() ?? .working)
        ask = back == .needsYou ? under : nil
        return back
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
        workFolders = AgentWorkFolders()
        isStarting = false
        askAtStart(nil)
        hold.wakeOpen = false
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
        workFolders = AgentWorkFolders()
        statusDetail = nil
        ask = nil
        userAnswer = .none
        leaveSession()
    }

    private mutating func leaveSession() {
        if let sessionID { pastSession = sessionID }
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
        if reported == .idle {
            statusDetail = nil
            workFolders.interrupt(in: background)
        }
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
    /// True while the agent works, waits for an answer, for its background subagents or other tasks, or
    /// for the workspaces it created: merging or deleting its folder would cut that short.
    package var isBusy: Bool {
        switch self {
        case .working, .needsYou, .waiting: true
        default: false
        }
    }

    /// True while the agent's turn is over and its background subagents or other tasks, or the workspaces
    /// it created still work.
    package var isWaiting: Bool {
        if case .waiting = self { return true }
        return false
    }
}
