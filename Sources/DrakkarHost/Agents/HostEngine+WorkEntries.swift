import DrakkarModel
import DrakkarProtocol

extension HostEngine {
    func countWorkNow() async {
        await work.countWorkNow(on: self)
    }

    package nonisolated func waitForReports(ofAgent agentID: String) async -> WorkspaceReportsAnswer? {
        await EngineWork.waitForReports(ofAgent: agentID, from: self)
    }

    /// Gives every agent sent the reports of its workspaces `grace` to wake with them, in place of its own wake grace,
    /// for a scenario that needs another pace; `nil` gives each its own again.
    package func setReportWakeGrace(_ grace: Duration?) {
        work.setReportWakeGrace(grace)
    }
}
