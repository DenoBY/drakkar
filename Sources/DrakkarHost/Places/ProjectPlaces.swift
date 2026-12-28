import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The places of a project on the host's machine, where the calls that serve it may read, write and run: the
/// project's own folder, the folder its layout makes workspaces in, the worktrees git lists for it and the workspaces
/// of several repositories the host keeps for a folder.
///
/// All but the layout's folder the host reads from its disk, so a host just started serves the workspaces there
/// before any client lays the project out.
///
/// A path counts as inside when it lies in a place by its text, `..` taken out, from the place or from a folder above
/// it that leads to the place by its links (`/var` → `/private/var`). A link inside leads where it points: a
/// `CLAUDE.md` linked to the user's dotfiles opens in the editor. Up to its last `..` a path counts with its links
/// followed, as the system climbs from where a link led. The paths are those of a client's window; an agent's are
/// checked with their links followed (``EditScopeCheck``).
struct ProjectPlaces: Sendable {
    /// Where the workspaces of the project at a root live; `nil` for one no client laid out.
    let layout: @Sendable (URL) async -> WorktreeLayout?
    /// The worktrees git lists for the repository at a root; empty for a folder that is none.
    let worktrees: @Sendable (URL) async -> [URL]
    /// The folders of the workspaces of several repositories the host keeps for the folder at a root, and their
    /// projects' worktrees.
    let groups: @Sendable (URL) async -> [URL]

    func workspaces(of root: URL) async -> [URL] {
        await [root] + worktrees(root) + groups(root)
    }

    /// Tells which of `paths` lie in a place of `project`; without a project none does.
    ///
    /// The project's worktrees and workspaces of several repositories are listed only for a path in none of its
    /// other places.
    ///
    /// - Throws: `HostError.notFound` when `project` is no absolute path of a folder.
    func inside(_ paths: [String], of project: String?) async throws -> [Bool] {
        guard let project else { return paths.map { _ in false } }
        let root = try Self.root(project)
        var places = Self.spelled(await folders(of: root))
        var listed = false
        var found: [Bool] = []
        for path in paths {
            guard path.hasPrefix("/") else {
                found.append(false)
                continue
            }
            let walked = Self.walked(path)
            if !Self.isInside(walked, places), !listed {
                listed = true
                places += Self.spelled(await worktrees(root) + groups(root))
            }
            found.append(Self.isInside(walked, places))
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
    /// folder above them does; its worktrees and workspaces elsewhere are not listed.
    ///
    /// - Throws: As ``inside(_:of:)``.
    func holds(_ folder: String, of project: String) async throws -> Bool {
        let places = Self.spelled(await folders(of: try Self.root(project)))
        guard folder.hasPrefix("/") else { return false }
        let walked = Self.walked(folder)
        return places.contains { PathKey.isWithin($0, walked) }
    }

    /// The project's folder and the one its layout makes workspaces in.
    private func folders(of root: URL) async -> [URL] {
        var folders = [root]
        if let layout = await layout(root) { folders.append(layout.workspacesFolder(project: root)) }
        return folders
    }

    private static func root(_ project: String) throws -> URL {
        guard project.hasPrefix("/"), LanguageServerSetup.isFolder(project) else { throw HostError.notFound }
        return URL(filePath: project, directoryHint: .isDirectory)
    }

    /// The path the system walks for `path`, without `.`, `..` and repeated slashes: up to its last `..` with its
    /// links followed, the rest as written.
    private static func walked(_ path: String) -> String {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard let last = parts.lastIndex(of: "..") else { return PathKey.lexical(path) }
        let climbed = PathKey.real(parts[...last].joined(separator: "/"))
        return PathKey.lexical(PathKey.joined(climbed, parts[(last + 1)...].joined(separator: "/")))
    }

    /// Whether `path`, written as ``walked(_:)`` gives it, lies in one of `places` by its text, or from a folder it
    /// lies in whose real path is in one.
    private static func isInside(_ path: String, _ places: [String]) -> Bool {
        func isPlaced(_ path: String) -> Bool { places.contains { PathKey.isWithin(path, $0) } }
        if isPlaced(path) { return true }
        var folder = path
        while true {
            if let real = PathKey.realIfPresent(folder), isPlaced(PathKey.lexical(real)) { return true }
            guard let slash = folder.lastIndex(of: "/"), folder != "/" else { return false }
            folder = slash == folder.startIndex ? "/" : String(folder[..<slash])
        }
    }

    /// Each of `folders` as given and with its links followed, `..` taken out: a path may name it either way.
    private static func spelled(_ folders: [URL]) -> [String] {
        folders.flatMap { folder in
            let given = PathKey.lexical(folder.path(percentEncoded: false))
            let real = PathKey.lexical(PathKey.real(folder))
            return given == real ? [given] : [given, real]
        }
    }
}
