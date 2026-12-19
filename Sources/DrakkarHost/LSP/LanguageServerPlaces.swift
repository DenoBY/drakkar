import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The places of a project on the host's machine, where its language servers may look and run: the project's own
/// folder, the folder its layout makes workspaces in, and the worktrees git lists for it.
///
/// A path counts as inside by its spelling with `..` taken out and by the one with its links followed, so neither a
/// link nor `..` leads out.
struct LanguageServerPlaces: Sendable {
    /// Where the workspaces of the project at a root live; `nil` for one no client laid out.
    let layout: @Sendable (URL) async -> WorktreeLayout?
    /// The worktrees git lists for the repository at a root; empty for a folder that is none.
    let worktrees: @Sendable (URL) async -> [URL]

    /// Tells which of `paths` lie in a place of `project`; without a project none does.
    ///
    /// The project's worktrees are listed only for a path in none of its other places.
    ///
    /// - Throws: `HostError.notFound` when `project` is no absolute path of a folder.
    func inside(_ paths: [String], of project: String?) async throws -> [Bool] {
        guard let project else { return paths.map { _ in false } }
        guard project.hasPrefix("/"), LanguageServerSetup.isFolder(project) else { throw HostError.notFound }
        let root = URL(filePath: project, directoryHint: .isDirectory)
        var folders = [root]
        if let layout = await layout(root) { folders.append(layout.workspacesFolder(project: root)) }
        var places = Self.resolved(folders)
        var listed = false
        var found: [Bool] = []
        for path in paths {
            guard path.hasPrefix("/") else {
                found.append(false)
                continue
            }
            let spellings = EditScopeCheck.spellings(of: path, cwd: "/")
            func isInside() -> Bool {
                spellings.allSatisfy { spelling in places.contains { PathKey.isWithin(spelling, $0) } }
            }
            if !isInside(), !listed {
                listed = true
                places += Self.resolved(await worktrees(root))
            }
            found.append(isInside())
        }
        return found
    }

    /// Throws unless `path` lies in a place of `project`.
    ///
    /// - Throws: `HostError.files` with the path outside; as ``inside(_:of:)``.
    func check(_ path: String, of project: String?) async throws {
        guard try await inside([path], of: project) == [true] else { throw HostError.files(.outsideProject(path)) }
    }

    private static func resolved(_ folders: [URL]) -> [String] {
        folders.map { PathKey.lexical(PathKey.real($0)) }
    }
}
