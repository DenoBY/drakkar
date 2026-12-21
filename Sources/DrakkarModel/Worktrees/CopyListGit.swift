#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// What a machine's git tracks, ignores and sees of a project's copy list: one answer for the Workspace settings
/// sheet, the agents' tool and the copy into a new workspace.
package struct CopyListGit: Sendable {
    package let git: any GitClient

    package init(git: any GitClient) {
        self.git = git
    }

    /// Lists untracked paths matching `patterns`; a folder ends with `/` when matched as a whole.
    package func matchingUntracked(_ patterns: [String], in project: URL) async throws -> [String] {
        let paths = try await gitCall { try await git.untrackedPaths(matching: patterns, in: project) }
        return Self.wholeEntries(paths)
    }

    package func trackedFiles(under paths: [String], in project: URL) async throws -> [String] {
        try await gitCall { try await git.trackedFiles(under: paths, in: project) }
    }

    package func ignored(_ paths: [String], in project: URL) async throws -> Set<String> {
        Set(try await gitCall { try await git.ignoredPaths(paths, in: project) })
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
    package func visibleUntracked(_ lines: [String], among matches: [String], in project: URL) async throws
        -> [String: [String]]
    {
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

    /// Returns those of `paths` git ignores in `project`; none when git cannot tell, which `log` records.
    package func ignoredPaths(_ paths: [String], in project: URL, log: DrakkarLog) async -> Set<String> {
        let paths = Set(paths.filter { !$0.isEmpty })
        guard !paths.isEmpty else { return [] }
        do {
            return try await ignored(paths.sorted(), in: project)
        } catch {
            log.error("Cannot tell which paths git ignores", error: error)
            return []
        }
    }

    /// Returns ``visibleUntracked(_:among:in:)`` of the whole list `lines`; `nil` when git cannot tell, which `log`
    /// records.
    package func visibleCopyPaths(_ lines: [String], in project: URL, log: DrakkarLog) async -> [String: [String]]? {
        let lines = lines.filter { !$0.isEmpty }
        guard !lines.isEmpty else { return [:] }
        do {
            let copied = try await matchingUntracked(lines, in: project)
            guard !copied.isEmpty else { return [:] }
            return try await visibleUntracked(lines, among: copied, in: project)
        } catch {
            log.error("Cannot tell what git sees of the copy list", error: error)
            return nil
        }
    }

    /// The paths of one line's matches `own` that the whole list's matches `all` copy: those `all` names or
    /// holds a folder of, and those of `all` inside a folder `own` names whole.
    ///
    /// One list may name a folder whole where the other names files in it: beside `notes/`, the line
    /// `notes/a.md` alone finds `notes/a.md` while the whole list finds `notes/`.
    package static func shared(_ own: [String], with all: [String]) -> [String] {
        let allSet = Set(all)
        let allFolders = all.filter { $0.hasSuffix("/") }
        let ownFolders = own.filter { $0.hasSuffix("/") }
        var shared = Set(own.filter { path in allSet.contains(path) || allFolders.contains { path.hasPrefix($0) } })
        shared.formUnion(all.filter { path in ownFolders.contains { path != $0 && path.hasPrefix($0) } })
        return shared.sorted()
    }

    /// Drops the folders git lists only because a matched file lies inside them.
    package static func wholeEntries(_ paths: [String]) -> [String] {
        let sorted = paths.sorted()
        return sorted.enumerated().compactMap { index, path in
            guard path.hasSuffix("/"), index + 1 < sorted.count, sorted[index + 1].hasPrefix(path) else {
                return path
            }
            return nil
        }
    }

    private func gitCall<Value>(_ call: () async throws -> Value) async throws -> Value {
        do {
            return try await call()
        } catch let error as GitError {
            throw WorktreeError.git(error)
        }
    }
}
