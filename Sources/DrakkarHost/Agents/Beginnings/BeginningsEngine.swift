import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

protocol BeginningsEngine: AreaEngine {
    var mainAgentOfMac: AgentKind? { get }

    func runsAgent(_ agentID: String) -> Bool
    func say(_ text: String, to agentID: String, isStarting: Bool) async throws(HostError) -> Bool
    func backlogTask(_ number: Int, of project: URL) async -> BacklogTask?
    func workspaceID(at folder: URL) async -> UUID?

    func beginHere(_ plan: AgentBeginnings.Plan) async throws(AgentBeginnings.Stop)
        -> WorkspaceToolApplied.BegunInWindow
    func beginInWindow(_ plan: AgentBeginnings.Plan) async throws(AgentBeginnings.Stop)
        -> WorkspaceToolApplied.BegunInWindow
}

extension HostEngine: BeginningsEngine {
    var mainAgentOfMac: AgentKind? { macSettings?.mainAgent }

    func runsAgent(_ agentID: String) -> Bool {
        guard let turn = turnEntry(of: agentID)?.turn else { return false }
        return turn.exit == nil && !turn.isRetired
    }

    func say(_ text: String, to agentID: String, isStarting: Bool) async throws(HostError) -> Bool {
        try await agentActions.say(text, to: agentID, isStarting: isStarting, on: self)
    }

    func inboxSession(ofItem id: UUID) throws(HostError) -> AgentSession {
        try launches.sessions.session(ofItem: id)
    }

    func backlogTask(_ number: Int, of project: URL) async -> BacklogTask? {
        await backlogFiles.content(of: PathKey.normalized(project)).replica.backlog.task(number)
    }

    func workspaceID(at folder: URL) async -> UUID? {
        let key = PathKey.normalized(folder)
        if let group = await groups.load().first(where: { PathKey.normalized($0.folder) == key }) { return group.id }
        return await maker.markerID(of: folder)
    }

    func beginInWindow(_ plan: AgentBeginnings.Plan) async throws(AgentBeginnings.Stop)
        -> WorkspaceToolApplied.BegunInWindow
    {
        let begin = WorkspaceToolApply.BeginAgent(
            id: UUID(),
            place: plan.place,
            agent: plan.agent,
            model: plan.model,
            text: plan.hearsTextOnlyOnceItRuns ? nil : plan.text
        )
        switch await toolApplies.ask(.beginAgent(begin), on: self) {
        case .told(.agentBegun(let begun)): return begun
        case .told(.agentNotBegun(let refusal)): throw .refused(refusal)
        case .told, .silent:
            throw .refused(
                AgentBeginRefusal(
                    .notStarted,
                    "Drakkar on your Mac didn't answer. Look there whether the agent started."
                )
            )
        case .nobody:
            throw .refused(AgentBeginRefusal(.windowGone, "Drakkar on your Mac isn't ready. Try again in a moment."))
        }
    }

    func beginHere(_ plan: AgentBeginnings.Plan) async throws(AgentBeginnings.Stop)
        -> WorkspaceToolApplied.BegunInWindow
    {
        try await creations.begin(plan, on: self)
    }
}
