import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Holds an agent only while somebody could answer: without them the ask lives in the agent's terminal alone.
///
/// It lives on its engine's actor: what reads or changes it takes that engine.
final class EnginePendingAsks {
    private struct Kept {
        let ask: PendingAsk
        let delivery: PendingAskDelivery
        var wasCut: Bool
        /// The connections of those who may answer it and took it whole.
        var readers: Set<String> = []
        var answering: Task<Bool, Never>?
        var isPastInTerminal = false
    }

    private var kept: [PendingAsk.ID: Kept] = [:]
    /// What became of the last asks, for an answer that comes late.
    private var over: [PendingAsk.ID: PendingAskOutcome] = [:]
    private var overInOrder: [PendingAsk.ID] = []
    private var lastAnswers: [String: ContinuousClock.Instant] = [:]
    private var isAnswerable = false
    private let sources: PendingAskSources

    /// How many asks it keeps: more are left to their terminals.
    static let limit = 64
    private static let overLimit = 256
    /// Half a frame: the snapshot shares its frame with those of other topics.
    private static let snapshotBytes = Frame.maximumRPCBytes / 2

    init(_ sources: PendingAskSources) {
        self.sources = sources
        for source in sources.own { source.setAnswerable(false) }
    }

    static func follow(_ sources: PendingAskSources, for engine: some PendingAsksEngine) {
        for news in sources.own.map(\.news) {
            engine.background.follow { [weak engine] in
                for await told in news { await engine?.isolated { $0.pendingAsks.take(told, on: $0) } }
            }
        }
        for closed in sources.hooks.values.map(\.closed) {
            engine.background.follow { [weak engine] in
                for await id in closed { await engine?.isolated { $0.pendingAsks.take(.closed(id), on: $0) } }
            }
        }
    }

    // MARK: - Asks come and go

    private func take(_ news: PendingAskNews, on engine: isolated some PendingAsksEngine) {
        switch news {
        case .appeared(let ask, let delivery): add(ask, delivery, on: engine)
        case .closed(let id) where kept[id]?.answering != nil:
            // The agent may go on by the very answer under way: whose it was is told once its delivery ends.
            remember(id, as: .alreadyAnswered)
            kept[id]?.isPastInTerminal = true
        case .closed(let id): close(id, as: .alreadyAnswered, end: Self.endInTerminal(on: engine), on: engine)
        }
    }

    private static func endInTerminal(on engine: isolated some PendingAsksEngine) -> PendingAskEnd? {
        engine.nameOfThisMac.map { PendingAskEnd(place: $0) }
    }

    private func add(_ ask: PendingAsk, _ delivery: PendingAskDelivery, on engine: isolated some PendingAsksEngine) {
        guard isAnswerable, over[ask.id] == nil, kept[ask.id] == nil, kept.count < Self.limit,
            isOpen(ask.seat, on: engine)
        else { return delivery.release() }
        let listed = ask.listed()
        kept[ask.id] = Kept(ask: ask, delivery: delivery, wasCut: listed.isCut)
        engine.publish(.askAppeared(listed), key: ask.id.uuidString)
    }

    func close(
        _ id: PendingAsk.ID,
        as outcome: PendingAskOutcome,
        end: PendingAskEnd? = nil,
        on engine: isolated some PendingAsksEngine
    ) {
        remember(id, as: outcome)
        guard let ask = kept.removeValue(forKey: id) else { return }
        if ask.answering == nil { ask.delivery.release() }
        engine.publish(.askClosed(end), key: id.uuidString)
    }

    private func remember(_ id: PendingAsk.ID, as outcome: PendingAskOutcome) {
        guard over[id] == nil else { return }
        over[id] = outcome
        overInOrder.append(id)
        if overInOrder.count > Self.overLimit { over[overInOrder.removeFirst()] = nil }
    }

    func answer(by key: TerminalKey, ofAgent agentID: String, on engine: isolated some PendingAsksEngine) -> Bool {
        let answered = kept.values.map(\.ask).filter {
            $0.seat.pane == agentID && $0.closingKeys?.contains(key) == true
        }
        for ask in answered { close(ask.id, as: .alreadyAnswered, on: engine) }
        return !answered.isEmpty
    }

    func respondersChanged(on engine: isolated some PendingAsksEngine) {
        guard engine.hasResponder != isAnswerable else { return }
        isAnswerable.toggle()
        for source in sources.own { source.setAnswerable(isAnswerable) }
        guard !isAnswerable else { return }
        for (id, ask) in kept where ask.answering == nil { close(id, as: .agentGone, on: engine) }
    }

    func take(_ view: AgentViewParams) {
        for source in sources.own { source.take(view) }
    }

    func take(_ event: AgentEvent, of agentID: String, on engine: isolated some PendingAsksEngine) {
        guard event.endsSession else { return }
        close(of: agentID, on: engine) { $0.session == event.sessionID }
    }

    func turnChanged(of agentID: String, on engine: isolated some PendingAsksEngine) {
        close(of: agentID, on: engine) { !isOpen($0, on: engine) }
    }

    private func close(
        of agentID: String,
        on engine: isolated some PendingAsksEngine,
        where isGone: (AgentSeat) -> Bool
    ) {
        for (id, ask) in kept where ask.ask.seat.pane == agentID && isGone(ask.ask.seat) {
            close(id, as: .agentGone, on: engine)
        }
    }

    /// Whether the agent at `seat` runs: another session that carries the pane's id, such as a background copy its agent
    /// forked, asks in no terminal of ours.
    private func isOpen(_ seat: AgentSeat, on engine: isolated some PendingAsksEngine) -> Bool {
        guard let turn = engine.turnEntry(of: seat.pane)?.turn, turn.exit == nil, !turn.isRetired else { return false }
        return seat.session == nil || seat.session == turn.sessionID
    }

    // MARK: - Answers

    func whole(_ id: PendingAsk.ID, for origin: String, as peer: HostEngine.Peer) throws(HostError) -> PendingAsk {
        guard let ask = kept[id]?.ask else { throw .notFound }
        // A process on the socket may name another's connection: its reading stands for nobody's.
        if peer.mayAnswerAsks { kept[id]?.readers.insert(origin) }
        return ask
    }

    /// Gives the agent the first answer; later ones wait to learn what came of it.
    func answer(
        _ params: PendingAskAnswerParams,
        by origin: String,
        as peer: HostEngine.Peer,
        on engine: isolated some PendingAsksEngine
    ) async throws(HostError) -> PendingAskOutcome {
        guard peer.mayAnswerAsks else { throw .unauthorized }
        let (id, answer) = (params.id, params.answer)
        guard let ask = kept[id] else { return over[id] ?? .agentGone }
        if let first = ask.answering { return await first.value ? .alreadyAnswered : over[id] ?? .agentGone }
        guard ask.ask.takes(answer) else { throw .refused(.answerNotTaken) }
        if answer.kind.approves, ask.wasCut, !ask.readers.contains(origin) { throw .refused(.askNotReadWhole) }
        let deliver = ask.delivery.answer
        let answeredAt = engine.turnNow()
        let delivery = Task { await deliver(answer) }
        kept[id]?.answering = delivery
        let isTaken = await delivery.value
        // Closed meanwhile, such as answered in the terminal: that is why the agent took nothing.
        let outcome = isTaken ? .accepted : over[id] ?? .agentGone
        let end =
            if isTaken {
                PendingAskEnd(place: engine.name(of: peer, at: origin), answer: answer.kind)
            } else {
                kept[id]?.isPastInTerminal == true ? Self.endInTerminal(on: engine) : nil
            }
        close(id, as: isTaken ? .alreadyAnswered : .agentGone, end: end, on: engine)
        if isTaken {
            lastAnswers[ask.ask.seat.pane] = .now
            tellAnswered(ask, with: answer.kind, at: answeredAt, on: engine)
        }
        return outcome
    }

    private func tellAnswered(
        _ answered: Kept,
        with answer: PendingAskAnswer.Kind,
        at date: Date,
        on engine: isolated some PendingAsksEngine
    ) {
        let ask = answered.ask
        guard !kept.values.contains(where: { $0.ask.seat == ask.seat && $0.ask.subagentID == ask.subagentID }) else {
            return
        }
        if let subagent = ask.subagentID {
            engine.answered(subagent: subagent, of: ask.seat.pane)
        } else if answered.delivery.goesOnInSilence, answer != .deny {
            // A bare denial ends the turn, and what the agent does then its own word tells.
            engine.answered(agent: ask.seat.pane, at: date)
        }
    }

    func hasAsk(of agentID: String) -> Bool { kept.values.contains { $0.ask.seat.pane == agentID } }

    func wasJustAnswered(_ agentID: String, within limit: Duration) -> Bool {
        lastAnswers = lastAnswers.filter { .now - $0.value < limit }
        return lastAnswers[agentID] != nil
    }

    // MARK: - Hooks

    /// Holds a hook until its ask is answered: empty, at once when nobody could answer, for one left to the terminal.
    ///
    /// Its caller goes away with the hook, and settles the answer once it is written or never is.
    static func hookAnswer(
        to request: HookRequest,
        receivedAt: Date,
        from engine: some PendingAsksEngine
    ) async -> HookAnswer {
        guard let reader = await engine.isolated({ $0.pendingAsks.reader(of: request, on: $0) }),
            let hook = await reader.read(request, receivedAt: receivedAt)
        else { return .empty }
        let id = hook.ask.id
        let held = HookDelivery<HookAnswer> { [weak engine] in
            // swiftlint:disable:next unowned_task - a hop into the actor
            Task { await engine?.isolated { $0.pendingAsks.close(id, as: .agentGone, on: $0) } }
        }
        let delivery = PendingAskDelivery(goesOnInSilence: true) { answer in
            await held.give { settle in
                var output = HookAnswer.json(hook.output(answer))
                output.settle = settle
                return output
            }
        } release: {
            held.give(nil)
        }
        await engine.isolated { $0.pendingAsks.add(hook.ask, delivery, on: $0) }
        let answer = await held.take()
        guard Task.isCancelled else { return answer ?? .empty }
        answer?.settle?(false)
        return .empty
    }

    private func reader(of request: HookRequest, on engine: isolated some PendingAsksEngine)
        -> (any PendingAskHookReader)?
    {
        guard isAnswerable, let pane = request.agentID, isOpen(AgentSeat(pane: pane), on: engine) else { return nil }
        return sources.hooks[request.agent]
    }

    // MARK: - The topic

    /// The topic's state; asks that do not fit it together are cut shorter than one alone.
    var snapshot: JSONValue {
        let asks = kept.values.map(\.ask).sorted {
            ($0.receivedAt, $0.id.uuidString) < ($1.receivedAt, $1.id.uuidString)
        }
        var limits = PendingAsk.ListLimits()
        var listed = asks.map { $0.listed(within: limits) }
        while let shorter = limits.halved, !Self.fitsSnapshot(listed) {
            limits = shorter
            listed = asks.map { $0.listed(within: limits) }
        }
        for ask in listed where ask.isCut { kept[ask.id]?.wasCut = true }
        return (try? JSONValue(encoding: listed)) ?? .array([])
    }

    private static func fitsSnapshot(_ asks: [PendingAsk]) -> Bool {
        guard let json = try? RPCCoding.encoder.encode(asks) else { return true }
        return json.count <= snapshotBytes
    }
}
