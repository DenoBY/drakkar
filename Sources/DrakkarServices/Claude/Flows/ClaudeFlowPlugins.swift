import DrakkarCore
import DrakkarModel
import Foundation

/// The flow plugins of this Mac's Claude Code agents, which this Mac's host builds (`FlowPluginBuilder`) in
/// `<AppSupport>/flow-plugins/claude/` (``ClaudeFlowPlugin``): the folder of each project, named as the host names it.
package struct ClaudeFlowPlugins: FlowPlugins {
    /// The plugins' root.
    package let root: URL

    /// - Parameter folder: Drakkar's Application Support folder.
    package init(folder: AppSupportFolder) {
        root = Self.root(in: folder)
    }

    /// Returns the folder of Claude Code's plugins, built and imported, in `flow-plugins/`.
    ///
    /// - Parameter folder: Drakkar's Application Support folder.
    /// - Returns: `<AppSupport>/flow-plugins/claude/`.
    package static func root(in folder: AppSupportFolder) -> URL {
        ClaudeFlowPlugin.root(in: folder.url)
    }

    /// The readable part of a project's folder name on this Mac: its folder name transliterated to Latin.
    ///
    /// This Mac's host names the folders with it too, so the window and the host agree on a project's folder.
    package static func folderName(_ name: String) -> String {
        FlowSlug.make(from: name, fallback: "project", reserved: ClaudeFlowPlugin.reservedNames)
    }

    nonisolated package func projectFolder(forProject root: URL) -> URL {
        ClaudeFlowPlugin.projectFolder(forProject: root, in: self.root, name: Self.folderName)
    }
}
