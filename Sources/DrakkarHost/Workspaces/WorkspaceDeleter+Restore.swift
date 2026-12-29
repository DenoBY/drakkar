import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

extension WorkspaceDeleter {
    /// Gives the folder of a workspace of several repositories back what is no worktree's: the copies of the root's
    /// files and the links to them.
    ///
    /// Only a whole one comes back: a project that stayed in the trash leaves the others ordinary workspaces of their
    /// repositories, as a creation taken back does.
    ///
    /// - Returns: Whether it is whole.
    func restoreGroup(_ group: WorkspaceGroup, told: GroupDeleteTold) async -> Bool {
        let present = group.members.filter { DiskFiles.kind(of: $0.worktree) == .folder }
        guard present.count == group.members.count else {
            for member in present {
                do {
                    try await ownFolders.changeMarker(of: member.worktree, .group(nil))
                } catch {
                    log.error("A project of a workspace that stayed in the trash kept its mark", error: error)
                }
            }
            return false
        }
        if group.member(of: group.root) == nil {
            let location = group.folder.deletingLastPathComponent().deletingLastPathComponent()
            _ = await ownFolders.provideRootFiles(
                group.root,
                into: group.folder,
                leaving: told.rootProjects + [location],
                preferences: told.rootPreferences
            )
        }
        await linkRootFilesAgain(of: group, told: told)
        return true
    }
}
