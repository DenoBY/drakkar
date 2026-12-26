import DrakkarCore
import DrakkarModel
import Foundation

/// The agents' flow plugins on this Mac, which this Mac's host builds from its copy of the flows and links into
/// each project's folder (`flows.plugins`): where each project's folder is.
package protocol FlowPlugins: Sendable {
    /// Returns the folder `agent` loads the flow's plugins from in the project at `root`, as this Mac's host names
    /// it: the same path whatever the flow, so a shell can be given it before the host linked it.
    ///
    /// - Parameters:
    ///   - root: The project's root, symlinks resolved, so one project always has one folder.
    ///   - agent: The agent whose folder it is.
    /// - Returns: The folder, which may not exist yet.
    nonisolated func projectFolder(forProject root: URL, of agent: AgentKind) -> URL
}

package struct MacFlowPlugins: FlowPlugins {
    private let folder: URL

    package init(folder: AppSupportFolder) {
        self.folder = folder.url
    }

    /// The readable part of a project's folder name on this Mac: its folder name transliterated to Latin.
    ///
    /// This Mac's host names the folders with it too, so the window and the host agree on a project's folder.
    package static func folderName(_ name: String) -> String {
        FlowSlug.make(from: name, fallback: "project", reserved: AgentDefinitions.known.reservedFlowNames)
    }

    nonisolated package func projectFolder(forProject root: URL, of agent: AgentKind) -> URL {
        FlowPluginLayout.projectFolder(
            forProject: root,
            in: FlowPluginLayout.root(of: agent, in: folder),
            name: Self.folderName
        )
    }
}
