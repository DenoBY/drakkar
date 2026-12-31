import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

extension EngineTurns {
    /// Reads a parsed hook or status line, as of `receivedAt`, when it came, and tells the subscribers of `agents` what
    /// it changed.
    func read(
        _ input: HostAgents.Input,
        of request: HookRequest,
        receivedAt: Date,
        on engine: isolated some TurnsEngine
    ) -> HookReceipt {
        let reading = agents.read(input, agentID: request.agentID, at: receivedAt)
        if let log = reading.log { engine.log.info(log.message, detail: log.detail) }
        for notice in reading.notices { tell(notice, source: request.route.rawValue, on: engine) }
        let events = reading.notices.compactMap { notice -> AgentEvent? in
            if case .event(let event) = notice { event } else { nil }
        }
        if let event = events.first { followLiveSource(ofPaneThatTold: event, on: engine) }
        return HookReceipt(answer: reading.answer, events: events, reply: reading.reply)
    }

    func takeLive(_ notice: AgentNotice, on engine: isolated some TurnsEngine) {
        if case .turn(let agentID, let fact, _) = notice {
            take(fact, of: agentID, origin: nil, on: engine)
            return
        }
        for changed in agents.take(notice, at: timings.now()) { tell(changed, source: "live", on: engine) }
    }

    private func tell(_ notice: AgentNotice, source: String, on engine: isolated some TurnsEngine) {
        var before: AgentStatus?
        switch notice {
        case .event(let event):
            engine.followWork(of: event)
            before = followTurn(of: event, on: engine)
            if let agentID = event.paneID { engine.followQuestion(ofTurnOf: agentID) }
        case .usage(let agentID, let agent, let usage):
            note(usage, by: agent, of: agentID, on: engine)
        case .turn, .caution, .flowRefusals, .titled, .gone:
            break
        }
        engine.publish(.agentNotice(notice, source: source), key: Self.key(of: notice))
        // After the event: a client's pane has taken it when its notice comes.
        let pane = Self.key(of: notice)
        if case .event(let event) = notice {
            engine.notify(of: event, from: before)
            if event.mayHaveTitled { readTitle(of: pane, on: engine) }
        }
        // The last words of a closed pane's agent, or those of a copy it forked, bring the pane back no more.
        if places.isClosed(pane) { engine.agentGone(pane) }
    }

    private func note(
        _ usage: AgentUsage,
        by agent: AgentKind,
        of agentID: String?,
        on engine: isolated some TurnsEngine
    ) {
        let before = kept.limits
        kept.noteUsage(usage, by: agent, of: agentID, now: timings.now())
        if kept.limits != before { engine.publish(.limits(accountLimits), key: "") }
    }

    var accountLimits: [AgentLimits] {
        kept.limits.agents.map { agent in
            AgentLimits(agent: agent, fiveHour: kept.limits[agent]?.fiveHour, week: kept.limits[agent]?.week)
        }
    }

    /// The key of an `agents` event: the agent's pane, else its session.
    private static func key(of notice: AgentNotice) -> String {
        switch notice {
        case .event(let event): event.paneID ?? event.sessionID
        case .usage(let agentID, _, let usage): agentID ?? usage.sessionID ?? ""
        case .turn(let agentID, _, _), .caution(let agentID, _), .flowRefusals(let agentID, _),
            .titled(let agentID, _, _), .gone(let agentID):
            agentID
        }
    }

    func takePlayed(_ notice: AgentNotice, on engine: isolated some TurnsEngine) {
        switch notice {
        case .event(let event):
            engine.followWork(of: event)
            let before = followTurn(of: event, on: engine)
            if let agentID = event.paneID { engine.followQuestion(ofTurnOf: agentID) }
            // The client has the event, not its notice.
            engine.notify(of: event, from: before)
        case .usage(let agentID, let agent, let usage):
            note(usage, by: agent, of: agentID, on: engine)
        case .turn, .caution, .flowRefusals, .titled, .gone: break
        }
    }

    /// Forgets what the hooks told of the session `session`, whose process is gone without telling, such as one of
    /// a pane that closed: it no longer keeps the machine awake either.
    func forgetSession(_ session: String, on engine: isolated some TurnsEngine) {
        let gone = agents.records.values.filter { $0.sessionID == session }.map(\.key)
        agents.forget(session: session)
        for key in Set(gone + [session]) { engine.agentGone(key) }
    }

    /// The last of each agent, the `agents` topic's snapshot: each with the workspace its pane was placed in.
    func snapshot(terminals: [String: TerminalSessionID]) -> JSONValue {
        (try? JSONValue(encoding: placedRecords(terminals: terminals))) ?? .array([])
    }

    /// The agents in panes, each in the session its turn goes by: a copy it forked tells of itself under the same pane.
    var agentsInPanes: [AgentRecord] {
        let records = Dictionary(placedRecords(terminals: [:]).map { ($0.key, $0) }) { first, _ in first }
        return kept.entries.compactMap { agentID, entry in
            guard places.isPlaced(agentID), let session = entry.turn.sessionID else { return nil }
            if let record = records[agentID], record.sessionID == session { return record }
            return placed(untoldRecord(of: agentID, entry, in: session), terminals: [:])
        }
    }

    private func untoldRecord(of agentID: String, _ entry: AgentTurns.Entry, in session: String) -> AgentRecord {
        AgentRecord(
            agentID: agentID,
            agent: entry.kind,
            sessionID: session,
            status: nil,
            usage: entry.usage,
            at: entry.statusSince ?? timings.now()
        )
    }

    private var recordsWithThoseThatAskToStart: [AgentRecord] {
        let asking = kept.entries.compactMap { agentID, entry -> AgentRecord? in
            guard entry.turn.startQuestion != nil, places.isPlaced(agentID), let session = entry.turn.sessionID,
                agents.records[agentID]?.sessionID != session
            else { return nil }
            return untoldRecord(of: agentID, entry, in: session)
        }
        guard !asking.isEmpty else { return agents.snapshot }
        let replaced = Set(asking.map(\.key))
        return agents.snapshot.filter { !replaced.contains($0.key) } + asking
    }

    private func placedRecords(terminals: [String: TerminalSessionID]) -> [AgentRecord] {
        recordsWithThoseThatAskToStart.map { placed($0, terminals: terminals) }
    }

    private func placed(_ record: AgentRecord, terminals: [String: TerminalSessionID]) -> AgentRecord {
        var placed = record
        placed.inboxItem = record.agentID.flatMap(places.inboxItem(of:))
        placed.workspace = record.agentID.flatMap(places.workspace(of:))
        placed.terminal = record.agentID.flatMap { terminals[$0] }
        // The turn the engine follows knows what the last event does not: a wake that lapsed, a deadline.
        if let entry = record.agentID.flatMap({ kept[$0] }), entry.turn.sessionID == record.sessionID {
            placed.status = entry.turn.status
            placed.hold = entry.turn.hold
            placed.statusSince = entry.statusSince
            placed.isStarting = entry.turn.isStarting
            placed.startQuestion = entry.turn.startQuestion
            placed.lastLine = entry.turn.lastLine
            placed.background = entry.turn.background.standing
        }
        return placed
    }
}
