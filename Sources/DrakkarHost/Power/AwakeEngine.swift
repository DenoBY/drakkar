import DrakkarModel
import DrakkarProtocol

protocol AwakeEngine: AreaEngine {
    var awake: AwakeKeeper { get }

    func publish(_ body: HostEventBody, key: String)
    func reply(_ id: RequestID, _ result: some Codable & Sendable, on connection: FrameConnection)
    func send(_ failure: RPCFailure, on connection: FrameConnection)
}

extension HostEngine: AwakeEngine {
    func followWork(of event: AgentEvent) { awake.follow(event, on: self) }

    func followWork(of agentID: String, after fact: AgentTurnFact) { awake.follow(agentID, after: fact, on: self) }

    func followWork(of agentID: String, from before: AgentStatus, to after: AgentStatus) {
        awake.follow(agentID, from: before, to: after, on: self)
    }

    func followQuestion(ofTurnOf agentID: String) {
        awake.follow(agentID, asks: turns[agentID]?.turn.displayStatus == .needsYou, on: self)
    }

    /// Counts an automation run of this machine from its start to its end: while one runs, the machine stays awake.
    package func automationRun(_ id: String, running: Bool) {
        awake.count(run: id, running: running, on: self)
    }

    /// Changes the user's setting: keep the machine awake while its agents and automations work.
    package func keepAwake(_ setting: KeepAwake) {
        awake.keepAwake(setting, on: self)
    }

    package var awakeStatus: AwakeStatus { awake.status }

    /// Holds or lets go of the machine each time its charger comes or goes, until the task is cancelled; a machine that
    /// tells nothing of its power ends at once.
    package func followPower() async {
        guard let power = awake.power else { return }
        let changes = power.changes()
        awake.powerChanged(on: self)
        for await _ in changes { awake.powerChanged(on: self) }
    }

    /// Tells the `machine` topic what closing the lid does again each time a display or power comes or goes, until
    /// the task is cancelled; a machine that tells nothing of a lid ends at once.
    package func followLid() async {
        guard let lid = awake.lid else { return }
        for await _ in lid.changes() { awake.tell(on: self) }
    }
}
