import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

protocol AgentActionsEngine: AreaEngine {
    var agentActions: EngineAgentActions { get }

    func isRemoved(_ device: HostEngine.DeviceID?) -> Bool
    func turnEntry(of agentID: String) -> AgentTurns.Entry?
    func hand(_ text: String, to agentID: String) async -> Bool
    func sendQueue(ofAgent agentID: String) async throws(HostError) -> Bool
    func pressed(_ presses: [TerminalPress], ofAgent agentID: String)
    func hasAsk(of agentID: String) -> Bool
    func wasJustAnswered(_ agentID: String, within limit: Duration) -> Bool
    func typeInTerminal(_ bytes: [UInt8], ofAgent agentID: String) -> Bool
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

    private static let settlingLimit = Duration.seconds(10)
    private static let startLimit = Duration.seconds(60)
    private static let look = Duration.milliseconds(50)
    private static let askingLook = Duration.milliseconds(500)

    private var last: [String: UUID] = [:]
    private var sendings: [UUID: Sending] = [:]
    private(set) var waiting = 0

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

    func interrupt(_ agentID: String, on engine: isolated some AgentActionsEngine) throws(HostError) -> Bool {
        let isAsking = try [.asks, .asksToStart].contains(readiness(of: agentID, on: engine))
        guard isAsking || engine.turnEntry(of: agentID)?.turn.displayStatus == .working else { return false }
        guard engine.typeInTerminal([Self.escape], ofAgent: agentID) else {
            throw .refused(.notOnThisMachine)
        }
        engine.pressed([.key(.escape)], ofAgent: agentID)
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

    func interrupt(_ agentID: String) throws(HostError) -> Bool {
        try agentActions.interrupt(agentID, on: self)
    }
}
