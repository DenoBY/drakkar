import DrakkarModel
import DrakkarProtocol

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

/// What a workspace holds, read for a move: its ``MoveFingerprint`` and the folders it leaves behind.
struct MoveSnapshot: Sendable {
    var fingerprint: MoveFingerprint
    /// Folders git does not track that are repositories of their own.
    var left: [String]

    /// Reads the workspace at `workspace` as it is now on the machine it leaves: every file git does not track but
    /// ignores, and the files of `copyLines` git ignores.
    ///
    /// - Throws: `MoveRefusal` for a workspace that cannot move as it is, `GitError` when git fails.
    static func read(
        _ workspace: URL,
        copyLines: [String],
        git: CLIGitClient,
        sha256: SHA256Source
    ) async throws -> MoveSnapshot {
        let (head, branch) = try await commit(of: workspace, git: git)
        let found = try await carried(in: workspace, copyLines: copyLines, git: git)
        var files: [String: String] = [:]
        for path in found.files {
            if let entry = try fileEntry(workspace.appending(path: path), sha256: sha256) { files[path] = entry }
        }
        return MoveSnapshot(
            fingerprint: MoveFingerprint(
                head: head,
                branch: branch,
                status: found.entries.filter { !$0.hasPrefix("?") }.sorted(),
                files: files
            ),
            left: found.left
        )
    }

    /// How many bytes the files of the workspace at `workspace` that a move carries hold now, and the folders it
    /// leaves behind, as ``read(_:copyLines:git:sha256:)`` finds them: nothing hashed, nothing written.
    ///
    /// - Throws: `MoveRefusal` for a workspace that cannot move as it is, `GitError` when git fails.
    static func estimate(_ workspace: URL, copyLines: [String], git: CLIGitClient) async throws -> MoveEstimate {
        _ = try await commit(of: workspace, git: git)
        let found = try await carried(in: workspace, copyLines: copyLines, git: git)
        var bytes: UInt64 = 0
        for path in found.files {
            var info = stat()
            guard lstat(workspace.appending(path: path).path(percentEncoded: false), &info) == 0 else { continue }
            bytes += UInt64(max(info.st_size, 0))
        }
        return MoveEstimate(bytes: bytes, left: found.left)
    }

    /// What a move of a workspace carries and leaves, as its status tells.
    private struct Carried {
        /// The entries of its status.
        var entries: [String]
        /// The paths of the files that go whole.
        var files: [String]
        /// The folders that stay.
        var left: [String]
    }

    /// The status entries of the workspace, the paths of the files a move carries and the folders it leaves.
    private static func carried(in workspace: URL, copyLines: [String], git: CLIGitClient) async throws -> Carried {
        let entries = try await statusEntries(of: workspace, git: git)
        if let conflict = entries.first(where: { $0.hasPrefix("u ") }) {
            throw MoveRefusal.operationInProgress("conflict in \(MoveFingerprint.path(ofStatus: conflict))")
        }
        var left: [String] = []
        var carried: [String] = []
        for entry in entries {
            switch entry.first {
            case "1":
                let fields = entry.split(separator: " ", maxSplits: 2)
                // Y, the working copy against the index: a path changed there goes whole, one removed goes as such.
                if fields.count > 1, fields[1].count == 2, fields[1].last != ".", fields[1].last != "D" {
                    carried.append(MoveFingerprint.path(ofStatus: entry))
                }
            case "?":
                let path = MoveFingerprint.path(ofStatus: entry)
                if path.hasSuffix("/") { left.append(path) } else { carried.append(path) }
            default:
                continue
            }
        }
        let copies = try await copyFiles(of: copyLines, in: workspace, leaving: Set(carried), git: git)
        left += copies.left
        return Carried(entries: entries, files: carried + copies.files, left: left.sorted())
    }

    /// Reads the copy at `workspace` on the machine the workspace moves to: its commit, what git tells of the
    /// paths it tracks, and the files at `paths`.
    static func read(
        _ workspace: URL,
        paths: some Sequence<String>,
        git: CLIGitClient,
        sha256: SHA256Source
    ) async throws -> MoveFingerprint {
        let (head, branch) = try await commit(of: workspace, git: git)
        let entries = try await statusEntries(of: workspace, git: git)
        var files: [String: String] = [:]
        for path in paths {
            if let entry = try? fileEntry(workspace.appending(path: path), sha256: sha256) { files[path] = entry }
        }
        return MoveFingerprint(
            head: head,
            branch: branch,
            status: entries.filter { !$0.hasPrefix("?") }.sorted(),
            files: files
        )
    }

    /// What the copy at `workspace` on the machine the workspace moved to holds that `expected` does not: the
    /// paths that differ, as ``read(_:paths:git:sha256:)`` reads them, and the files git does not track that did not
    /// come with the move.
    static func changes(
        in workspace: URL,
        since expected: MoveFingerprint,
        git: CLIGitClient,
        sha256: SHA256Source
    ) async throws -> [String] {
        let found = try await read(workspace, paths: expected.files.keys, git: git, sha256: sha256)
        let came = try await statusEntries(of: workspace, git: git).filter { $0.hasPrefix("? ") }
            .map(MoveFingerprint.path(ofStatus:))
            .filter { expected.files[$0] == nil }
        return Set(expected.differences(from: found) + came).sorted()
    }

    /// The commit and the branch checked out in `workspace`.
    ///
    /// - Throws: `MoveRefusal.detachedHead` without a branch.
    static func commit(of workspace: URL, git: CLIGitClient) async throws -> (head: String, branch: String) {
        let head = try await git.headCommit(in: workspace)
        guard let branch = try await git.currentBranch(in: workspace) else { throw MoveRefusal.detachedHead }
        return (head, branch)
    }

    /// The entries of the status a fingerprint keeps, ignored paths left out.
    static func statusEntries(of workspace: URL, git: CLIGitClient) async throws -> [String] {
        try await git.statusRecords(in: workspace).map { entry in
            // A name git cannot tell in UTF-8 would not come along, and its file would be lost with the workspace.
            guard let text = String(bytes: entry, encoding: .utf8) else { throw MoveRefusal.unreadableName }
            return text
        }
        .filter { !$0.hasPrefix("#") }
    }

    /// The files of `lines` git ignores in `workspace`, folders read through, and the folders among them that are
    /// repositories of their own; `leaving` is carried already.
    private static func copyFiles(
        of lines: [String],
        in workspace: URL,
        leaving: Set<String>,
        git: CLIGitClient
    ) async throws -> (files: [String], left: [String]) {
        guard !lines.isEmpty else { return ([], []) }
        var files: [String] = []
        var left: [String] = []
        for path in try await git.untrackedPaths(matching: lines, in: workspace) where !leaving.contains(path) {
            guard path.hasSuffix("/") else {
                files.append(path)
                continue
            }
            walk(String(path.dropLast()), in: workspace, files: &files, left: &left)
        }
        return (files.filter { !leaving.contains($0) }, left)
    }

    /// Adds the files under `folder` to `files`, and the repositories of their own under it to `left`.
    private static func walk(_ folder: String, in workspace: URL, files: inout [String], left: inout [String]) {
        let url = workspace.appending(path: folder, directoryHint: .isDirectory)
        guard !NestedRepositories.holdsRepository(atPath: url.path(percentEncoded: false)) else {
            left.append(folder + "/")
            return
        }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: url.path(percentEncoded: false))) ?? []
        for name in names.sorted() {
            let path = folder + "/" + name
            var info = stat()
            guard lstat(workspace.appending(path: path).path(percentEncoded: false), &info) == 0 else { continue }
            if info.st_mode & S_IFMT == S_IFDIR {
                walk(path, in: workspace, files: &files, left: &left)
            } else {
                files.append(path)
            }
        }
    }

    /// What ``MoveFingerprint`` keeps of the file or link at `url`, hashed by `sha256`, the machine's fastest; `nil`
    /// for anything else, or nothing there.
    static func fileEntry(_ url: URL, sha256: SHA256Source) throws -> String? {
        let path = url.path(percentEncoded: false)
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        switch info.st_mode & S_IFMT {
        case S_IFLNK:
            guard let target = DiskFiles.linkDestination(path) else { return nil }
            var hasher = sha256()
            Array(target.utf8).withUnsafeBytes { hasher.update($0) }
            return MoveFingerprint.entry(executable: false, link: true, sha256: hasher.finalizeHex())
        case S_IFREG:
            let descriptor = open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
            guard descriptor >= 0 else { throw Descriptor.lastError }
            let file = Descriptor(descriptor)
            var hasher = sha256()
            while true {
                let piece = try file.piece(upTo: 1 << 20)
                if piece.isEmpty { break }
                piece.withUnsafeBytes { hasher.update($0) }
            }
            return MoveFingerprint.entry(
                executable: info.st_mode & S_IXUSR != 0,
                link: false,
                sha256: hasher.finalizeHex()
            )
        default:
            return nil
        }
    }
}
