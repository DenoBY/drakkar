import DrakkarModel
import DrakkarProtocol

protocol TurnsEngine: AreaEngine {
    var turns: EngineTurns { get }

    func publish(_ body: HostEventBody, key: String)
    func agentGone(_ key: String)
    nonisolated func queueLive(_ notice: AgentNotice)
    nonisolated func queueLive(_ running: [AgentPresence], of kind: AgentKind, inPane agentID: String)
    nonisolated func queueTake(_ fact: AgentTurnFact, of agentID: String)
    nonisolated func queueLapse(_ wait: EngineTurns.StartWait, of agentID: String, launch: Int)

    func followWork(of event: AgentEvent)
    func followWork(of agentID: String, after fact: AgentTurnFact)
    func followWork(of agentID: String, from before: AgentStatus, to after: AgentStatus)
    func followQuestion(ofTurnOf agentID: String)

    func notify(of event: AgentEvent, from before: AgentStatus?)
    func notifyTurn(of agentID: String, from before: AgentStatus, event: AgentEvent?)

    func followAnswer(_ event: AgentEvent, of agentID: String, hold: AgentHold)
    func worksInAgentsWorkspace(_ agentID: String) -> Bool
    func endReportWait(of agentID: String)
    func scheduleWorkCount()
    func workFoldersMoved(of agentID: String, from before: AgentWorkFolders, to after: AgentWorkFolders)

    func scheduleMergedChildren(after agentID: String)
    func follow(_ step: DeferredDeleteStep, ofDeferredDeleteOf agentID: String)
    func dropDeferredDelete(of agentID: String, tells: Bool)

    func followIdleEnd(_ event: AgentEvent, of agentID: String)
    func followIdleEnd(ofTurnOf agentID: String)

    func followAsks(_ event: AgentEvent, of agentID: String)
    func followAsks(ofTurnOf agentID: String)

    func followTerminal(_ event: AgentEvent, of agentID: String)
}

extension HostEngine: TurnsEngine {
    func followLiveSource(leftInPane agentID: String) {
        turns.followLiveSource(leftInPane: agentID, on: self)
    }

    func followLiveSource(at address: String?, ofPane agentID: String, kind: AgentKind) {
        turns.followLiveSource(at: address, ofPane: agentID, kind: kind, on: self)
    }

    func followAnswer(_ event: AgentEvent, of agentID: String, hold: AgentHold) {
        work.followAnswer(event, of: agentID, hold: hold)
    }

    func worksInAgentsWorkspace(_ agentID: String) -> Bool {
        places.workspace(of: agentID).map { work.isMadeByAgent(workspaceAt: $0.folder) } ?? false
    }

    func endReportWait(of agentID: String) {
        work.endReportWait(of: agentID, on: self)
    }

    func scheduleWorkCount() {
        work.scheduleCount(on: self)
    }

    func scheduleMergedChildren(after agentID: String) {
        removals.scheduleMergedChildren(after: agentID, on: self)
    }

    func follow(_ step: DeferredDeleteStep, ofDeferredDeleteOf agentID: String) {
        removals.follow(step, ofDeferredDeleteOf: agentID, on: self)
    }

    func dropDeferredDelete(of agentID: String, tells: Bool) {
        removals.dropDeferredDelete(of: agentID, tells: tells, on: self)
    }

    func followIdleEnd(_ event: AgentEvent, of agentID: String) {
        idleEnds.take(event, of: agentID, on: self)
    }

    func followIdleEnd(ofTurnOf agentID: String) {
        idleEnds.turnChanged(of: agentID, on: self)
    }
}
