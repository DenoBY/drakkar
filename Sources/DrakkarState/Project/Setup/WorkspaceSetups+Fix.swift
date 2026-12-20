import DrakkarModel
import Foundation

/// A failed setup as Ask the agent to fix hands it over: the workspace and each project whose setup failed.
package struct SetupFix: Sendable, Hashable {
    /// One project whose setup failed.
    package struct Project: Sendable, Hashable {
        /// The project's name, as the tools take it.
        package var name: String
        /// The exit status; `nil` when the setup did not start or was stopped.
        package var code: Int32?
        /// The end of what its setup printed, or why it did not run.
        package var output: String
        /// Its workspace settings as they are now; `nil` while Drakkar has not read the project.
        package var settings: WorkspaceSettingsSnapshot?
    }

    /// The workspace's name as the tools give it.
    package var workspace: String
    /// True for a workspace of a folder of several repositories, whose projects the tools take by name.
    package var folderOfSeveral: Bool
    /// The projects whose setup failed, in the folder's order.
    package var projects: [Project]
}

extension WorkspaceSetups {
    /// What Ask the agent to fix on the Setup failed strip of the workspace at `path` sends; `nil` without that
    /// strip.
    ///
    /// In a workspace of several repositories each failed project comes with its own output, from the
    /// setups' coordinator, and its own settings.
    package func setupFix(at path: URL) -> SetupFix? {
        guard case .failed(let failure) = status(at: path), let delegate, let workspace = delegate.workspace(at: path)
        else { return nil }
        let name = delegate.toolName(of: workspace)
        guard !failure.projects.isEmpty else {
            let only = SetupFix.Project(
                name: model.project.name,
                code: failure.code,
                output: failure.output,
                settings: settings.snapshot()
            )
            return SetupFix(workspace: name, folderOfSeveral: false, projects: [only])
        }
        let runs = group(at: path)?.failures ?? []
        let projects = failure.projects.map { failed in
            let run = runs.first { $0.project == failed }?.run
            let alone = failure.projects.count == 1
            let code: Int32? = if case .failed(let status) = run?.result { status } else { alone ? failure.code : nil }
            let root = model.repository.projects.first { $0.name == failed }
            return SetupFix.Project(
                name: failed,
                code: code,
                output: run.map(\.failureText) ?? (alone ? failure.output : ""),
                settings: root.flatMap { delegate.setups(at: $0.path) }?.settings.snapshot()
            )
        }
        return SetupFix(workspace: name, folderOfSeveral: true, projects: projects)
    }
}
