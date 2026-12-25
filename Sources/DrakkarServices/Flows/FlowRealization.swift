import DrakkarModel
import Foundation

/// The agent's flow plugins on this Mac, which this Mac's host builds from its copy of the flows and links into
/// each project's folder (`flows.plugins`): where each project's folder is.
package protocol FlowPlugins: Sendable {
    /// Returns the folder the agent loads the flow's plugins from in the project at `root`, as this Mac's host names
    /// it: the same path whatever the flow, so a shell can be given it before the host linked it.
    ///
    /// - Parameter root: The project's root, symlinks resolved, so one project always has one folder.
    /// - Returns: The folder, which may not exist yet.
    nonisolated func projectFolder(forProject root: URL) -> URL
}
