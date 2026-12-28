import DrakkarLocalFiles
import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

protocol IdleEndsEngine: AreaEngine {
    var idleEnds: EngineIdleEnds { get }

    func turnEntry(of agentID: String) -> AgentTurns.Entry?
    func turnNow() -> Date
    func mayBeIdle(session: String?, of kind: AgentKind) -> Bool
    func followAgentsLeft(_ agentIDs: [String])
    func isConnected(_ origin: String) -> Bool

    func publish(_ body: HostEventBody, key: String)
    func agentGone(_ key: String)
    nonisolated func queueIdleEnd(of agentID: String)
    nonisolated var terminals: any HostTerminals { get }
}

/// Ends an agent ``AgentTurnTimings/idleLimit`` after its turn ended or its pane left every client's sight, the later.
///
/// A host that runs the terminals ends it itself; elsewhere the window does, told by the fact. It lives on its engine's
/// actor: what reads or changes it takes that engine.
final class EngineIdleEnds {
    private struct Agent {
        var record: IdleEndRecord
        var restsSince: Date?
        var leftSightAt: Date?
    }

    private var followed: [String: Agent] = [:]
    private var ended: Set<String> = []
    private var watched: Set<String> = []
    private(set) var views = AgentViews()
    private let timings: AgentTurnTimings
    private let endsItself: Bool
    private let records: (any IdleEndRecords)?

    init(timings: AgentTurnTimings, role: HostEngine.Role, records: any IdleEndRecords) {
        self.timings = timings
        endsItself = role.endsIdleAgents
        self.records = role.endsIdleAgents ? records : nil
    }

    func hasEnded(_ agentID: String) -> Bool { ended.contains(agentID) }

    // MARK: - What it goes by

    func take(_ told: ToldTurnFact, on engine: isolated some IdleEndsEngine) {
        let agentID = told.told.agentID
        switch told.told.fact {
        case .launched(_, let session):
            followed[agentID] = nil
            ended.remove(agentID)
            guard told.endsWhenIdle else { return }
            let kind = told.agent ?? engine.turnEntry(of: agentID)?.kind
            guard let kind else { return }
            keep(Agent(record: IdleEndRecord(agent: kind, session: session)), of: agentID)
            turnChanged(of: agentID, on: engine)
        case .launchFailed, .programMissing, .exited, .retired:
            followed[agentID] = nil
        default:
            break
        }
    }

    func runs(in terminal: TerminalSessionID, agentID: String) {
        guard var agent = followed[agentID] else { return }
        agent.record.terminal = terminal
        keep(agent, of: agentID)
    }

    func take(_ event: AgentEvent, of agentID: String, on engine: isolated some IdleEndsEngine) {
        if event.isUserPrompt { views.promptSent(agentID) }
        if case .sessionEnded(let reason) = event.kind, !reason.agentGoesOn { followed[agentID] = nil }
    }

    func turnChanged(of agentID: String, on engine: isolated some IdleEndsEngine) {
        guard var agent = followed[agentID], let turn = engine.turnEntry(of: agentID)?.turn else { return }
        if !turn.isAtRest {
            agent.restsSince = nil
        } else if agent.restsSince == nil {
            agent.restsSince = engine.turnNow()
        }
        agent.record.session = turn.sessionID
        keep(agent, of: agentID)
        watch(agentID, on: engine)
    }

    func take(_ view: AgentViewParams, from origin: String, on engine: isolated some IdleEndsEngine) {
        // Queued behind the agents' hooks, it may come after the end of its connection, which nothing would follow.
        guard engine.isConnected(origin) else { return }
        let wasInSight = views.isInSight(view.agentID)
        views.take(view, from: origin)
        viewChanged(of: view.agentID, wasInSight: wasInSight, on: engine)
    }

    func textTyped(_ agentID: String, on engine: isolated some IdleEndsEngine) {
        views.textTyped(agentID)
        viewChanged(of: agentID, wasInSight: views.isInSight(agentID), on: engine)
    }

    func clientGone(_ origin: String, on engine: isolated some IdleEndsEngine) {
        for agentID in views.clientGone(origin) { viewChanged(of: agentID, wasInSight: true, on: engine) }
    }

    private func viewChanged(of agentID: String, wasInSight: Bool, on engine: isolated some IdleEndsEngine) {
        guard var agent = followed[agentID] else { return }
        if wasInSight, !views.isInSight(agentID) { agent.leftSightAt = engine.turnNow() }
        keep(agent, of: agentID)
        watch(agentID, on: engine)
    }

    func forget(_ agentID: String) {
        followed[agentID] = nil
        ended.remove(agentID)
        views.forget(agentID)
    }

    // MARK: - The end

    private func deadline(of agentID: String) -> Date? {
        guard let agent = followed[agentID], let rests = agent.restsSince, !views.isInSight(agentID),
            !views.hasUnsentText(agentID)
        else { return nil }
        return max(rests, agent.leftSightAt ?? rests).addingTimeInterval(timings.idleLimit().timeInterval)
    }

    private func watch(_ agentID: String, on engine: isolated some IdleEndsEngine) {
        guard deadline(of: agentID) != nil, watched.insert(agentID).inserted else { return }
        engine.background.follow { [weak engine] in
            while let wait = await engine?.isolated({ $0.idleEnds.check(agentID, on: $0) }) {
                guard (try? await Task.sleep(for: wait)) != nil else { break }
            }
        }
    }

    private func check(_ agentID: String, on engine: isolated some IdleEndsEngine) -> Duration? {
        guard let deadline = deadline(of: agentID) else {
            watched.remove(agentID)
            return nil
        }
        let left = deadline.timeIntervalSince(engine.turnNow())
        if left > 0 { return min(.seconds(left), timings.checkInterval) }
        watched.remove(agentID)
        engine.queueIdleEnd(of: agentID)
        return nil
    }

    /// Ends an agent at rest without its wait; one in a client's sight waits from when it leaves it.
    func endNow(_ agentID: String, on engine: isolated some IdleEndsEngine) {
        guard var agent = followed[agentID], agent.restsSince != nil else { return }
        agent.restsSince = .distantPast
        agent.leftSightAt = nil
        followed[agentID] = agent
        engine.queueIdleEnd(of: agentID)
    }

    func endIfOverdue(_ agentID: String, on engine: isolated some IdleEndsEngine) {
        guard var agent = followed[agentID] else { return }
        let now = engine.turnNow()
        guard let deadline = deadline(of: agentID), deadline <= now else {
            watch(agentID, on: engine)
            return
        }
        let isKnown = engine.turnEntry(of: agentID) != nil
        let mayEnd = isKnown || engine.mayBeIdle(session: agent.record.session, of: agent.record.agent)
        guard endsItself, mayEnd, let terminal = agent.record.terminal else {
            // The window may find a reason to keep it: it is asked again after as long, and so is the registry.
            agent.restsSince = now
            followed[agentID] = agent
            watch(agentID, on: engine)
            if !endsItself { tell(.idleLapsed(isEnded: false), of: agentID, on: engine) }
            return
        }
        agent.record.isEnded = true
        records?.keep(agent.record, ofAgent: agentID)
        // Told before the terminal closes: a client that hears of the terminal first asks (`agent.idleEnd`).
        tell(.idleLapsed(isEnded: true), of: agentID, on: engine)
        engine.agentGone(agentID)
        ended.insert(agentID)
        let (terminals, log) = (engine.terminals, engine.log)
        engine.background.run {
            do throws(HostError) {
                try await terminals.close(terminal)
            } catch .notFound {
                // Its program ended by itself.
            } catch {
                log.error("An idle agent's terminal did not close", error: error)
            }
        }
    }

    private func tell(_ fact: AgentTurnFact, of agentID: String, on engine: isolated some IdleEndsEngine) {
        let notice = AgentNotice.turn(agentID: agentID, fact, origin: nil)
        engine.publish(.agentNotice(notice, source: RPCMethod.agentTurn.name), key: agentID)
    }

    // MARK: - Across runs of the host

    func restore(on engine: isolated some IdleEndsEngine) async {
        guard let left = records?.records(), !left.isEmpty else { return }
        let running = Set(await engine.terminals.list().map(\.sessionId))
        var restored: [String] = []
        // Re-check after await: a client may have started an agent in the same pane meanwhile.
        for (agentID, record) in left where followed[agentID] == nil {
            if record.isEnded { ended.insert(agentID) }
            guard !record.isEnded, let terminal = record.terminal, running.contains(terminal) else { continue }
            followed[agentID] = Agent(record: record, restsSince: record.isFree ? engine.turnNow() : nil)
            restored.append(agentID)
        }
        engine.followAgentsLeft(restored)
        for agentID in restored {
            turnChanged(of: agentID, on: engine)
            watch(agentID, on: engine)
        }
    }

    var kept: Set<String> { Set(followed.keys) }

    private func keep(_ agent: Agent, of agentID: String) {
        var agent = agent
        agent.record.isFree = agent.restsSince != nil && !views.hasUnsentText(agentID)
        if followed[agentID]?.record != agent.record { records?.keep(agent.record, ofAgent: agentID) }
        followed[agentID] = agent
    }
}

struct IdleEndRecord: StateFileContent, Hashable {
    var agent: AgentKind
    var session: String?
    var terminal: TerminalSessionID?
    /// Whether only its time keeps it: it neither works nor waits, and nobody left text in it.
    var isFree = false
    var isEnded = false

    init(agent: AgentKind, session: String?) {
        self.agent = agent
        self.session = session
    }

    enum Versions: Int, DataFileVersions {
        case v1 = 1

        static let kind = DataFileKind.cache

        func upgraded(_ file: JSONValue) -> JSONValue? {
            switch self {
            case .v1: nil
            }
        }
    }
}

protocol IdleEndRecords: Sendable {
    func records() -> [String: IdleEndRecord]
    func keep(_ record: IdleEndRecord, ofAgent agentID: String)
}

extension AgentTurn {
    fileprivate var isAtRest: Bool {
        exit == nil && !isRetired && !displayStatus.isBusy
    }
}

extension HostEngine: IdleEndsEngine {
    func mayBeIdle(session: String?, of kind: AgentKind) -> Bool { turns.mayBeIdle(session: session, of: kind) }

    func followAgentsLeft(_ agentIDs: [String]) {
        guard !agentIDs.isEmpty else { return }
        turns.followLiveSources(on: self)
        for agentID in agentIDs { turns.followLiveSource(leftInPane: agentID, on: self) }
    }

    /// After the hooks queued before it: a prompt among them keeps the agent.
    nonisolated func queueIdleEnd(of agentID: String) {
        _ = hooks.order.enqueue { await self.isolated { $0.idleEnds.endIfOverdue(agentID, on: $0) } }
    }

    /// After the hooks queued before it: the prompt that sent the text comes first.
    nonisolated func queueView(_ view: AgentViewParams, from origin: String) {
        _ = hooks.order.enqueue {
            await self.isolated {
                $0.idleEnds.take(view, from: origin, on: $0)
                $0.pendingAsks.take(view)
            }
        }
    }

    func queueText(ofAgent agentID: String) {
        guard !idleEnds.views.hasTypedText(agentID) else { return }
        _ = hooks.order.enqueue {
            await self.isolated {
                $0.idleEnds.textTyped(agentID, on: $0)
                $0.pendingAsks.take(AgentViewParams(agentID: agentID, hasUnsentText: true))
            }
        }
    }

    nonisolated func queueTerminal(_ launch: TerminalLaunch, ofAgent agentID: String) {
        _ = hooks.order.enqueue {
            await self.isolated {
                if case .session(let terminal) = launch { $0.idleEnds.runs(in: terminal, agentID: agentID) }
                $0.agentTerminals.runs(in: launch, agentID: agentID, on: $0)
            }
        }
    }

    func hasEndedIdle(_ agentID: String) -> Bool { idleEnds.hasEnded(agentID) }
}
