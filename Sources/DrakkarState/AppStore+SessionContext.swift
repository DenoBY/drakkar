import DrakkarModel
import Foundation

extension AppStore {
    /// Returns the context a session or subagent starting in the pane `agentID` gets.
    ///
    /// A session gets the Always rules of its project's flow and, in a workspace of a folder of several
    /// repositories, its projects. The rules stay out of subagents: a role has its own instructions. A
    /// session resumed, cleared or compacted also gets the reports of the workspaces its agent created that it
    /// has not had yet (``missedReports(for:session:reason:)``).
    ///
    /// - Parameters:
    ///   - agentID: The pane.
    ///   - agent: The agent whose session starts, which may be one typed in a shell pane.
    ///   - event: The start of a session or of a subagent.
    ///   - session: The session that starts, from the event.
    ///   - reason: Why the session starts, from the event.
    /// - Returns: `nil` when there is nothing to add.
    func sessionStartContext(
        forAgent agentID: String,
        agent: AgentKind = .defaultAgent,
        event: AgentContextMoment,
        session: String? = nil,
        reason: SessionStartReason? = nil
    ) async -> String? {
        guard event == .sessionStart, let place = place(ofAgent: agentID) else { return nil }
        let rules = services.adapters[agent].flatMap { adapter in
            flows.rulesContext(forProject: place.project.project.root, limit: adapter.flowDialect.rulesLimit)
        }
        let reports = session.flatMap { missedReports(for: place.pane, session: $0, reason: reason) }
        let parts = [groupSessionContext(place), rules, reports].compactMap(\.self)
        return parts.isEmpty ? nil : parts.joined(separator: "\n\n")
    }

    /// The projects of the workspace of a folder of several `place` runs in; `nil` for any other workspace.
    private func groupSessionContext(_ place: AgentPlace) -> String? {
        let project = place.project
        let workspace = project.workspace(of: place.tab)
        guard let group = project.workspaceGroup(of: workspace) else { return nil }
        return group.sessionContext(title: project.toolName(of: workspace), leftOut: project.projectsLeftOut(of: group))
    }
}
