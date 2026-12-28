import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

extension HostEngine {
    /// The branch of the main checkout of the project at `root`, `HEAD` when it is detached or cannot be read.
    func mainBranch(of root: URL) async -> String {
        let listed = await lists.current(of: root)?.entries.first { $0.kind == .main }?.worktree.branch
        if let listed { return listed }
        return (try? await deleter.git.status(in: root))?.branch ?? "HEAD"
    }

    /// Where the workspaces of the project at `root` of a folder live: as a client laid it out, else as the folder's.
    func memberLayout(of root: URL, folder: WorktreeLayout) async throws -> WorktreeLayout {
        if let known = await lists.layout(of: root) { return known }
        let layout = try await maker.layout(
            for: root,
            root: folder.root,
            inRepositoryFolder: folder.inRepositoryFolder,
            isRepository: true
        )
        if await lists.laidOut(root, as: layout) {
            let method = WorkspaceCall.layout(project: root, root: nil, inRepositoryFolder: "", isRepository: true)
                .method
            publish(.changed(.workspaces, kind: method, origin: nil), key: root.path(percentEncoded: false))
        }
        return layout
    }
}
