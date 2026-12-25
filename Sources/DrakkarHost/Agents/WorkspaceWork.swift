import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The work of the workspaces the agents of the host's machine created with `create_workspaces`: which of them hold
/// the agent that created them (``ChildHolds``), and the reports of their work to it.
///
/// A child holds the agent its marker names while it is being created, its setup runs or waits for "Run this setup?",
/// or an agent placed in it is busy, waiting for its own children included. The agent is the pane with the marker's
/// pane id, else the one on its session: after a relaunch the pane has a new id and the resumed session the old one.
/// Children the user made hold nobody.
///
/// A child that holds no more makes its report: done, waiting for its agent's background work, in error, at the usage
/// limit, interrupted, or its setup failed. Reports are kept until the agent gets them: its end of turn waits for them
/// (`/reports`), a session it starts again is told them, or a tool shows them.
struct WorkspaceWork {
    /// One workspace an agent created, as the host knows it.
    struct Child: Sendable, Hashable {
        /// The key of its folder under its project's root.
        var key: String
        /// Its folder, as a path to compare by.
        var folder: String
        /// Its name as Drakkar's tools give it.
        var name: String
        /// The pane id and the session of the agent that asked for it, from its marker or its creation.
        var pane: String?
        var session: String?
        /// True while it is created, its setup runs or waits for "Run this setup?".
        var isPreparing: Bool
        /// The end of its setup's output when its setup failed, `nil` otherwise.
        var setupFailure: String?
        /// The agent panes placed in it.
        var agents: [String]

        var setupFailed: Bool { setupFailure != nil }
    }

    /// What one count found: each agent's children by its pane id, an agent without children left out, and every
    /// child with whether it would hold its agent.
    struct Count {
        var agents: [String: ChildHolds] = [:]
        var children: [ChildState] = []
    }

    /// One child as just counted.
    struct ChildState {
        var child: Child
        /// True while it is made ready or an agent placed in it is busy: while it would hold its agent.
        var isBusy: Bool
        /// True when its setup failed or its agent ended in failure.
        var failed: Bool
    }

    /// The last report of a child, kept until its next one.
    struct Report {
        var report: WorkspaceReport
        /// The agent that asked for the child.
        var pane: String?
        var session: String?
        /// When its work ended or paused.
        var date: Date
        var delivery = Delivery.pending

        /// Whether the agent that created the workspace got the report.
        enum Delivery: Equatable {
            case pending
            /// On its way to the agent's end of turn in the answer `id`; pending again if it never goes out.
            case sending(id: UUID)
            /// Woken with it, told at the start of a session, or shown it by a tool.
            case delivered
        }
    }

    /// A child whose work goes on.
    struct BusyChild {
        /// Its folder, as a path to compare by: where to look whether it is still there when a count misses it.
        var folder: String
        /// Its name and the agent that asked for it, as the last count had them: for its report once it is gone.
        var name = ""
        var pane: String?
        var session: String?
        /// When its work began.
        var since: Date
        /// The end of its agent's last turn that was reported while its background work went on.
        var reported: Date?
        /// True once its agent worked in it, past its start: going idle without a turn then means the user
        /// interrupted it.
        var worked = false

        /// The end of a turn of `turns` not reported yet: the latest, `nil` when there is none.
        func newTurnEnd(of turns: [AgentTurn]) -> AgentTurnEnd? {
            let ends = turns.compactMap(\.lastTurnEnd).filter { end in
                end.date >= since && reported.map { end.date > $0 } ?? true
            }
            return ends.max { $0.date < $1.date }
        }
    }

    /// The children whose work goes on, by key.
    private(set) var busy: [String: BusyChild] = [:]
    /// The last report of each child, by key; one of a child gone since keeps a key of its own.
    private(set) var reports: [String: Report] = [:]

    /// The report of a child whose agent was stopped before it finished.
    static let stoppedNote = "Its agent was stopped before it finished."
    /// How many reports of workspaces gone since are kept for their agent, the latest.
    static let goneLimit = 256
    /// The start of the key of a report whose workspace is gone.
    private static let goneKeyPrefix = "gone:"

    // MARK: - Holds

    /// Counts the children of each agent of `turns`, the open agent panes of the machine by id.
    static func count(_ children: [Child], turns: [String: AgentTurn]) -> Count {
        var counter = Counter(children: children, turns: turns)
        var count = Count()
        for id in counter.byHolder.keys {
            let holding = counter.holding(id)
            count.agents[id] = ChildHolds(
                workspaces: holding.count,
                names: holding.map(\.name),
                holding: Set(holding.map(\.key)),
                failed: counter.failed(of: id),
                limited: counter.limited(of: id)
            )
        }
        for child in children {
            let isBusy = child.isPreparing || child.agents.contains { counter.isBusy($0) }
            let failed = child.setupFailed || child.agents.contains { counter.endedInFailure($0) }
            count.children.append(ChildState(child: child, isBusy: isBusy, failed: failed))
        }
        return count
    }

    /// The agent of `turns` that asked for a child: the pane with its pane id, else the one on its session.
    ///
    /// - Parameters:
    ///   - pane: The pane id the child's marker names.
    ///   - session: The session the child's marker names.
    ///   - turns: The open agent panes.
    ///   - starting: A pane starting on a session its turn may not show yet, with that session.
    /// - Returns: The agent's pane id, `nil` when no open pane is that agent.
    static func holder(
        pane: String?,
        session: String?,
        among turns: [String: AgentTurn],
        starting: (agentID: String, session: String)? = nil
    ) -> String? {
        if let pane, turns[pane] != nil { return pane }
        guard let session else { return nil }
        if let starting, starting.session == session { return starting.agentID }
        // Two panes on one session, such as a resume of a session another pane still runs: the engine knows no order
        // of tabs, so the lowest id decides, the same each count.
        return turns.filter { $0.value.sessionID == session }.keys.min()
    }

    /// Counts what holds each agent, as ``count(_:turns:)`` does for one count.
    private struct Counter {
        let turns: [String: AgentTurn]
        /// The children of each agent, by its pane id.
        var byHolder: [String: [Child]] = [:]
        /// The children that hold each agent, as counted so far.
        var counted: [String: [Child]] = [:]
        /// Agents being counted: a child that names its own ancestor does not hold it twice over.
        var counting: Set<String> = []

        init(children: [Child], turns: [String: AgentTurn]) {
            self.turns = turns
            for child in children {
                guard let holder = WorkspaceWork.holder(pane: child.pane, session: child.session, among: turns)
                else { continue }
                byHolder[holder, default: []].append(child)
            }
        }

        mutating func holding(_ id: String) -> [Child] {
            if let known = counted[id] { return known }
            guard counting.insert(id).inserted else { return [] }
            defer { counting.remove(id) }
            var holding: [Child] = []
            for child in byHolder[id] ?? [] where child.isPreparing || child.agents.contains(where: { isBusy($0) }) {
                holding.append(child)
            }
            counted[id] = holding
            return holding
        }

        /// The children of agent `id` that hold it no more and ended in failure.
        mutating func failed(of id: String) -> Set<String> {
            let holding = Set(holding(id).map(\.key))
            var failed: Set<String> = []
            for child in byHolder[id] ?? [] where !holding.contains(child.key) {
                if child.setupFailed || child.agents.contains(where: { endedInFailure($0) }) {
                    failed.insert(child.key)
                }
            }
            return failed
        }

        /// The children of agent `id` that hold it no more because their agent is at the usage limit, with it.
        mutating func limited(of id: String) -> [String: UsageLimit] {
            let holding = Set(holding(id).map(\.key))
            var limited: [String: UsageLimit] = [:]
            for child in byHolder[id] ?? [] where !holding.contains(child.key) {
                let limits = child.agents.compactMap { turns[$0].flatMap { UsageLimit(of: $0.ownStatus) } }
                if let latest = UsageLimit.latest(limits) { limited[child.key] = latest }
            }
            return limited
        }

        /// True when the agent `id` is busy, its own children holding it counted.
        mutating func isBusy(_ id: String) -> Bool {
            guard let turn = turns[id] else { return false }
            let own = turn.ownStatus
            if own == .idle, turn.idleSettle != nil { return true }
            guard own == .done else { return own.isBusy }
            // Its last workspace let it go just now: the reports wake it, or the count releases it first.
            guard turn.hold.wakesForReports else { return false }
            return !holding(id).isEmpty || turn.hold.workspaces > 0 || turn.hold.awaitedWake != nil
        }

        /// True when the agent `id` ended in error, or is done and about to be: the release by a failed child that
        /// this count brings is taken after it.
        mutating func endedInFailure(_ id: String) -> Bool {
            guard let turn = turns[id] else { return false }
            let own = turn.ownStatus
            if own == .error { return true }
            guard own == .done, holding(id).isEmpty, !turn.hold.heldInWait.isEmpty, counting.insert(id).inserted
            else { return false }
            defer { counting.remove(id) }
            return !turn.hold.heldInWait.isDisjoint(with: failed(of: id))
        }
    }

    // MARK: - Reports

    /// Makes the report of each child whose work just ended at `now`.
    ///
    /// Its work ended when it held its agent, or would if that agent's pane were open, and holds no more. A child
    /// whose agent ended its turn but waits for its background work reports that turn and still holds: only its
    /// first such pause in one work wakes the agent.
    ///
    /// A child whose work goes on that `count` misses is let go of, with its work, only when it is gone: one read of
    /// its project's list that missed it must not lose its report.
    ///
    /// - Parameters:
    ///   - count: The count just made.
    ///   - turns: The agents' turns by pane id.
    ///   - now: When the count was made.
    ///   - stillThere: The keys of the children among ``missed(by:)`` whose folders still hold them.
    ///   - deleted: The keys of the children among ``missed(by:)`` whose folders are gone: each reports it was deleted.
    /// - Returns: The keys of the children whose agent just ended its work in failure, an exit included.
    mutating func takeReports(
        of count: Count,
        turns: [String: AgentTurn],
        now: Date,
        stillThere: Set<String> = [],
        deleted: Set<String> = []
    ) -> Set<String> {
        var present = stillThere
        var failed: Set<String> = []
        for state in count.children {
            let child = state.child
            let agents = child.agents.map { turns[$0] ?? AgentTurn() }
            present.insert(child.key)
            // Its marker follows its agent's session, as `/clear` or a relaunch moves it, and the user may rename it: so
            // does its report.
            reports[child.key]?.pane = child.pane
            reports[child.key]?.session = child.session
            reports[child.key]?.report.workspace = child.name
            if state.isBusy {
                var busy = busy[child.key] ?? BusyChild(folder: child.folder, since: now)
                (busy.name, busy.pane, busy.session) = (child.name, child.pane, child.session)
                if agents.contains(where: { !$0.isStarting && $0.ownStatus.isBusy }) { busy.worked = true }
                let paused = busy.reported != nil
                if let report = Self.interimReport(of: child, agents: agents, busy: &busy) {
                    var entry = Report(report: report, pane: child.pane, session: child.session, date: now)
                    // One pause of this work wakes its agent: the next ones only update its text.
                    if paused, let delivery = reports[child.key]?.delivery { entry.delivery = delivery }
                    reports[child.key] = entry
                }
                self.busy[child.key] = busy
                continue
            }
            guard let busy = busy.removeValue(forKey: child.key) else { continue }
            guard let report = Self.report(of: state, agents: agents, busy: busy) else {
                // Its agent went idle without a turn: its end of turn may still come, after the registry said idle.
                if !agents.isEmpty { self.busy[child.key] = busy }
                continue
            }
            reports[child.key] = Report(report: report, pane: child.pane, session: child.session, date: now)
            if report.outcome == .error, !agents.isEmpty { failed.insert(child.key) }
        }
        for (key, gone) in busy where deleted.contains(key) && !present.contains(key) {
            let report = WorkspaceReport(workspace: gone.name, outcome: .deleted, text: nil)
            reports[key] = Report(report: report, pane: gone.pane, session: gone.session, date: now)
        }
        busy = busy.filter { present.contains($0.key) }
        keepReports(present: present)
        return failed
    }

    /// The children whose work goes on that `count` misses, their folders by key: each is gone, or a read of its
    /// project's list missed it.
    func missed(by count: Count) -> [String: String] {
        let counted = Set(count.children.map(\.child.key))
        return busy.filter { !counted.contains($0.key) }.mapValues(\.folder)
    }

    /// Keeps the reports of the children in `present`, and those not given yet of children gone since, under a key of
    /// their own, which a new workspace in the same folder does not take.
    private mutating func keepReports(present: Set<String>) {
        var kept: [String: Report] = [:]
        var gone: [(key: String, entry: Report)] = []
        for (key, entry) in reports {
            if present.contains(key) {
                kept[key] = entry
            } else if entry.delivery != .delivered {
                gone.append((key.hasPrefix(Self.goneKeyPrefix) ? key : Self.goneKeyPrefix + UUID().uuidString, entry))
            }
        }
        // An agent that never comes back must not grow them for ever on a machine that runs for months.
        for (key, entry) in gone.sorted(by: { $0.entry.date > $1.entry.date }).prefix(Self.goneLimit) {
            kept[key] = entry
        }
        reports = kept
    }

    /// The report of `child`, still busy, whose agent ended a turn not reported yet and waits for its background
    /// work, which then counts as reported; `nil` otherwise.
    private static func interimReport(of child: Child, agents: [AgentTurn], busy: inout BusyChild) -> WorkspaceReport? {
        let statuses = agents.map(\.ownStatus)
        // Waiting for nothing listed, its agent is woken within a moment: no pause to report.
        guard !child.isPreparing, statuses.contains(where: { $0.isWaiting && $0 != .waiting(agents: 0) }),
            statuses.allSatisfy({ $0.isWaiting || !$0.isBusy }), let end = busy.newTurnEnd(of: agents)
        else { return nil }
        busy.reported = end.date
        return WorkspaceReport(workspace: child.name, outcome: .waiting, text: end.message)
    }

    /// The report of a child whose work `busy` just ended; `nil` when its agent went idle without ending a turn or
    /// working, such as a restored one.
    private static func report(of state: ChildState, agents: [AgentTurn], busy: BusyChild) -> WorkspaceReport? {
        let child = state.child
        if let failure = child.setupFailure {
            return WorkspaceReport(workspace: child.name, outcome: .setupFailed, text: failure)
        }
        // Delete retires the agents of the workspace: their exit is no failure of its work.
        if !agents.isEmpty, agents.allSatisfy(\.isRetired) {
            return WorkspaceReport(workspace: child.name, outcome: .deleted, text: nil)
        }
        // Its tabs were closed with their agent stopped.
        guard !agents.isEmpty else {
            return WorkspaceReport(workspace: child.name, outcome: .error, text: stoppedNote)
        }
        // The end of this work only, not reported yet: an agent that quit without ending its turn has an older one.
        let end = busy.newTurnEnd(of: agents)
        // An exit during the work ends it unfinished, though code 0 shows an idle dot.
        let failed = state.failed || agents.contains { $0.ownStatus.isFailure || $0.exit != nil }
        // Esc: idle mid-work with no turn's end. Continued, it holds its agent again and reports anew.
        if end == nil, !failed, busy.worked, agents.allSatisfy({ $0.ownStatus == .idle }) {
            return WorkspaceReport(workspace: child.name, outcome: .interrupted, text: nil)
        }
        // A paused child promised another report: its work ended without a turn, such as when its shell serves.
        guard end != nil || failed || busy.reported != nil else { return nil }
        let text = [end?.message, end?.failure.map { "Error: \($0)" }].compactMap(\.self).joined(separator: "\n\n")
        // The usage limit is no failure: continued once it starts over, the work goes on.
        if !failed, let limit = UsageLimit.latest(agents.compactMap { UsageLimit(of: $0.ownStatus) }) {
            return WorkspaceReport(workspace: child.name, outcome: .limit, text: text, resetsAt: limit.resetsAt)
        }
        return WorkspaceReport(workspace: child.name, outcome: failed ? .error : .done, text: text)
    }

    /// The keys of the reports still pending for the agent `agentID`, oldest first.
    ///
    /// - Parameters:
    ///   - agentID: The agent.
    ///   - turns: The open agent panes.
    ///   - session: The session `agentID` starts on, which its turn may not show yet.
    ///   - waking: True for the reports that wake the agent at its end of turn: a usage limit's waits for the user's
    ///     next prompt to it, as the woken agent would run into the same limit of the account.
    /// - Returns: The keys, oldest first.
    func pending(
        for agentID: String,
        among turns: [String: AgentTurn],
        startingOn session: String? = nil,
        waking: Bool = false
    ) -> [String] {
        let starting = session.map { (agentID: agentID, session: $0) }
        let promptedAt = turns[agentID]?.hold.userPromptedAt
        return reports.filter { _, entry in
            entry.delivery == .pending
                && (!waking || entry.report.outcome != .limit || promptedAt.map { $0 > entry.date } == true)
                && Self.holder(pane: entry.pane, session: entry.session, among: turns, starting: starting) == agentID
        }
        .sorted { $0.value.date < $1.value.date }.map(\.key)
    }

    /// Marks the reports `keys` given, or on their way in the answer `id`.
    mutating func mark(_ keys: [String], _ delivery: Report.Delivery) {
        for key in keys { reports[key]?.delivery = delivery }
    }

    /// Settles the answer `id`: its reports are given once it went out, and pending again when it did not.
    mutating func settle(_ id: UUID, sent: Bool) {
        for (key, entry) in reports where entry.delivery == .sending(id: id) {
            reports[key]?.delivery = sent ? .delivered : .pending
        }
    }

    /// The text of the reports `keys` for the agent at `now`, `nil` for none.
    func message(_ keys: [String], replyTo addresses: [String: AgentSessionAddress] = [:], now: Date) -> String? {
        let told = keys.compactMap { key in reports[key].map { (report: $0.report, replyTo: addresses[key]) } }
        return WorkspaceReport.message(told, now: now)
    }
}
