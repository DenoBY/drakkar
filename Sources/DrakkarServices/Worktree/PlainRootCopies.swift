import CryptoKit
import DrakkarModel
import Foundation

extension PlainRootCopies {
    /// Reads what a workspace takes of `root` on this Mac's disk.
    ///
    /// - Parameters:
    ///   - settings: The root's workspace settings.
    ///   - root: The folder of several repositories.
    ///   - entries: The names on its first level a workspace links unless it takes them
    ///     (``RootFileLinks/linkedNames(root:leaving:agents:)``).
    ///   - agents: The agents whose files are never linked and never carried.
    init(settings: ProjectWorkspaceSettings, root: URL, entries: [String], agents: AgentRegistry) {
        self.init(
            settings: settings,
            entries: entries,
            agents: agents,
            isFolder: { name in
                var info = stat()
                return lstat(root.appending(path: name).path(percentEncoded: false), &info) == 0
                    && (info.st_mode & S_IFMT) == S_IFDIR
            },
            exists: { path in
                var info = stat()
                return lstat(root.appending(path: path).path(percentEncoded: false), &info) == 0
            }
        )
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

    // MARK: - Fingerprints

    /// The note in ``PlainWorkspaceNotes`` of each entry copied: its fingerprint by name.
    static let recordFile = "root-copies.json"
    /// Most files read for one fingerprint: past it the copy counts as changed and stays.
    static let fileLimit = 10_000
    /// Most bytes read for one fingerprint: past it the copy counts as changed and stays.
    static let byteLimit: Int64 = 512 * 1024 * 1024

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
