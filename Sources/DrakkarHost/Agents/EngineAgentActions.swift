import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

protocol AgentActionsEngine: AreaEngine {
    var agentActions: EngineAgentActions { get }

    func turnInstant() -> ContinuousClock.Instant
    func isRemoved(_ device: HostEngine.DeviceID?) -> Bool
    func turnEntry(of agentID: String) -> AgentTurns.Entry?
    func hand(_ text: String, to agentID: String) async -> Bool
    func sendQueue(ofAgent agentID: String) async throws(HostError) -> Bool
    func pressed(_ presses: [TerminalPress], ofAgent agentID: String)
    func hasAsk(of agentID: String) -> Bool
    func wasJustAnswered(_ agentID: String, within limit: Duration) -> Bool
    func typeInTerminal(_ bytes: [UInt8], ofAgent agentID: String) -> Bool
}

struct AgentInterruption {
    var sendsQueue: Bool?
    var connection: FrameConnection?
}

final class EngineAgentActions {
    private enum Readiness {
        case ready
        case asks
        case asksToStart
        case starts
    }

    private enum Sent {
        case text(String, isStarting: Bool)
        case queue

        var isStarting: Bool {
            if case .text(_, let isStarting) = self { isStarting } else { false }
        }
    }

    private struct Sending {
        let device: HostEngine.DeviceID?
        let task: Task<Result<Bool, HostError>, Never>
        var isNext = false
    }

    private struct Listener {
        weak var connection: FrameConnection?
    }

    private struct Interruption {
        let at: ContinuousClock.Instant
        let promptedAt: Date
        var heard: [Listener]

        func covers(_ next: AgentInterruption, promptedAt: Date, at now: ContinuousClock.Instant) -> Bool {
            let isTurnOfQueue = self.promptedAt != promptedAt
            return switch next.sendsQueue {
            case true?: now - at < (isTurnOfQueue ? retryLimit : settlingLimit)
            case false?: false
            case nil: now - at < (isTurnOfQueue ? relayLimit : retryLimit) && !hasHeard(next.connection)
            }
        }

        func hasHeard(_ connection: FrameConnection?) -> Bool {
            heard.contains { $0.connection === connection }
        }
    }

    private static let settlingLimit = Duration.seconds(10)
    private static let retryLimit = Duration.seconds(30)
    private static let relayLimit = Duration.seconds(3)
    private static let startLimit = Duration.seconds(60)
    private static let look = Duration.milliseconds(50)
    private static let askingLook = Duration.milliseconds(500)

    private var last: [String: UUID] = [:]
    private var sendings: [UUID: Sending] = [:]
    private(set) var waiting = 0
    private var queuedDuring: [String: Date] = [:]
    private var interruptions: [String: Interruption] = [:]

    func say(
        _ text: String,
        to agentID: String,
        from device: HostEngine.DeviceID?,
        isStarting: Bool,
        on engine: isolated some AgentActionsEngine
    ) async throws(HostError) -> Bool {
        try await send(.text(text, isStarting: isStarting), to: agentID, from: device, on: engine)
    }

    func sendNow(
        toAgent agentID: String,
        from device: HostEngine.DeviceID?,
        on engine: isolated some AgentActionsEngine
    ) async throws(HostError) -> Bool {
        try await send(.queue, to: agentID, from: device, on: engine)
    }

    private func send(
        _ what: Sent,
        to agentID: String,
        from device: HostEngine.DeviceID?,
        on engine: isolated some AgentActionsEngine
    ) async throws(HostError) -> Bool {
        guard !engine.isRemoved(device) else { throw .cancelled }
        let messageItWouldMergeWith = last[agentID].flatMap { sendings[$0]?.task }
        let mayWaitBehindAStart = messageItWouldMergeWith != nil && !what.isStarting
        if mayWaitBehindAStart, asksToStart(agentID, on: engine) { throw .refused(.agentAsks) }
        let id = UUID()
        let task = Task { [weak engine] in
            _ = await messageItWouldMergeWith?.value
            guard let engine else { return Result<Bool, HostError>.failure(.cancelled) }
            return await engine.isolated {
                await $0.agentActions.deliverNext(id, what, to: agentID, on: $0)
            }
        }
        last[agentID] = id
        sendings[id] = Sending(device: device, task: task)
        while mayWaitBehindAStart, sendings[id]?.isNext == false {
            if asksToStart(agentID, on: engine) {
                task.cancel()
                throw .refused(.agentAsks)
            }
            guard (try? await Task.sleep(for: Self.look)) != nil else { break }
        }
        return try await task.value.get()
    }

    private func deliverNext(
        _ id: UUID,
        _ what: Sent,
        to agentID: String,
        on engine: isolated some AgentActionsEngine
    ) async -> Result<Bool, HostError> {
        sendings[id]?.isNext = true
        defer {
            sendings[id] = nil
            if last[agentID] == id { last[agentID] = nil }
        }
        return await deliver(what, to: agentID, on: engine)
    }

    private func asksToStart(_ agentID: String, on engine: isolated some AgentActionsEngine) -> Bool {
        (try? readiness(of: agentID, on: engine)) == .asksToStart
    }

    func forget(_ device: HostEngine.DeviceID) {
        for sending in sendings.values where sending.device == device { sending.task.cancel() }
    }

    func cancelAll() {
        for sending in sendings.values { sending.task.cancel() }
    }

    private func deliver(
        _ what: Sent,
        to agentID: String,
        on engine: isolated some AgentActionsEngine
    ) async -> Result<Bool, HostError> {
        do throws(HostError) {
            switch what {
            case .text(let written, let isStarting):
                let text = BracketedPaste.withoutKeys(written)
                guard !text.trimming(.whitespacesAndNewlines).isEmpty else { return .success(false) }
                try await waitUntilReady(agentID, isStarting: isStarting, on: engine)
                guard !Task.isCancelled else { return .failure(.cancelled) }
                return .success(await engine.hand(text, to: agentID))
            case .queue:
                try await waitUntilReady(agentID, isStarting: false, on: engine)
                guard !Task.isCancelled else { return .failure(.cancelled) }
                return .success(try await engine.sendQueue(ofAgent: agentID))
            }
        } catch {
            return .failure(error)
        }
    }

    func handed(to agentID: String, during turn: AgentTurn) {
        interruptions[agentID] = nil
        queuedDuring[agentID] = turn.displayStatus == .working ? Self.promptDate(of: turn) : nil
    }

    func textTyped(in agentID: String) { interruptions[agentID] = nil }

    private static func promptDate(of turn: AgentTurn?) -> Date { turn?.hold.userPromptedAt ?? .distantPast }

    func agentGone(_ agentID: String) {
        queuedDuring[agentID] = nil
        interruptions[agentID] = nil
    }

    private func waitUntilReady(
        _ agentID: String,
        isStarting: Bool,
        on engine: isolated some AgentActionsEngine
    ) async throws(HostError) {
        waiting += 1
        defer { waiting -= 1 }
        var deadline = ContinuousClock.now + (isStarting ? Self.startLimit : Self.settlingLimit)
        var isTold = !isStarting
        while true {
            let isOver = ContinuousClock.now >= deadline
            isTold = isTold || engine.turnEntry(of: agentID) != nil
            let readiness = isTold ? try readiness(of: agentID, on: engine) : .starts
            switch readiness {
            case .ready: return
            case .asksToStart where isStarting: deadline = ContinuousClock.now + Self.startLimit
            case .asksToStart: throw .refused(.agentAsks)
            case .asks where isOver || !engine.wasJustAnswered(agentID, within: Self.settlingLimit):
                throw .refused(.agentAsks)
            case .starts where isOver: throw .refused(.agentStarts)
            case .asks, .starts: break
            }
            let look = readiness == .asksToStart ? Self.askingLook : Self.look
            do { try await Task.sleep(for: look) } catch { throw .cancelled }
        }
    }

    private func readiness(of agentID: String, on engine: isolated some AgentActionsEngine) throws(HostError)
        -> Readiness
    {
        guard let turn = engine.turnEntry(of: agentID)?.turn, turn.isRunning else { throw .notFound }
        if turn.startQuestion != nil { return .asksToStart }
        if engine.hasAsk(of: agentID) || turn.displayStatus == .needsYou { return .asks }
        return turn.isStarting ? .starts : .ready
    }

    func type(_ bytes: [UInt8], toAgent agentID: String, on engine: isolated some AgentActionsEngine) -> Bool {
        guard !Task.isCancelled, (try? readiness(of: agentID, on: engine)) == .ready else { return false }
        return engine.typeInTerminal(bytes, ofAgent: agentID)
    }

    func interrupt(
        _ agentID: String,
        _ interruption: AgentInterruption,
        on engine: isolated some AgentActionsEngine
    ) throws(HostError) -> Bool {
        let isAsking = try [.asks, .asksToStart].contains(readiness(of: agentID, on: engine))
        let entry = engine.turnEntry(of: agentID)
        guard isAsking || entry?.turn.displayStatus == .working else { return false }
        let promptedAt = Self.promptDate(of: entry?.turn)
        let now = engine.turnInstant()
        let listener = Listener(connection: interruption.connection)
        if let past = interruptions[agentID], past.covers(interruption, promptedAt: promptedAt, at: now) {
            if !past.hasHeard(interruption.connection) { interruptions[agentID]?.heard.append(listener) }
            return true
        }
        guard engine.typeInTerminal([Self.escape], ofAgent: agentID) else {
            throw .refused(.notOnThisMachine)
        }
        engine.pressed([.key(.escape)], ofAgent: agentID)
        let takesQueue = entry?.kind.definition?.sendsQueueOnceInterrupted == true
        let isForQueue = interruption.sendsQueue == true || queuedDuring[agentID] == promptedAt
        interruptions[agentID] =
            takesQueue && isForQueue ? Interruption(at: now, promptedAt: promptedAt, heard: [listener]) : nil
        queuedDuring[agentID] = nil
        return true
    }

    private static let escape: UInt8 = 0x1B
}

extension HostEngine: AgentActionsEngine {
    func say(_ text: String, to agentID: String, from device: DeviceID?, isStarting: Bool) async throws(HostError)
        -> Bool
    {
        try await agentActions.say(text, to: agentID, from: device, isStarting: isStarting, on: self)
    }

    func sendNow(toAgent agentID: String, from device: DeviceID?) async throws(HostError) -> Bool {
        try await agentActions.sendNow(toAgent: agentID, from: device, on: self)
    }

    func interrupt(_ agentID: String, _ interruption: AgentInterruption) throws(HostError) -> Bool {
        try agentActions.interrupt(agentID, interruption, on: self)
    }
}
