import DrakkarCore
import Foundation

extension AppStore {
    /// Returns the context a session or subagent starting in the pane `agentID` gets.
    ///
    /// A session (`SessionStart`) gets the Always rules of its project's flow and, in a workspace of a folder
    /// of several repositories, its projects. The rules stay out of subagents (`SubagentStart`): a role has
    /// its own instructions. A session resumed, cleared or compacted also gets the reports of the workspaces
    /// its agent created that it has not had yet (``missedReports(for:session:source:)``).
    ///
    /// - Parameters:
    ///   - agentID: The pane.
    ///   - event: `.sessionStart` or `.subagentStart`.
    ///   - session: The session that starts, from the event.
    ///   - source: Why the session starts, from the event.
    /// - Returns: `nil` when there is nothing to add.
    func sessionStartContext(
        forAgent agentID: String,
        event: HookEvent.Name,
        session: String? = nil,
        source: String? = nil
    ) async -> String? {
        guard event == .sessionStart, let place = place(ofAgent: agentID) else { return nil }
        let rules = flows.rulesContext(forProject: place.project.project.root)
        let reports = session.flatMap { missedReports(for: place.pane, session: $0, source: source) }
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
