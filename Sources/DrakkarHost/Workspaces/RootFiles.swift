import DrakkarLocalFiles
import DrakkarModel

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

/// What a worktree's gitdir holds for Drakkar, kept for the folder of a workspace of several repositories whose root
/// is no repository: the folder has no gitdir, so the notes live hidden in it and go to the trash and back with it.
enum WorkspaceNotes {
    /// `<folder>/.drakkar-notes` for a folder git does not hold, `nil` for any worktree or checkout.
    static func folder(of workspace: URL) -> URL? {
        var info = stat()
        guard lstat(workspace.appending(path: ".git").path(percentEncoded: false), &info) != 0 else { return nil }
        return workspace.appending(path: PlainRootCopies.notesName, directoryHint: .isDirectory)
    }

    /// `name` in the notes of `workspace`, the folder made first; `nil` for a folder git holds.
    static func file(_ name: String, of workspace: URL) throws -> URL? {
        guard let notes = folder(of: workspace) else { return nil }
        try FileManager.default.createDirectory(at: notes, withIntermediateDirectories: true)
        return notes.appending(path: name)
    }
}

/// The files of a folder of several repositories that no project holds, linked into each workspace's folder.
///
/// The agent reads them where it runs; an edit through a link reaches the root, which is why the edit guard refuses
/// it. The agent files and `.drakkar/` are not linked, nor what the copy list of a root without git takes: each
/// workspace takes its own copy.
enum RootLinks {
    /// Returns the names of the entries of `root` a workspace's folder links to, sorted.
    ///
    /// - Parameters:
    ///   - root: The folder of several repositories.
    ///   - leaving: Folders never linked: every project of the root and the workspace location.
    ///   - agents: The agents whose files are never linked.
    /// - Returns: The names, without git's folder, the agents' files and Drakkar's folder.
    /// - Throws: The error of reading `root`.
    static func linkedNames(root: URL, leaving: [URL], agents: AgentRegistry) throws -> [String] {
        let own = PlainRootCopies.ownNames(agents: agents)
        let names = try FileManager.default.contentsOfDirectory(atPath: root.path(percentEncoded: false))
        let left = leaving.map(WorktreeGroupPath.key)
        return names.sorted().filter { name in
            guard !own.contains(name) else { return false }
            let sourceKey = WorktreeGroupPath.key(root.appending(path: name))
            // A project, the location or a folder holding it: never reached through a link.
            return !left.contains { $0 == sourceKey || $0.hasPrefix(sourceKey) }
        }
    }

    /// Links each of the entries `names` of `root` that `folder` lacks into it, by the same name.
    ///
    /// - Returns: The names that could not be linked, with why.
    static func link(_ names: [String], of root: URL, into folder: URL) -> [FailedCopy] {
        var failures: [FailedCopy] = []
        for name in names {
            let source = root.appending(path: name).path(percentEncoded: false)
            let target = folder.appending(path: name).path(percentEncoded: false)
            // lstat: a dangling link is still there.
            var info = stat()
            guard lstat(target, &info) != 0 else { continue }
            if symlink(source, target) != 0 {
                failures.append(FailedCopy(path: name, reason: ErrorText.of(errno: errno)))
            }
        }
        return failures
    }

    /// Removes the links ``link(_:of:into:)`` made in `folder`, and nothing else.
    ///
    /// - Throws: The error of reading `folder`, or the first of removing a link; the others go all the same.
    static func unlink(root: URL, in folder: URL) throws {
        let path = folder.path(percentEncoded: false)
        var info = stat()
        guard lstat(path, &info) == 0 else { return }
        let names = try FileManager.default.contentsOfDirectory(atPath: path)
        var failure: (any Error)?
        for name in names where isLink(name, in: folder, root: root) {
            do {
                try FileManager.default.removeItem(atPath: folder.appending(path: name).path(percentEncoded: false))
            } catch {
                failure = failure ?? error
            }
        }
        if let failure { throw failure }
    }

    /// Returns true when `name` in `folder` is a link to the entry of `root` named so: one Drakkar made.
    static func isLink(_ name: String, in folder: URL, root: URL) -> Bool {
        guard !name.isEmpty, !name.contains("/"),
            let destination = DiskFiles.linkDestination(folder.appending(path: name).path(percentEncoded: false))
        else { return false }
        return WorktreeGroupPath.key(URL(filePath: destination)) == WorktreeGroupPath.key(root.appending(path: name))
    }

    /// What a workspace takes of a root without git on the host's disk (``PlainRootCopies``).
    static func copies(settings: ProjectWorkspaceSettings, root: URL, entries: [String], agents: AgentRegistry)
        -> PlainRootCopies
    {
        PlainRootCopies(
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
}

/// The fingerprints of the entries the folder of a workspace without git took of its root, in its notes: Delete
/// erases an entry still as it was copied and keeps one edited since.
enum RootCopyNotes {
    /// The note of each entry copied: its fingerprint by name.
    static let recordFile = "root-copies.json"
    /// Most files read for one fingerprint: past it the copy counts as changed and stays.
    static let fileLimit = 10_000
    /// Most bytes read for one fingerprint: past it the copy counts as changed and stays.
    static let byteLimit: Int64 = 512 * 1024 * 1024

    /// Notes the fingerprints of the entries `names` of the folder of a workspace without git, beside what is
    /// noted already; an entry too big to read is left out, so it never counts as unchanged.
    ///
    /// A broken note is set aside first (``VersionedFile/update(from:_:)``).
    ///
    /// - Throws: The error of writing the note, or `VersionedFileError` for a note left as it is.
    static func note(_ names: [String], in workspace: URL, sha256: SHA256Source) throws {
        guard !names.isEmpty, let file = try WorkspaceNotes.file(recordFile, of: workspace) else { return }
        try Self.record(at: file).update(from: [:]) { record throws(VersionedFileError) in
            for name in names {
                record[name] = fingerprint(of: workspace.appending(path: name), sha256: sha256)
            }
        }
    }

    /// Returns the names of the entries noted as copied into the folder of a workspace without git that are still as
    /// they were copied.
    static func unchanged(in workspace: URL, sha256: SHA256Source) -> [String] {
        guard let notes = WorkspaceNotes.folder(of: workspace),
            // A note that does not read proves nothing unchanged: the copies stay.
            let record = Self.record(at: notes.appending(path: recordFile)).read().content
        else { return [] }
        return record.keys.sorted().filter { name in
            fingerprint(of: workspace.appending(path: name), sha256: sha256).map { $0 == record[name] } ?? false
        }
    }

    /// The note at `file`, version 1 which it does not state, one line as `JSONEncoder` writes it.
    static func record(at file: URL) -> VersionedFile<[String: String]> {
        VersionedFile(url: file, versions: RecordVersions.self, stamp: .implied, coding: .compact)
    }

    private enum RecordVersions: Int, DataFileVersions {
        case v1 = 1

        static let kind = DataFileKind.userData

        func upgraded(_ file: JSONValue) -> JSONValue? {
            switch self {
            case .v1: nil
            }
        }
    }

    /// SHA-256 of what is at `url`: each file's bytes, each link's target and each folder's entries, links not
    /// followed; `nil` when it is gone, cannot be read or is past ``fileLimit`` or ``byteLimit``.
    static func fingerprint(of url: URL, sha256: SHA256Source) -> String? {
        var walk = Walk(hash: sha256())
        guard walk.visit(url.path(percentEncoded: false), as: ""), walk.files <= fileLimit, walk.bytes <= byteLimit
        else { return nil }
        return walk.hash.finalizeHex()
    }

    private struct Walk {
        var hash: any SHA256Hashing
        var files = 0
        var bytes: Int64 = 0

        /// Adds `path` at `relative` to the hash; false when something could not be read or a limit is passed.
        mutating func visit(_ path: String, as relative: String) -> Bool {
            var info = stat()
            guard lstat(path, &info) == 0 else { return false }
            files += 1
            guard files <= RootCopyNotes.fileLimit else { return false }
            switch info.st_mode & S_IFMT {
            case S_IFDIR:
                add("d", relative, "")
                guard let names = try? FileManager.default.contentsOfDirectory(atPath: path) else { return false }
                return names.sorted().filter { $0 != ".DS_Store" }.allSatisfy { name in
                    visit(path + "/" + name, as: relative + "/" + name)
                }
            case S_IFLNK:
                guard let target = DiskFiles.linkDestination(path) else { return false }
                add("l", relative, target)
                return true
            case S_IFREG:
                bytes += Int64(info.st_size)
                add("f", relative, String(info.st_mode & 0o777))
                return bytes <= RootCopyNotes.byteLimit && addBytes(of: path)
            default:
                add("o", relative, "")
                return true
            }
        }

        /// Adds the bytes of the file at `path`; false when it cannot be read.
        private mutating func addBytes(of path: String) -> Bool {
            let descriptor = open(path, O_RDONLY)
            guard descriptor >= 0 else { return false }
            defer { close(descriptor) }
            var buffer = [UInt8](repeating: 0, count: 1 << 20)
            while true {
                let count = buffer.withUnsafeMutableBytes { read(descriptor, $0.baseAddress, $0.count) }
                if count < 0, errno == EINTR { continue }
                guard count >= 0 else { return false }
                if count == 0 { return true }
                buffer.withUnsafeBytes { hash.update(UnsafeRawBufferPointer(rebasing: $0[0..<count])) }
            }
        }

        private mutating func add(_ kind: String, _ relative: String, _ detail: String) {
            Array("\0\(kind)\0\(relative)\0\(detail)\0".utf8).withUnsafeBytes { hash.update($0) }
        }
    }
}
