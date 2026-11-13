#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif
#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#endif

/// What the folder of a workspace of several repositories takes of its root without git by the root's copy
/// list, in place of a link: an entry a copy line matches is cloned, a synced line gets its own copy with a
/// snapshot, whose edits Merge brings back.
///
/// Only entries on the root's first level are taken: below it lies a folder the workspace links, and a file
/// copied into it would turn the link into a folder without the rest. A line naming a path deeper down is
/// taken only inside a folder the workspace has of its own, such as `.claude/settings.local.json`; any other
/// is refused.
package struct PlainRootCopies: Sendable, Hashable {
    /// The reason given for a line naming a path below the root's first level.
    package static let nestedReason =
        "only entries on the folder's first level are copied or synced from a folder "
        + "without git"
    /// The folder of a workspace's notes inside the folder of a workspace without git.
    package static let notesName = ".drakkar-notes"
    /// The top-level entry that holds `.drakkar/workspace/`.
    package static let drakkarName = ".drakkar"

    /// Entries on the root's first level cloned whole, by name.
    package var copied: [String] = []
    /// Paths inside a synced root its sync never carries, such as `.claude/settings.local.json`, cloned.
    package var copiedInside: [String] = []
    /// The synced roots, given their own copy.
    package var synced: [String] = []
    /// The lines naming a path below the first level of an entry the workspace links.
    package var refused: [String] = []

    /// The names on the root's first level the workspace takes as its own, never as links.
    package var taken: Set<String> {
        Set(copied + synced.filter { !$0.contains("/") })
    }

    /// Takes only the synced roots `synced`.
    package init(synced: [String]) {
        self.synced = synced
    }

    /// Reads what a workspace takes of a root.
    ///
    /// - Parameters:
    ///   - settings: The root's workspace settings.
    ///   - entries: The names on its first level a workspace links unless it takes them.
    ///   - agents: The agents whose files are never linked and never carried.
    ///   - isFolder: True when the entry of the root with this name is a folder, links not followed.
    ///   - exists: True when the root has something at this path, links not followed.
    package init(
        settings: ProjectWorkspaceSettings,
        entries: [String],
        agents: AgentRegistry,
        isFolder: (String) -> Bool,
        exists: (String) -> Bool
    ) {
        let synced = settings.syncedRoots.map(WorkspaceCopyList.normalizedPath).filter(WorkspaceCopyList.namesOnePath)
        let syncedTops = Set(synced.filter { !$0.contains("/") })
        let patterns = settings.copy.compactMap(Pattern.init)
        let firstLevel = patterns.filter { !$0.path.contains("/") }
        copied = entries.filter { name in
            !syncedTops.contains(name)
                && (firstLevel.last { $0.matches(name, isFolder: isFolder(name)) }.map { !$0.negated } ?? false)
        }
        let wholes = Set(copied).union(syncedTops).union(Self.ownNames(agents: agents))
        for pattern in patterns where pattern.path.contains("/") && !pattern.negated {
            let top = Self.top(of: pattern.path)
            if syncedTops.contains(top) {
                let neverCarried = agents.fileSets.contains { $0.neverCarried.contains(pattern.path) }
                if neverCarried, exists(pattern.path) { copiedInside.append(pattern.path) }
            } else if !wholes.contains(top) {
                refused.append(pattern.line)
            }
        }
        self.synced = synced.filter { $0 == Self.top(of: $0) || wholes.contains(Self.top(of: $0)) }
        refused += synced.filter { !self.synced.contains($0) }
    }

    /// Names on a root's first level never linked into a workspace's folder: git's folder, Finder's file, the files
    /// of `agents`, Drakkar's folder and the workspace's notes.
    package static func ownNames(agents: AgentRegistry) -> Set<String> {
        Set([".git", ".DS_Store", drakkarName, notesName] + agents.fileSets.flatMap(\.roots))
    }

    /// The first component of `path`: `config` of `config/local.yml`.
    private static func top(of path: String) -> String {
        String(path.prefix { $0 != "/" })
    }

    /// A line of the copy list as it matches one name: gitignore's syntax for a name on the first level.
    private struct Pattern {
        /// The line as written.
        let line: String
        /// The path, without `!`, a leading `/` or `**/` and a trailing `/`.
        let path: String
        let negated: Bool
        let foldersOnly: Bool

        init?(_ line: String) {
            self.line = line
            var text = Substring(line.trimming(.whitespaces))
            guard !text.isEmpty, !text.hasPrefix("#") else { return nil }
            negated = text.hasPrefix("!")
            if negated { text = text.dropFirst() }
            foldersOnly = text.hasSuffix("/")
            while text.hasSuffix("/") { text = text.dropLast() }
            while text.hasPrefix("/") { text = text.dropFirst() }
            while text.hasPrefix("**/") { text = text.dropFirst(3) }
            guard !text.isEmpty else { return nil }
            path = String(text)
        }

        func matches(_ name: String, isFolder: Bool) -> Bool {
            (!foldersOnly || isFolder) && fnmatch(path, name, 0) == 0
        }
    }
}
