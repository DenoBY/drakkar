import DrakkarModel
import DrakkarProtocol

protocol NoticesEngine: AreaEngine {
    func publish(_ body: HostEventBody, key: String)
    func reply(_ id: RequestID, _ result: some Codable & Sendable, on connection: FrameConnection)
    func send(_ failure: RPCFailure, on connection: FrameConnection)

    func answerMarks(of agentID: String) -> AgentNotices.Marks
    func keepAnswerMarks(_ marks: AgentNotices.Marks, of agentID: String)
    func updateTurn<Result>(_ agentID: String, _ change: (inout AgentTurns.Entry) -> Result) -> Result?
}

extension HostEngine: NoticesEngine {
    func answerMarks(of agentID: String) -> AgentNotices.Marks { work.answerMarks(of: agentID) }

    func keepAnswerMarks(_ marks: AgentNotices.Marks, of agentID: String) { work.keepAnswerMarks(marks, of: agentID) }

    func updateTurn<Result>(_ agentID: String, _ change: (inout AgentTurns.Entry) -> Result) -> Result? {
        turns.update(agentID, change)
    }

    func notify(of event: AgentEvent, from before: AgentStatus?) {
        notices.notify(of: event, from: before, on: self)
    }

    func notifyTurn(of agentID: String, from before: AgentStatus, event: AgentEvent?) {
        notices.notifyTurn(of: agentID, from: before, event: event, on: self)
    }

    func noteDiskSpace(free: Int64, wasLow: Bool?, lowBelow mark: Int64 = DiskSpace.lowBelow) -> Bool {
        notices.noteDiskSpace(free: free, wasLow: wasLow, lowBelow: mark, on: self)
    }

    /// Posts a notice, such as an automation's record for the Inbox or work waiting for Allow, and tells the clients;
    /// it replaces the one standing of its subject.
    package func post(_ notice: HostNotice) {
        notices.post(notice, on: self)
    }

    /// Dismisses the notice standing of `subject`, such as trouble of the machine that is over, on every client.
    package func dismissNotice(subject: String) {
        notices.dismiss(subject: subject, on: self)
    }
}
