import DrakkarCore
import DrakkarModel
import Foundation

/// The flow plugins of this Mac's Claude Code agents, which this Mac's host builds (`FlowPluginBuilder`) in
/// `<AppSupport>/flow-plugins/claude/` (``ClaudeFlowPlugin``): the folder of each project, named as the host names it,
/// and the way the host learns the hook server's address.
package struct ClaudeFlowPlugins: FlowPlugins {
    /// The plugins' root.
    package let root: URL
    private let useHookURL: @Sendable (String) async -> Void

    /// - Parameters:
    ///   - folder: Drakkar's Application Support folder.
    ///   - useHookURL: Gives this Mac's host the URL its agents' hooks post to and returns once it rebuilt the
    ///     plugins.
    package init(folder: AppSupportFolder, useHookURL: @escaping @Sendable (String) async -> Void) {
        root = Self.root(in: folder)
        self.useHookURL = useHookURL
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

    package func useHookEndpoint(_ endpoint: HookEndpoint) async {
        await useHookURL(endpoint.address.hookURL)
    }
}
