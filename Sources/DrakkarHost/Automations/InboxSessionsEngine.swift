import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

protocol InboxSessionsEngine: AreaEngine {
    /// Ends the session of an Inbox item as the item goes to Archive, unless the user looks at it.
    ///
    /// - Throws: `HostError.busy` while its agent works or waits for the user.
    func leaveInboxSession(of item: UUID) throws(HostError)
    func dismissNotice(subject: String)
    func backlogTask(_ number: Int, of project: URL) async -> BacklogTask?
    func sessionID(ofPane agentID: String) -> String?
}

extension HostEngine: InboxSessionsEngine {
    func leaveInboxSession(of item: UUID) throws(HostError) {
        let running = places.agents(ofInboxItem: item).filter(runsAgent)
        guard !running.contains(where: { turnEntry(of: $0)?.turn.displayStatus.isBusy == true }) else {
            throw .busy(.agentRunning)
        }
        for agentID in running { idleEnds.endNow(agentID, on: self) }
    }
}
