import DrakkarModel
import DrakkarProtocol

extension HostEngine {
    func countWorkNow() async {
        await childWork.countWorkNow(on: self)
    }

    package nonisolated func waitForReports(ofAgent agentID: String) async -> WorkspaceReportsAnswer? {
        await EngineWork.waitForReports(ofAgent: agentID, from: self)
    }

    /// Gives every agent sent the reports of its workspaces `grace` to wake with them, in place of its own wake grace,
    /// for a scenario that needs another pace; `nil` gives each its own again.
    package func setReportWakeGrace(_ grace: Duration?) {
        childWork.waits.reportWakeGrace = grace
    }

    // The tests of the window's stores read the engine's count and reports from outside its actor through these.

    var work: WorkspaceWork { childWork.kept }

    var workWaits: WorkspaceWorkWaits { childWork.waits }

    func scheduleCount() {
        childWork.scheduleCount(on: self)
    }

    func sessionStartContext(
        ofAgent agentID: String,
        agent: AgentKind,
        session: String,
        reason: SessionStartReason?
    ) async -> String? {
        await childWork.sessionStartContext(ofAgent: agentID, agent: agent, session: session, reason: reason, on: self)
    }
}
