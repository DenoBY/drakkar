import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The places of a project on the host's machine, where the calls that serve it may read, write and run: the
/// project's own folder, the folder its layout makes workspaces in, and the worktrees git lists for it.
///
/// A path counts as inside by its spelling with `..` taken out and by the one with its links followed, so neither a
/// link nor `..` leads out.
struct ProjectPlaces: Sendable {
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
        let root = try Self.root(project)
        var places = await folders(of: root)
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

    /// Throws unless every one of `paths` lies in a place of `project`.
    ///
    /// - Throws: `HostError.files` with the first path outside; as ``inside(_:of:)``.
    func check(_ paths: [String], of project: String?) async throws {
        let found = try await inside(paths, of: project)
        if let outside = zip(paths, found).first(where: { !$0.1 }) { throw HostError.files(.outsideProject(outside.0)) }
    }

    /// Throws unless `path` lies in a place of `project`.
    ///
    /// - Throws: `HostError.files` with `path` outside; as ``inside(_:of:)``.
    func check(_ path: String, of project: String?) async throws {
        try await check([path], of: project)
    }

    /// Whether the folder `folder` holds the folder of `project` or the one its layout makes workspaces in, as a
    /// folder above them does; its worktrees elsewhere are not listed.
    ///
    /// - Throws: As ``inside(_:of:)``.
    func holds(_ folder: String, of project: String) async throws -> Bool {
        let places = await folders(of: try Self.root(project))
        guard folder.hasPrefix("/") else { return false }
        return EditScopeCheck.spellings(of: folder, cwd: "/").allSatisfy { spelling in
            places.contains { PathKey.isWithin($0, spelling) }
        }
    }

    /// The project's folder and the one its layout makes workspaces in, resolved.
    private func folders(of root: URL) async -> [String] {
        var folders = [root]
        if let layout = await layout(root) { folders.append(layout.workspacesFolder(project: root)) }
        return Self.resolved(folders)
    }

    private static func root(_ project: String) throws -> URL {
        guard project.hasPrefix("/"), LanguageServerSetup.isFolder(project) else { throw HostError.notFound }
        return URL(filePath: project, directoryHint: .isDirectory)
    }

    private static func resolved(_ folders: [URL]) -> [String] {
        folders.map { PathKey.lexical(PathKey.real($0)) }
    }
}
