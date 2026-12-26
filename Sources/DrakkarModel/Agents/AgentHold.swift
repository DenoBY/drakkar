#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A usage limit of the user's subscription that an agent ran into.
package struct UsageLimit: Sendable, Hashable, Codable {
    /// When it starts over; `nil` when unknown.
    package var resetsAt: Date?

    package init(resetsAt: Date?) {
        self.resetsAt = resetsAt
    }

    /// The limit of an agent with `status`, `nil` unless it is at one.
    package init?(of status: AgentStatus) {
        guard case .limit(let resetsAt) = status else { return nil }
        self.resetsAt = resetsAt
    }

    /// The limit that lasts longer of this one and `other`: a limit with a time over one without.
    package func later(than other: UsageLimit?) -> UsageLimit {
        guard let other, let theirs = other.resetsAt else { return self }
        guard let ours = resetsAt else { return other }
        return ours >= theirs ? self : other
    }

    /// The limit that lasts longest of `limits`; `nil` for none.
    package static func latest(_ limits: [UsageLimit]) -> UsageLimit? {
        limits.reduce(nil) { $1.later(than: $0) }
    }

    /// The status of an agent at this limit.
    package var status: AgentStatus { .limit(resetsAt: resetsAt) }
}

/// How the turn of an agent ended, as ``AgentTurn/endTurn(now:)`` decides it.
package enum TurnOutcome: Sendable, Hashable {
    /// The agent is not done: it works or waits.
    case goesOn
    case done
    /// At the usage limit a workspace it created ran into.
    case limit
    /// In error: a workspace it created failed.
    case error
}

/// What one count of the workspaces an agent created found for it: those that hold it, and those that hold it no
/// more and ended in failure or at the usage limit, by their keys.
package struct ChildHolds: Sendable, Hashable, Codable {
    /// How many hold it.
    package var workspaces: Int
    /// The names of those that hold it, as Drakkar's tools give them.
    package var names: [String]
    /// The keys of those that hold it.
    package var holding: Set<String>
    /// The keys of those that hold it no more and ended in failure, an exit included.
    package var failed: Set<String>
    /// The usage limit of each that holds it no more because its agent is at one.
    package var limited: [String: UsageLimit]

    package init(
        workspaces: Int = 0,
        names: [String] = [],
        holding: Set<String> = [],
        failed: Set<String> = [],
        limited: [String: UsageLimit] = [:]
    ) {
        self.workspaces = workspaces
        self.names = names
        self.holding = holding
        self.failed = failed
        self.limited = limited
    }

    /// An agent no workspace it created holds.
    package static let none = ChildHolds()
}

/// What the workspaces an agent created hold of its turn, and the wake their reports bring it.
///
/// Workspaces hold only an agent their reports can wake (``wakesForReports``): one stopped mid-turn or relaunched
/// since its last end of turn gets them at the end of its next turn instead.
package struct AgentHold: Sendable, Hashable, Codable {
    /// How many of the workspaces the agent created are still being made ready or have a busy agent.
    package var workspaces = 0
    /// The names of the workspaces that hold the agent now, as Drakkar's tools give them.
    package var names: [String] = []
    /// The workspaces that held the agent since ``workspaces`` was last zero, by their keys: only their failure makes
    /// its release an error.
    package var heldInWait: Set<String> = []
    /// Set when a workspace that held the agent after its end of turn failed while the agent still waited for its
    /// own background work: the end of its turn is an error then.
    package var childFailedInTurn = false
    /// Set when a workspace that held the agent in this turn ran into the usage limit, the latest of them: the end
    /// of its turn is at that limit then, unless one failed.
    package var childLimitInTurn: UsageLimit?
    /// When the user last prompted the agent; `nil` before the first prompt.
    package var userPromptedAt: Date?
    /// True while the agent's end of turn waits for reports of the workspaces it created and messages of other agents.
    package var waitOpen = false
    /// True while the agent's end of turn waits for reports of the workspaces it created, or is about to after it:
    /// only then can their reports wake it, and only then, or while ``awaitedWake``, do they hold it.
    package var wakeOpen = false
    /// The answer that sent the agent's end of turn reports of its workspaces, while the agent is not woken with
    /// them yet: their release keeps it waiting meanwhile instead of done.
    package var awaitedWake: UUID?
    /// ``awaitedWake`` when it brings reports, not only messages: the turn it starts is no news of its own, as each
    /// workspace told the user of its end. A turn that only answers another agent's message is.
    package var awaitedReports: UUID?
    /// Set when the wake ``awaitedWake`` waited for did not come, until the release it held back or the agent's
    /// next event: it waits until then, and that release ends its turn.
    package var wakeLapsed = false

    package init() {}

    /// True when reports of the workspaces the agent created can wake it, or are on their way to.
    package var wakesForReports: Bool {
        wakeOpen || awaitedWake != nil || wakeLapsed
    }

    package var canWake: Bool { wakeOpen || awaitedWake != nil }

    package var wakesWithReports: Bool { awaitedWake != nil && awaitedReports == awaitedWake }
}

/// What a count of the workspaces an agent created changed of its turn (``AgentTurn/takeChildren(_:now:)``).
package enum ChildHoldsChange: Sendable, Hashable {
    /// Nothing that shows: at most the names of those that hold it.
    case none
    /// Workspaces hold it again after none did.
    case heldAgain
    /// Another number of workspaces holds it.
    case held
    /// No workspace holds it any more; `outcome` is how its turn ended then, `nil` when it did not end.
    case released(outcome: TurnOutcome?)
}

extension AgentTurnFact {
    /// True for a fact of what the workspaces the agent created hold of its turn (``AgentHold``).
    package var isOfHold: Bool {
        switch self {
        case .children, .reportWaitOpened, .reportWaitEnded, .reportWakeClosed, .reportsSent, .messagesSent,
            .reportWakeLapsed:
            true
        default: false
        }
    }
}

extension AgentTurn {
    /// ``ownStatus`` while the workspaces the agent created hold it: an agent whose turn is over waits for them.
    package var displayStatus: AgentStatus {
        ownStatus.holding(workspaces: hold.wakesForReports ? hold.workspaces : 0)
    }

    /// Ends the turn of the agent, done just now: in error instead when a workspace that held it in this turn
    /// failed, else at the usage limit when one ran into it and the limit is not over at `now`; the next prompt
    /// clears either as any other.
    ///
    /// - Returns: How the turn ended; ``TurnOutcome/goesOn`` when the agent is not done.
    @discardableResult
    package mutating func endTurn(now: Date) -> TurnOutcome {
        guard displayStatus == .done else { return .goesOn }
        let failed = hold.childFailedInTurn
        let limit = hold.childLimitInTurn
        hold.childFailedInTurn = false
        hold.childLimitInTurn = nil
        if failed {
            status = .error
            return .error
        }
        // A limit whose time passed in the turn is over: the agent goes on as done.
        guard let limit, limit.resetsAt.map({ $0 > now }) ?? true else { return .done }
        status = limit.status
        return .limit
    }

    /// Takes one count of the workspaces the agent created at `now`; one that holds it no more lets it go, done,
    /// in error when one that held it in this wait ended in failure, or at the usage limit one ran into.
    ///
    /// An agent whose reports are on their way to wake it waits for that wake instead, and keeps the failure for
    /// the end of the woken turn; one that still waits for its own background work, or still works, keeps the
    /// failure or the limit for the end of its turn.
    package mutating func takeChildren(_ children: ChildHolds, now: Date) -> ChildHoldsChange {
        if hold.names != children.names { hold.names = children.names }
        hold.heldInWait.formUnion(children.holding)
        guard hold.workspaces != children.workspaces else { return .none }
        guard children.workspaces == 0 else {
            let wasFree = hold.workspaces == 0
            hold.wakeLapsed = false
            hold.workspaces = children.workspaces
            return wasFree ? .heldAgain : .held
        }
        let childFailed = !hold.heldInWait.isDisjoint(with: children.failed)
        let childLimit = UsageLimit.latest(hold.heldInWait.compactMap { children.limited[$0] })
        // The account's limit stops the agent too, whether it waits for them or still works: the end of its turn
        // takes it, or the limit is over by then.
        if let childLimit { hold.childLimitInTurn = childLimit.later(than: hold.childLimitInTurn) }
        // Its last workspaces' reports are about to wake it: it waits until the wake turns it working, or until it
        // ends without one. A failure among them ends the woken turn in error.
        if hold.awaitedWake != nil {
            if childFailed { hold.childFailedInTurn = true }
            return .none
        }
        let before = displayStatus
        hold.wakeLapsed = false
        hold.workspaces = 0
        hold.heldInWait = []
        guard before.isWaiting else { return .released(outcome: nil) }
        if childFailed { hold.childFailedInTurn = true }
        guard displayStatus == .done else { return .released(outcome: nil) }
        return .released(outcome: endTurn(now: now))
    }

    /// Keeps what the reports of the workspaces the agent created know of its turn after its own `event` at `now`,
    /// whether or not the event moved the turn.
    package mutating func followHold(_ event: AgentEvent, now: Date) {
        if event.endsSession || event.isUserPrompt {
            // Another turn: what failed or ran into the usage limit in the last one is not its news.
            hold.childFailedInTurn = false
            hold.childLimitInTurn = nil
            if event.isUserPrompt { hold.userPromptedAt = now }
        }
        // Its turn goes on or another starts: the next end of turn waits again.
        if event.isPrompt {
            endReportWait()
            // Woken with the reports it was sent, or given another prompt.
            hold.awaitedWake = nil
        }
        guard exit == nil else { return }
        hold.wakeLapsed = false
        switch event.kind {
        // Its end of turn asks for the reports next, unless they are on their way already.
        case .turnEnded: hold.wakeOpen = hold.awaitedWake == nil
        // `/clear` ends the session but not the wait for the reports.
        case .promptSubmitted, .turnFailed, .limitReached, .sessionEnded: hold.wakeOpen = hold.waitOpen
        default: break
        }
    }

    /// The agent's end of turn waits for reports of the workspaces it created.
    package mutating func openReportWait() {
        hold.waitOpen = true
        hold.wakeOpen = true
    }

    /// The wait for reports of the agent's end of turn ended with nothing; its workspaces that still hold it then,
    /// as when the hook's time is up, keep it waiting until they let it go, and that release ends its turn.
    package mutating func endReportWait() {
        guard hold.waitOpen else { return }
        hold.waitOpen = false
        if hold.workspaces > 0 { hold.wakeLapsed = true }
        hold.wakeOpen = false
    }

    /// The agent's end of turn has nothing to wait for: no workspace it created is left, nor the agent that created its
    /// own.
    package mutating func closeReportWake() {
        hold.wakeOpen = false
    }

    /// The answer `id` sends the agent reports of its workspaces, or only messages of other agents: until the wake
    /// turns it working, its workspaces' release does not make it done.
    package mutating func sendReports(_ id: UUID, onlyMessages: Bool = false) {
        hold.waitOpen = false
        hold.awaitedWake = id
        hold.awaitedReports = onlyMessages ? nil : id
        // The answer ends the wait: the wake, or the next end of turn, opens another.
        hold.wakeOpen = false
    }

    /// Stops waiting for the wake the answer `id` sent, unless a later answer replaced it: the agent never got it,
    /// or did not wake within its grace.
    package mutating func lapseReportWake(_ id: UUID) {
        guard hold.awaitedWake == id else { return }
        hold.wakeLapsed = true
        hold.awaitedWake = nil
    }
}

extension AgentStatus {
    /// The status of an agent that reports this one while `count` workspaces it created still work: an agent whose
    /// turn is over waits for them.
    package func holding(workspaces count: Int) -> AgentStatus {
        guard count > 0 else { return self }
        switch self {
        case .done: return .waiting(agents: 0, workspaces: count)
        case .waiting(let agents, let tasks, _): return .waiting(agents: agents, tasks: tasks, workspaces: count)
        default: return self
        }
    }
}
