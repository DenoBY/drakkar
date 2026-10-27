import DrakkarCore
import Foundation
import os

extension GitWorktreeManager {
    private static let scriptLog = Logger(subsystem: "dev.drakkar", category: "worktree")

    /// The variables setup and teardown get, as the workspace's panes do: its name and its block of ports.
    static func scriptEnvironment(name: String, ports: PortBlock?) -> [String: String] {
        WorkspaceEnvironment.variables(name: name)
            .merging(WorkspaceEnvironment.variables(ports: ports)) { _, port in port }
    }

    /// The variables setup and teardown get in a worktree made earlier, from its marker: a project of a
    /// workspace of several repositories is named after its project, so the name and the block come from there.
    func scriptEnvironment(of worktree: URL) async -> [String: String] {
        let marker: DrakkarWorktreeMarker?
        do {
            marker = try await markers.read(in: worktree)
        } catch {
            Self.logScriptFailure("Reading a marker for the environment", error)
            marker = nil
        }
        guard let marker else {
            return WorkspaceEnvironment.variables(for: worktree)
        }
        return Self.scriptEnvironment(name: marker.name, ports: marker.ports)
    }

    private static func logScriptFailure(_ step: String, _ error: any Error) {
        scriptLog.error("\(step, privacy: .public) failed: \(String(describing: error), privacy: .private)")
    }
}
