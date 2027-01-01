import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The turn of each agent pane of the host's machine (``AgentTurn``), from its events and the facts about it.
///
/// A pane's turn takes only the events of its own session, as the window's does: another session that carries the
/// pane's id, such as a background copy its agent forked, moves nothing. Events after the agent's exit are dropped.
struct AgentTurns {
    /// What the host keeps of one pane's agent.
    struct Entry {
        var turn = AgentTurn()
        var kind: AgentKind
        /// What its status line last reported, for when its usage limit starts over.
        var usage: AgentUsage?
        /// How many times its program started: a wait for the prompt of an earlier start is over.
        var launches = 0
        var hasToldSinceLaunch = false
        /// The process of its session, once its registry lists it, for the check of its shells.
        var processID: Int32?
        fileprivate(set) var statusSince: Date?

        /// True for the pane of an agent a client launched, and for a shell pane while the agent the user typed in it
        /// is there, as the window counts them: a shell pane before its agent's first event or after it left holds
        /// nobody and is no agent of its workspace.
        var isAgentPane: Bool { launches > 0 || turn.sessionID != nil }
    }

    private(set) var entries: [String: Entry] = [:]
    private(set) var limits = AccountLimits()

    /// How many panes it keeps: a client that dies without forgetting its panes would otherwise grow it for ever.
    static let limit = 1024

    subscript(agentID: String) -> Entry? { entries[agentID] }

    func kind(of agentID: String) -> AgentKind { Self.kind(told: entries[agentID]?.kind) }

    /// The one place the host takes an agent nothing told it: that of a pane or a call that names none.
    private static func kind(told kind: AgentKind?) -> AgentKind { kind ?? .impliedAgent }
    // swiftlint:disable:previous default_agent_fallback - nothing told the host the agent of the pane or the call

    static func changeAuthor(seenInPane kind: AgentKind?) -> AgentKind { self.kind(told: kind) }

    /// Applies `event` to the turn of its pane's agent at `now`.
    ///
    /// - Returns: The turn before and after; `nil` for an event of no pane, of another session or after the exit.
    mutating func read(_ event: AgentEvent, now: Date) -> (before: AgentTurn, after: AgentTurn)? {
        guard let agentID = event.paneID else { return nil }
        var entry = entries[agentID] ?? Entry(kind: event.agent)
        let before = entry.turn
        guard before.owns(event) else { return nil }
        guard before.exit == nil else {
            // The window keeps what the reports know of the turn after the exit too: both turns stay one.
            guard event.subagentID == nil, entries[agentID] != nil else { return nil }
            entry.turn.followHold(event, now: now)
            keep(agentID, entry, at: now)
            return nil
        }
        let reset = limits.limitReset(of: event.agent, reporting: entry.usage, at: now)
        entry.turn.apply(event, ask: nil, limitResetsAt: reset, now: now)
        if event.subagentID == nil { entry.turn.followHold(event, now: now) }
        entry.kind = event.agent
        entry.hasToldSinceLaunch = true
        keep(agentID, entry, at: now)
        return (before, entry.turn)
    }

    /// Applies `fact` to the turn of the pane `agentID` at `now`; a launch, of `kind` when known, starts a turn the
    /// host did not know.
    ///
    /// - Returns: The turn before and after, and what a count of the workspaces the agent created changed of its hold
    ///   (``AgentTurn/taking(_:now:)``); `nil` when the fact changed nothing.
    mutating func take(_ fact: AgentTurnFact, of agentID: String, kind: AgentKind? = nil, now: Date)
        -> (before: AgentTurn, after: AgentTurn, hold: ChildHoldsChange)?  // swiftlint:disable:this large_tuple
    {
        let isLaunch = if case .launched = fact { true } else { false }
        guard var entry = entries[agentID] ?? (isLaunch ? Entry(kind: Self.kind(told: kind)) : nil) else { return nil }
        if let kind { entry.kind = kind }
        let before = entry.turn
        let taken = entry.turn.taking(fact, now: now)
        guard taken.changed else { return nil }
        switch fact {
        case .launched:
            entry.launches += 1
            entry.hasToldSinceLaunch = false
            entry.usage = nil
            entry.processID = nil
        case .exited, .shellLeft:
            entry.usage = nil
            entry.processID = nil
        default:
            break
        }
        keep(agentID, entry, at: now)
        return (before, entry.turn, taken.hold)
    }

    /// Ends the turn of the pane `agentID` at `now` when it is done just now (``AgentTurn/endTurn(now:)``): in error
    /// when a workspace that held it in this turn failed, at the usage limit one ran into; the window ends its own the
    /// same after the same event or fact.
    ///
    /// - Returns: The turn after and how it ended, `nil` for a pane it knows no turn of.
    mutating func endTurn(of agentID: String, now: Date) -> (turn: AgentTurn, outcome: TurnOutcome)? {
        guard var entry = entries[agentID] else { return nil }
        let outcome = entry.turn.endTurn(now: now)
        keep(agentID, entry, at: now)
        return (entry.turn, outcome)
    }

    /// Changes what the host keeps of the turn of the pane `agentID` that no subscriber follows, such as the checks
    /// of its shells.
    mutating func update<Result>(_ agentID: String, _ change: (inout Entry) -> Result) -> Result? {
        guard var entry = entries[agentID] else { return nil }
        let result = change(&entry)
        entries[agentID] = entry
        return result
    }

    /// Takes what a status line of `agent` reported at `now` for the pane `agentID`, `nil` for one outside a pane.
    mutating func noteUsage(_ usage: AgentUsage, by agent: AgentKind, of agentID: String?, now: Date) {
        limits.note(usage, by: agent, now: now)
        guard let agentID, entries[agentID]?.turn.exit == nil else { return }
        entries[agentID]?.usage = usage
    }

    /// Forgets the pane `agentID`, which closed.
    mutating func forget(_ agentID: String) {
        entries[agentID] = nil
    }

    private mutating func keep(_ agentID: String, _ entry: Entry, at now: Date) {
        var entry = entry
        if entries[agentID]?.turn.displayStatus != entry.turn.displayStatus { entry.statusSince = now }
        if entries[agentID] == nil, entries.count >= Self.limit, let any = entries.keys.first {
            entries[any] = nil
        }
        entries[agentID] = entry
    }
}
