import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

struct ChildSetup: Sendable, Codable {
    var start: ChildStart
    var setup: WorkspaceSetup

    var key: String { PathKey.normalized(start.workspace.path) }

    func afterRestart(isWaiting: Bool) -> Self {
        guard setup.agent == .comes, !isWaiting else { return self }
        var stopped = self
        stopped.setup = .cutShort(holdsAgent: true)
        return stopped
    }
}

extension WorkspaceCreations {
    func note(_ setup: WorkspaceSetup, of start: ChildStart, on engine: isolated some CreationsEngine) {
        let child = ChildSetup(start: start, setup: setup)
        starts.setups[child.key] = child
        engine.setupsChanged()
    }

    func noteAdded(_ start: ChildStart, reserved name: String, on engine: isolated some CreationsEngine) {
        let key = PathKey.normalized(start.workspace.path)
        let isStillBeingMade = starts.reserved.contains(name) && starts.setups[key] == nil
        guard isStillBeingMade else { return }
        note(WorkspaceSetup(.preparing, agent: .comes), of: start, on: engine)
    }

    func forgetSetup(at key: String, on engine: isolated some CreationsEngine) {
        guard starts.setups.removeValue(forKey: key) != nil else { return }
        engine.setupsChanged()
    }

    func noteAgentStarted(_ start: ChildStart, on engine: isolated some CreationsEngine) {
        let key = PathKey.normalized(start.workspace.path)
        guard var child = starts.setups[key] else { return }
        let hasNoSetup = child.setup.state == .preparing
        guard !hasNoSetup else { return forgetSetup(at: key, on: engine) }
        child.setup.agent = nil
        child.setup.actions = []
        note(child.setup, of: start, on: engine)
    }

    func holdAgent(_ start: ChildStart, because reason: String, on engine: isolated some CreationsEngine) {
        let state = starts.setups[PathKey.normalized(start.workspace.path)]?.setup.state ?? .succeeded
        let setup = WorkspaceSetup(
            state == .preparing ? .succeeded : state,
            reason: reason,
            agent: .held,
            actions: [.startAgent]
        )
        note(setup, of: start, on: engine)
        let folder = start.workspace.path.path(percentEncoded: false)
        engine.queueWork(ToldWork(change: .setup(workspace: folder, .failed(output: reason))) {})
    }

    func act(
        _ action: WorkspaceSetup.Action,
        onSetupAt key: String,
        by device: HostEngine.DeviceID?,
        on engine: isolated some CreationsEngine
    ) throws(HostError) {
        guard let child = starts.setups[key], child.setup.actions.contains(action) else {
            throw .refused(.setupMovedOn)
        }
        guard !engine.foldersBeingRemoved.contains(key) else { throw .refused(.setupMovedOn) }
        let isRunByAnAgent = engine.runningSetups()[key] != nil
        guard action == .stop || !isRunByAnAgent else { throw .busy(.setupRunning) }
        var start = child.start
        start.device = device
        switch action {
        case .stop:
            engine.stopSetup(at: key)
        case .runAgain:
            note(WorkspaceSetup(.running, agent: .comes), of: start, on: engine)
            let folder = start.workspace.path.path(percentEncoded: false)
            engine.queueWork(ToldWork(change: .setup(workspace: folder, .preparing)) {})
            engine.background.run { [start] in await engine.isolated { await $0.creations.setUp(start, on: $0) } }
        case .startAgent:
            var setup = child.setup
            setup.agent = .comes
            setup.actions = []
            note(setup, of: start, on: engine)
            engine.background.run { [start] in await engine.isolated { await $0.creations.startAgent(start, on: $0) } }
        default:
            throw .refused(.setupMovedOn)
        }
    }
}
