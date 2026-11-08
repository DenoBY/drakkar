import DrakkarModel
import Foundation
import os

extension GitWorktreeManager {
    private static let scriptLog = Logger(subsystem: "dev.drakkar", category: "worktree")

    /// The variables setup and teardown get, as the workspace's panes do: its name and its block of ports;
    /// in a project of a workspace of several repositories, the project's ten ports, where the workspace's
    /// block starts and its projects.
    static func scriptEnvironment(
        name: String,
        ports: PortBlock?,
        groupPorts: PortBlock? = nil,
        projects: [String]? = nil
    ) -> [String: String] {
        WorkspaceEnvironment.variables(name: name)
            .merging(WorkspaceEnvironment.variables(ports: ports)) { _, port in port }
            .merging(WorkspaceEnvironment.variables(groupPorts: groupPorts)) { _, port in port }
            .merging(WorkspaceEnvironment.variables(projects: projects)) { _, names in names }
    }

    /// The variables setup and teardown get in a worktree made earlier, from its marker: a project of a
    /// workspace of several repositories is named after its project, so the name and the blocks come from
    /// there, never counted again; `projects` are the workspace's as its record names them now.
    func scriptEnvironment(of worktree: URL, projects: [String]?) async -> [String: String] {
        let marker: DrakkarWorktreeMarker?
        do {
            marker = try await markers.read(in: worktree)
        } catch {
            Self.logScriptFailure("Reading a marker for the environment", error)
            marker = nil
        }
        guard let marker else {
            return WorkspaceEnvironment.variables(for: worktree)
                .merging(WorkspaceEnvironment.variables(projects: projects)) { _, names in names }
        }
        return Self.scriptEnvironment(
            name: marker.name,
            ports: marker.ports,
            groupPorts: marker.groupPorts,
            projects: projects
        )
    }

    private static func logScriptFailure(_ step: String, _ error: any Error) {
        scriptLog.error("\(step, privacy: .public) failed: \(String(describing: error), privacy: .private)")
    }
}
