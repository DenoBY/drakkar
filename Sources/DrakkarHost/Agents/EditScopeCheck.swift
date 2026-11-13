import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Decides whether an agent may edit a file, by its ``AgentEditScope``.
///
/// Each agent's ``AgentHookReader`` reads which file a hook edits and writes the refusal its agent
/// understands; the check itself is the same for every agent.
///
/// The check fails open on purpose: it stops an agent's accidental edits, not a hostile agent.
enum EditScopeCheck {
    /// The temporary folders, writable from any workspace: they hold none of the project's files.
    static let temporaryFolders = [
        FileManager.default.temporaryDirectory,
        URL(filePath: "/tmp", directoryHint: .isDirectory),
    ]

    /// Returns the reason the edit of `given` is refused, `nil` when the edit may go ahead.
    ///
    /// A relative path is taken from `cwd`, or the workspace's folder without an absolute one. The file
    /// may be edited when it lies in the scope's folders, or in a `writable` one but not in a read-only
    /// folder of the scope. Both its path with `..` removed and with links followed must pass, so
    /// neither a link in the workspace nor `..` reaches the main checkout.
    ///
    /// - Parameters:
    ///   - given: The file as the agent's tool named it.
    ///   - cwd: The agent's working directory, `nil` when the hook did not tell it.
    ///   - scope: Where the agent may edit.
    ///   - writable: Folders writable on top of the scope.
    /// - Returns: The reason, addressed to the agent.
    static func refusal(ofEditing given: String, cwd: String?, scope: AgentEditScope, writable: [URL]) -> String? {
        let base =
            cwd.flatMap { $0.hasPrefix("/") ? $0 : nil }
            ?? scope.folders.first.map(WorkspaceEnvironment.path(of:)) ?? "/"
        let own = resolved(scope.folders + scope.extraFolders)
        let readOnly = resolved(scope.readOnly)
        let open = resolved(writable)
        func within(_ folders: [String], _ path: String) -> Bool {
            folders.contains { AgentEditScope.contains($0, path) }
        }
        let paths = spellings(of: given, cwd: base)
        let allowed = paths.allSatisfy { path in
            within(own, path) || (!within(readOnly, path) && within(open, path))
        }
        guard !allowed else { return nil }
        let project = scope.projectsLeftOut.first { project in
            let folder = resolved([project])
            return paths.contains { within(folder, $0) }
        }
        return scope.refusal(of: given, inProject: project, isRootFile: isRootFile(paths, of: scope))
    }

    /// True when `paths`, the spellings of one file, reach a file of the scope's shared root outside its
    /// projects: through a link in the workspace's folder or in place.
    private static func isRootFile(_ paths: [String], of scope: AgentEditScope) -> Bool {
        guard let shared = scope.sharedRoot else { return false }
        let root = resolved([shared.root])
        let projects = resolved(shared.projects)
        return paths.contains { path in
            root.contains { AgentEditScope.contains($0, path) }
                && !projects.contains { AgentEditScope.contains($0, path) }
        }
    }

    private static func resolved(_ folders: [URL]) -> [String] {
        folders.map { lexical(ClaudeFolders.realPath(of: $0)) }
    }

    /// The file's path with `..` removed before links are followed, and after.
    static func spellings(of given: String, cwd: String) -> [String] {
        let expanded = expandingTilde(given)
        let absolute = expanded.hasPrefix("/") ? expanded : cwd + "/" + expanded
        let plain = URL(filePath: lexical(absolute), directoryHint: .notDirectory)
        let raw = URL(filePath: absolute, directoryHint: .notDirectory)
        return [ClaudeFolders.realPath(of: plain), ClaudeFolders.realPath(of: raw)].map(lexical)
    }

    /// `path` with a leading `~` taken as the user's home folder, as a shell takes it.
    private static func expandingTilde(_ path: String) -> String {
        guard path == "~" || path.hasPrefix("~/") else { return path }
        return FileManager.default.homeDirectoryForCurrentUser.path(percentEncoded: false) + "/" + path.dropFirst(2)
    }

    /// `path` with empty, `.` and `..` components removed without touching the disk.
    static func lexical(_ path: String) -> String {
        var parts: [Substring] = []
        for part in path.split(separator: "/", omittingEmptySubsequences: true) {
            switch part {
            case ".": continue
            case "..": _ = parts.popLast()
            default: parts.append(part)
            }
        }
        return "/" + parts.joined(separator: "/")
    }
}
