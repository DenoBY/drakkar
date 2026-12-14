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

/// Both sides of moving a workspace between machines on the host's disk: the source reads, packs, and in the end
/// removes it; the target checks its place, unpacks into a draft, verifies and takes it.
///
/// Every step is written to the move's journal once done (``MoveJournal``), and every step asked again does only
/// what is left of it. The steps of one move run one at a time.
struct WorkspaceMover: Sendable {
    let git: CLIGitClient
    let maker: DiskWorkspaceMaker
    let platform: any HostPlatform
    let folders: MoveFolders
    /// The home folder of the machine, which the moved agent's note names.
    let home: String
    let gates = MoveGates()

    init(maker: DiskWorkspaceMaker, platform: any HostPlatform, folders: MoveFolders, home: String) {
        git = CLIGitClient(runner: platform.processes, trash: { try platform.trash($0) }, log: platform.log)
        self.maker = maker
        self.platform = platform
        self.folders = folders
        self.home = home
    }

    /// Git operations a workspace cannot move in the middle of, by the file each leaves in the git directory.
    static let operations = [
        ("MERGE_HEAD", "merge"), ("rebase-merge", "rebase"), ("rebase-apply", "rebase"),
        ("CHERRY_PICK_HEAD", "cherry-pick"), ("REVERT_HEAD", "revert"), ("BISECT_LOG", "bisect"),
    ]

    // MARK: - Source

    /// How much the workspace at `workspace` would carry and what would stay, before a move: nothing is written.
    ///
    /// - Returns: The estimate of its files, and the workspace's id, whose sessions go too.
    func estimate(workspace: URL, copyLines: [String]) async throws -> (estimate: MoveEstimate, id: UUID) {
        let marker = try await self.marker(of: workspace)
        return (try await MoveSnapshot.estimate(workspace, copyLines: copyLines, git: git), marker.id)
    }

    /// Checks that the workspace at `workspace` can move and reads what it holds.
    func prepare(_ id: UUID, workspace: URL, copyLines: [String]) async throws -> MoveSource {
        try await gates.run(id) {
            if let journal = folders.journal(of: id), journal.step >= .released { throw MoveRefusal.committed }
            let marker = try await self.marker(of: workspace)
            let gitDir = URL(
                filePath: CLIGitClient.trimmed(try await git.git(["rev-parse", "--absolute-git-dir"], in: workspace)),
                directoryHint: .isDirectory
            )
            for (file, name) in Self.operations where Self.exists(gitDir.appending(path: file)) {
                throw MoveRefusal.operationInProgress(name)
            }
            let snapshot = try await MoveSnapshot.read(
                workspace,
                copyLines: copyLines,
                git: git,
                sha256: platform.sha256
            )
            let roots = try await git.git(["rev-list", "--max-parents=0", "HEAD"], in: workspace).stdoutText
            let source = MoveSource(
                workspace: workspace,
                marker: marker,
                roots: roots.split(separator: "\n").map(String.init),
                home: home,
                fingerprint: snapshot.fingerprint,
                left: snapshot.left
            )
            var journal = MoveJournal(id: id, role: .source, step: .prepared, workspace: workspace, source: source)
            journal.copyLines = copyLines
            if let kept = folders.journal(of: id), kept.source == source, kept.role == .source {
                // Asked again with nothing changed: what was packed still holds.
                journal = kept
            } else {
                folders.remove(id)
            }
            try folders.write(journal)
            return source
        }
    }

    /// Packs the workspace: the commits of its branch but those under `known`, its index and the files of its working
    /// copy that are not the commit's.
    func pack(_ id: UUID, known: [String]) async throws -> MovePackage {
        try await gates.run(id) {
            var journal = try self.journal(id, role: .source, atLeast: .prepared)
            // The target checks the bytes by their hash: a pack of the size it was is the pack.
            if let package = journal.package, journal.known == known,
                folders.received(.workspace, of: id) == package.size
            {
                return package
            }
            let workspace = journal.workspace
            let fingerprint = journal.source.fingerprint
            let scratch = try folders.scratch(of: id)
            defer { try? FileManager.default.removeItem(at: scratch) }
            let writer = try MovePackWriter(at: folders.part(.workspace, of: id), sha256: platform.sha256)
            if let bundle = try await bundle(of: fingerprint.branch, in: workspace, without: known, into: scratch) {
                try writer.add(.bundle, file: bundle)
            }
            let index = scratch.appending(path: "index.patch")
            try await git.git(Self.indexDiff + ["--output=\(index.path(percentEncoded: false))"], in: workspace)
            if (try? MovePackage.of(index, sha256: platform.sha256))?.size ?? 0 > 0 {
                try writer.add(.index, file: index)
            }
            for path in fingerprint.files.keys.sorted() {
                try add(path, in: workspace, to: writer)
            }
            for entry in fingerprint.status where Self.isRemovedFromWorkingCopy(entry) {
                try writer.add(.deleted, path: MoveFingerprint.path(ofStatus: entry), bytes: Data())
            }
            let package = writer.finish()
            journal.package = package
            journal.known = known
            journal.step = .packed
            try folders.write(journal)
            return package
        }
    }

    /// The diff of the index against the commit, the same whatever the machine's settings of `diff`.
    static let indexDiff = [
        "diff", "--cached", "--binary", "--full-index", "--no-renames", "--no-ext-diff", "--no-textconv", "--no-color",
        "--src-prefix=a/", "--dst-prefix=b/",
    ]

    /// True for a status entry of a path the working copy removed.
    static func isRemovedFromWorkingCopy(_ entry: String) -> Bool {
        let fields = entry.split(separator: " ", maxSplits: 2)
        return entry.hasPrefix("1 ") && fields.count > 1 && fields[1].last == "D"
    }

    /// Adds the file or link at `path` of `workspace` to the pack.
    private func add(_ path: String, in workspace: URL, to writer: MovePackWriter) throws {
        let url = workspace.appending(path: path)
        var info = stat()
        guard lstat(url.path(percentEncoded: false), &info) == 0 else { return }
        if info.st_mode & S_IFMT == S_IFLNK, let target = DiskFiles.linkDestination(url.path(percentEncoded: false)) {
            try writer.add(.link, path: path, bytes: Data(target.utf8))
        } else if info.st_mode & S_IFMT == S_IFREG {
            try writer.add(.file, path: path, mode: UInt32(info.st_mode) & 0o777, file: url)
        }
    }

    /// Bundles the commits of `branch` the other machine lacks: all but those it has under `known`.
    ///
    /// - Returns: The bundle, `nil` when the other machine has every commit.
    private func bundle(of branch: String, in workspace: URL, without known: [String], into scratch: URL) async throws
        -> URL?
    {
        let present = try await present(known, in: workspace)
        let exclusions = Data(present.map { "^\($0)\n" }.joined().utf8)
        let count = CLIGitClient.trimmed(
            try await git.git(
                ["rev-list", "--count", "--stdin", "refs/heads/\(branch)"],
                in: workspace,
                input: exclusions
            )
        )
        guard count != "0" else { return nil }
        let bundle = scratch.appending(path: "branch.bundle")
        try await git.git(
            ["bundle", "create", "--quiet", bundle.path(percentEncoded: false), "--stdin"],
            in: workspace,
            input: Data("refs/heads/\(branch)\n".utf8) + exclusions,
            timeout: .seconds(600)
        )
        return bundle
    }

    /// The commits and tags of `objects` the repository has.
    private func present(_ objects: [String], in repository: URL) async throws -> [String] {
        guard !objects.isEmpty else { return [] }
        let output = try await git.git(
            ["cat-file", "--batch-check=%(objectname) %(objecttype)"],
            in: repository,
            input: Data(objects.map { $0 + "\n" }.joined().utf8)
        )
        return output.stdoutText.split(separator: "\n").compactMap { line in
            let fields = line.split(separator: " ")
            guard fields.count == 2, fields[1] == "commit" || fields[1] == "tag" else { return nil }
            return String(fields[0])
        }
    }

    /// The bytes of a part from `offset`, written to `stream` as they are read.
    func export(_ id: UUID, part: MovePart, from offset: UInt64, to stream: LiveStream) async {
        let file = folders.part(part, of: id).path(percentEncoded: false)
        let descriptor = open(file, O_RDONLY | O_CLOEXEC)
        guard descriptor >= 0 else {
            // The stream ends short: the client tells the part is not there by its size.
            stream.finish()
            return
        }
        let reader = Descriptor(descriptor)
        guard let start = off_t(exactly: offset), lseek(descriptor, start, SEEK_SET) >= 0 else {
            stream.finish()
            return
        }
        while !Task.isCancelled {
            guard let piece = try? reader.piece(upTo: 1 << 20), !piece.isEmpty else { break }
            do {
                try await stream.write(Array(piece))
            } catch {
                return
            }
        }
        stream.finish()
    }

    /// Checks that the workspace still holds what was packed.
    ///
    /// - Throws: `MoveRefusal.changed` with the paths that changed.
    func recheck(_ id: UUID) async throws {
        try await gates.run(id) {
            let journal = try self.journal(id, role: .source, atLeast: .packed)
            try await unchanged(journal)
        }
    }

    /// Checks that the workspace holds what was packed, and that no folder that stays came into it since.
    ///
    /// - Returns: The folders that stay now.
    /// - Throws: `MoveRefusal.changed` with the paths that changed.
    @discardableResult
    private func unchanged(_ journal: MoveJournal) async throws -> [String] {
        let now = try await MoveSnapshot.read(
            journal.workspace,
            copyLines: journal.copyLines,
            git: git,
            sha256: platform.sha256
        )
        let came = Set(now.left).subtracting(journal.source.left)
        let changed = Set(journal.source.fingerprint.differences(from: now.fingerprint)).union(came)
        guard changed.isEmpty else { throw MoveRefusal.changed(changed.sorted()) }
        return now.left
    }

    /// Removes the workspace the other machine took, as Delete does: its folder to the machine's trash, its
    /// worktree and branch from git.
    func release(_ id: UUID) async throws {
        try await gates.run(id) {
            var journal = try self.journal(id, role: .source, atLeast: .packed)
            guard journal.step < .released else { return }
            let workspace = journal.workspace
            let project = URL(filePath: journal.source.marker.projectRoot, directoryHint: .isDirectory)
            if Self.exists(workspace) {
                let entry = try await gitEntry(of: workspace)
                // What changed after the pack is not on the other machine: the workspace stays with it. Checked
                // last, right before the folder goes.
                let left = try await unchanged(journal)
                try await remove(workspace, entry: entry, of: project, leaving: left)
            }
            let fingerprint = journal.source.fingerprint
            do {
                // Only while it is where it was packed: a commit made on it since stays.
                try await git.git(
                    ["update-ref", "-d", "refs/heads/\(fingerprint.branch)", fingerprint.head],
                    in: project
                )
            } catch {
                // The branch is the other machine's now; one left here holds nothing that is not there.
                platform.log.error("Removing a moved workspace's branch failed", detail: String(describing: error))
            }
            journal.step = .released
            try folders.write(journal)
            try? FileManager.default.removeItem(at: folders.part(.workspace, of: id))
        }
    }

    /// Takes the worktree at `workspace` away: to the trash, from which the user can take it back; where the machine
    /// has none, removed by git, unless folders that did not move are in it.
    private func remove(
        _ workspace: URL,
        entry: (gitDir: URL, common: URL),
        of project: URL,
        leaving left: [String]
    ) async throws {
        let (gitDir, common) = entry
        do {
            try platform.trash(workspace)
        } catch {
            // A Mac keeps what its trash did not take: what Copy did not carry, such as ignored files, is only there.
            guard left.isEmpty, platform.removesWhatTrashRefuses else {
                throw MoveRefusal.notRemoved(FileFailure.text(of: error))
            }
            let path = workspace.path(percentEncoded: false)
            try await git.git(["worktree", "remove", "--force", "--force", path], in: project)
            return
        }
        // The folder went to the trash: its entry in git goes as `git worktree prune` would take it, and only it.
        let worktrees = common.appending(path: "worktrees", directoryHint: .isDirectory).path(percentEncoded: false)
        if gitDir.standardizedFileURL.path(percentEncoded: false).hasPrefix(worktrees) {
            do {
                try FileManager.default.removeItem(at: gitDir)
            } catch {
                // Left, the entry lists a worktree that is gone: `git worktree prune` takes it.
                let detail = "\(gitDir.path(percentEncoded: false)): \(error)"
                platform.log.error("Removing a moved workspace's entry in git failed", detail: detail)
            }
        }
    }

    /// The worktree's own folder in git and the repository's common one.
    private func gitEntry(of workspace: URL) async throws -> (gitDir: URL, common: URL) {
        let gitDir = URL(
            filePath: CLIGitClient.trimmed(try await git.git(["rev-parse", "--absolute-git-dir"], in: workspace)),
            directoryHint: .isDirectory
        )
        return (gitDir, try await git.commonDir(in: workspace).standardizedFileURL)
    }

    // MARK: - Both

    /// Takes back what the move made on this host and forgets it.
    ///
    /// - Throws: `MoveRefusal.committed` once the target took the workspace or the source released it.
    func abort(_ id: UUID) async throws {
        try await gates.run(id) {
            guard let journal = folders.journal(of: id) else {
                folders.remove(id)
                return
            }
            guard journal.step < .committed else { throw MoveRefusal.committed }
            if journal.role == .target { try await takeBack(journal) }
            folders.remove(id)
        }
    }

    /// Forgets a move each side finished.
    func finish(_ id: UUID) async throws {
        try await gates.run(id) {
            guard let journal = folders.journal(of: id) else { return }
            let done: MoveStatus.Step = journal.role == .source ? .released : .committed
            guard journal.step >= done else { throw MoveRefusal.outOfOrder }
            folders.remove(id)
        }
    }

    func status(_ id: UUID) -> MoveStatus? {
        guard let journal = folders.journal(of: id) else { return nil }
        var status = journal.status
        if journal.role == .target {
            for part in MovePart.allCases { status.received[part.rawValue] = folders.received(part, of: id) }
        }
        return status
    }

    func list() -> [MoveStatus] {
        folders.journals().compactMap { status($0.id) }
    }

    /// The marker of the workspace at `workspace`.
    ///
    /// - Throws: `MoveRefusal.notAWorkspace` for a main checkout, a worktree without a marker, an agent's copy or a
    ///   project of a workspace of several repositories.
    private func marker(of workspace: URL) async throws -> DrakkarWorktreeMarker {
        let file: URL
        do {
            file = try await git.gitPath(DrakkarWorktreeMarker.fileName, in: workspace)
        } catch {
            throw MoveRefusal.notAWorkspace
        }
        guard let marker = WorktreeMarkers.read(at: file, log: platform.log), marker.createdBy != .subagent,
            marker.groupID == nil
        else { throw MoveRefusal.notAWorkspace }
        return marker
    }

    func journal(_ id: UUID, role: MoveStatus.Role, atLeast step: MoveStatus.Step) throws -> MoveJournal {
        guard let journal = folders.journal(of: id), journal.role == role else { throw MoveRefusal.unknownMove }
        guard journal.step >= step else { throw MoveRefusal.outOfOrder }
        return journal
    }

    static func exists(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path(percentEncoded: false), &info) == 0
    }
}

/// Lets the steps of one move run one at a time on a host.
actor MoveGates {
    private var gates: [UUID: TurnGate] = [:]

    func run<T: Sendable>(_ id: UUID, _ body: @Sendable () async throws -> T) async throws -> T {
        let gate = gates[id] ?? TurnGate()
        gates[id] = gate
        return try await gate.run(body)
    }
}
