import DrakkarModel
import Foundation

/// Asks git what of a project's copy list it tracks, ignores and sees, for the Workspace settings sheet and the
/// agents' tool; the host copies the files.
struct WorkspaceCopier: Sendable {
    /// The machine's git, which tells what it tracks and ignores.
    let git: any GitClient
    /// Lists untracked paths matching `patterns`; a folder ends with `/` when matched as a whole.
    func matchingUntracked(_ patterns: [String], in project: URL) async throws -> [String] {
        let paths = try await gitCall { try await git.untrackedPaths(matching: patterns, in: project) }
        return Self.wholeEntries(paths)
    }

    /// The files git tracks at or under `paths`, by path from the root.
    func trackedFiles(under paths: [String], in project: URL) async throws -> [String] {
        try await gitCall { try await git.trackedFiles(under: paths, in: project) }
    }

    /// Runs a call of the machine's git, its failure as a ``WorktreeError``.
    private func gitCall<Value>(_ call: () async throws -> Value) async throws -> Value {
        do {
            return try await call()
        } catch let error as GitError {
            throw WorktreeError.git(error)
        }
    }

    /// Returns the paths of `matches` each of `lines` brings that git does not ignore, by the line as given.
    ///
    /// A line's paths are those it matches that `matches` copies too (``shared(_:with:)``), so a `!` line of
    /// the list keeps its paths out of the others'. `!` lines have none.
    ///
    /// - Parameters:
    ///   - lines: Copied lines of the list, in gitignore syntax.
    ///   - matches: What the whole list matches (``matchingUntracked(_:in:)``).
    ///   - project: The checkout whose git is asked.
    /// - Returns: The sorted paths of each line that has any.
    /// - Throws: `WorktreeError.git` when git cannot tell.
    func visibleUntracked(_ lines: [String], among matches: [String], in project: URL) async throws
        -> [String: [String]]
    {
        // Each line is a walk of the whole working tree by git: one after another, they add up to seconds.
        let found = try await withThrowingTaskGroup(of: (String, [String]).self) { group in
            for line in Set(lines) where !line.isEmpty && !line.hasPrefix("!") {
                group.addTask { (line, Self.shared(try await matchingUntracked([line], in: project), with: matches)) }
            }
            var found: [String: [String]] = [:]
            for try await (line, paths) in group where !paths.isEmpty { found[line] = paths }
            return found
        }
        let candidates = Set(found.values.joined())
        guard !candidates.isEmpty else { return [:] }
        let ignored = try await ignored(candidates.sorted(), in: project)
        return found.compactMapValues { paths in
            let visible = paths.filter { !ignored.contains($0) }
            return visible.isEmpty ? nil : visible
        }
    }

    /// The paths of one line's matches `own` that the whole list's matches `all` copy: those `all` names or
    /// holds a folder of, and those of `all` inside a folder `own` names whole.
    ///
    /// One list may name a folder whole where the other names files in it: beside `notes/`, the line
    /// `notes/a.md` alone finds `notes/a.md` while the whole list finds `notes/`.
    static func shared(_ own: [String], with all: [String]) -> [String] {
        let allSet = Set(all)
        let allFolders = all.filter { $0.hasSuffix("/") }
        let ownFolders = own.filter { $0.hasSuffix("/") }
        var shared = Set(own.filter { path in allSet.contains(path) || allFolders.contains { path.hasPrefix($0) } })
        shared.formUnion(all.filter { path in ownFolders.contains { path != $0 && path.hasPrefix($0) } })
        return shared.sorted()
    }

    /// Returns the paths of `paths` git ignores in `project`, one `check-ignore` for all.
    func ignored(_ paths: [String], in project: URL) async throws -> Set<String> {
        Set(try await gitCall { try await git.ignoredPaths(paths, in: project) })
    }

    /// Drops the folders git lists only because a matched file lies inside them.
    static func wholeEntries(_ paths: [String]) -> [String] {
        let sorted = paths.sorted()
        return sorted.enumerated().compactMap { index, path in
            guard path.hasSuffix("/"), index + 1 < sorted.count, sorted[index + 1].hasPrefix(path) else {
                return path
            }
            return nil
        }
    }
}
