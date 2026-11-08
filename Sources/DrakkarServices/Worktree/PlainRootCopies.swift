import CryptoKit
import DrakkarModel
import Foundation

/// What the folder of a workspace of several repositories takes of its root without git by the root's copy
/// list, in place of a link: an entry a copy line matches is cloned, a synced line gets its own copy with a
/// snapshot (``AgentFileCopies``), whose edits Merge brings back.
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

    /// Entries on the root's first level cloned whole, by name.
    var copied: [String] = []
    /// Paths inside a synced root its sync never carries, such as `.claude/settings.local.json`, cloned.
    var copiedInside: [String] = []
    /// The synced roots, given their own copy.
    var synced: [String] = []
    /// The lines naming a path below the first level of an entry the workspace links.
    var refused: [String] = []

    /// The names on the root's first level the workspace takes as its own, never as links.
    var taken: Set<String> {
        Set(copied + synced.filter { !$0.contains("/") })
    }

    /// Takes only the synced roots `synced`.
    init(synced: [String]) {
        self.synced = synced
    }

    /// Reads what a workspace takes of `root`.
    ///
    /// - Parameters:
    ///   - settings: The root's workspace settings.
    ///   - root: The folder of several repositories.
    ///   - entries: The names on its first level a workspace links unless it takes them
    ///     (``RootFileLinks/linkedNames(root:leaving:agents:)``).
    ///   - agents: The agents whose files are never linked and never carried.
    init(settings: ProjectWorkspaceSettings, root: URL, entries: [String], agents: AgentRegistry) {
        let synced = settings.syncedRoots.map(WorkspaceCopyList.normalizedPath).filter(WorkspaceCopyList.namesOnePath)
        let syncedTops = Set(synced.filter { !$0.contains("/") })
        let patterns = settings.copy.compactMap(Pattern.init)
        let firstLevel = patterns.filter { !$0.path.contains("/") }
        copied = entries.filter { !syncedTops.contains($0) && Self.copies($0, of: root, by: firstLevel) }
        let wholes = Set(copied).union(syncedTops).union(RootFileLinks.ownNames(agents: agents))
        for pattern in patterns where pattern.path.contains("/") && !pattern.negated {
            let top = Self.top(of: pattern.path)
            if syncedTops.contains(top) {
                if Self.neverCarried(pattern.path, in: root, agents: agents) { copiedInside.append(pattern.path) }
            } else if !wholes.contains(top) {
                refused.append(pattern.line)
            }
        }
        self.synced = synced.filter { $0 == Self.top(of: $0) || wholes.contains(Self.top(of: $0)) }
        refused += synced.filter { !self.synced.contains($0) }
    }

    /// Returns the lines of a copy list a folder without git would refuse: those naming a path below the first
    /// level of an entry its workspaces link.
    ///
    /// - Parameters:
    ///   - settings: The folder's workspace settings with the copy list to check.
    ///   - root: The folder of several repositories, without git.
    ///   - projects: The folder's projects, never linked.
    ///   - agents: The agents whose files are never linked.
    /// - Returns: The refused lines, as the list has them; none when the folder cannot be read.
    package static func refusedLines(
        of settings: ProjectWorkspaceSettings,
        root: URL,
        projects: [URL],
        agents: AgentRegistry
    ) -> [String] {
        let entries = (try? RootFileLinks.linkedNames(root: root, leaving: projects, agents: agents)) ?? []
        return PlainRootCopies(settings: settings, root: root, entries: entries, agents: agents).refused
    }

    /// True when the last of `patterns` that matches the entry `name` of `root` copies it, as in gitignore.
    private static func copies(_ name: String, of root: URL, by patterns: [Pattern]) -> Bool {
        let isFolder = isFolder(root.appending(path: name))
        return patterns.last { $0.matches(name, isFolder: isFolder) }.map { !$0.negated } ?? false
    }

    /// The first component of `path`: `config` of `config/local.yml`.
    private static func top(of path: String) -> String {
        String(path.prefix { $0 != "/" })
    }

    /// True when `path` of `root` is there and is one no sync carries, such as `.claude/settings.local.json`.
    private static func neverCarried(_ path: String, in root: URL, agents: AgentRegistry) -> Bool {
        var info = stat()
        return agents.fileSets.contains { $0.neverCarried.contains(path) }
            && lstat(root.appending(path: path).path(percentEncoded: false), &info) == 0
    }

    private static func isFolder(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path(percentEncoded: false), &info) == 0 && (info.st_mode & S_IFMT) == S_IFDIR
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
            var text = Substring(line.trimmingCharacters(in: .whitespaces))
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

    // MARK: - Fingerprints

    /// The note in ``PlainWorkspaceNotes`` of each entry copied: its fingerprint by name.
    static let recordFile = "root-copies.json"
    /// Most files read for one fingerprint: past it the copy counts as changed and stays.
    static let fileLimit = 10_000
    /// Most bytes read for one fingerprint: past it the copy counts as changed and stays.
    static let byteLimit: Int64 = 512 * 1024 * 1024

    /// Notes the fingerprints of the entries `names` of the folder of a workspace without git, beside what is
    /// noted already; an entry too big to read is left out, so it never counts as unchanged.
    ///
    /// - Throws: The error of writing the note.
    static func note(_ names: [String], in workspace: URL) throws {
        guard !names.isEmpty, let file = try PlainWorkspaceNotes.file(recordFile, of: workspace) else { return }
        var record = read(file) ?? [:]
        for name in names {
            record[name] = fingerprint(of: workspace.appending(path: name))
        }
        try JSONEncoder().encode(record).write(to: file, options: .atomic)
    }

    /// Returns the names of the entries noted as copied into the folder of a workspace without git that are
    /// still as they were copied.
    static func unchanged(in workspace: URL) -> [String] {
        guard let notes = PlainWorkspaceNotes.folder(of: workspace),
            let record = read(notes.appending(path: recordFile))
        else { return [] }
        return record.keys.sorted().filter { name in
            fingerprint(of: workspace.appending(path: name)).map { $0 == record[name] } ?? false
        }
    }

    private static func read(_ file: URL) -> [String: String]? {
        guard let data = FileManager.default.contents(atPath: file.path(percentEncoded: false)) else { return nil }
        // A note that does not read proves nothing unchanged: the copies stay.
        return try? JSONDecoder().decode([String: String].self, from: data)
    }

    /// SHA-256 of what is at `url`: each file's bytes, each link's target and each folder's entries, links
    /// not followed; `nil` when it is gone, cannot be read or is past ``fileLimit`` or ``byteLimit``.
    static func fingerprint(of url: URL) -> String? {
        var walk = Walk()
        guard walk.visit(url, as: ""), walk.files <= fileLimit, walk.bytes <= byteLimit else { return nil }
        return walk.hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private struct Walk {
        var hash = SHA256()
        var files = 0
        var bytes: Int64 = 0

        /// Adds `url` at `relative` to the hash; false when something could not be read or a limit is passed.
        mutating func visit(_ url: URL, as relative: String) -> Bool {
            let path = url.path(percentEncoded: false)
            var info = stat()
            guard lstat(path, &info) == 0 else { return false }
            files += 1
            guard files <= PlainRootCopies.fileLimit else { return false }
            switch info.st_mode & S_IFMT {
            case S_IFDIR:
                add("d", relative, "")
                guard let names = try? FileManager.default.contentsOfDirectory(atPath: path) else { return false }
                return names.sorted().filter { $0 != ".DS_Store" }.allSatisfy { name in
                    visit(url.appending(path: name), as: relative + "/" + name)
                }
            case S_IFLNK:
                guard let target = try? FileManager.default.destinationOfSymbolicLink(atPath: path) else {
                    return false
                }
                add("l", relative, target)
                return true
            case S_IFREG:
                bytes += Int64(info.st_size)
                add("f", relative, String(info.st_mode & 0o777))
                return bytes <= PlainRootCopies.byteLimit && addBytes(of: path)
            default:
                add("o", relative, "")
                return true
            }
        }

        /// Adds the bytes of the file at `path`; false when it cannot be read.
        private mutating func addBytes(of path: String) -> Bool {
            guard let handle = FileHandle(forReadingAtPath: path) else { return false }
            defer { try? handle.close() }
            do {
                while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
                    hash.update(data: chunk)
                }
                return true
            } catch {
                return false
            }
        }

        private mutating func add(_ kind: String, _ relative: String, _ detail: String) {
            hash.update(data: Data("\0\(kind)\0\(relative)\0\(detail)\0".utf8))
        }
    }
}
