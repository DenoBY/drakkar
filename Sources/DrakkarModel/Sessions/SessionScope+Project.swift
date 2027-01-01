#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

extension WorktreeLayout {
    /// The folder under the workspace root, if there is one, and the one inside the repository, where workspaces live
    /// without a root and where older versions made them.
    package func workspacesFolders(ofProject root: URL) -> [URL] {
        let inRepository = root.appending(path: inRepositoryFolder, directoryHint: .isDirectory)
        return self.root == nil ? [inRepository] : [workspacesFolder(project: root), inRepository]
    }
}

extension SessionScope {
    /// The folders whose copies' sessions a project lists, those of copies since removed too.
    package static func copyFolders(
        of project: URL,
        layout: WorktreeLayout?,
        workspaces: [URL],
        agents: AgentRegistry
    ) -> [URL] {
        var folders = workspaces
        if let root = layout?.root {
            folders.insert(root.appending(path: "links", directoryHint: .isDirectory), at: 1)
        }
        return folders + agents.copyFolders.map { project.appending(path: $0, directoryHint: .isDirectory) }
    }
}
