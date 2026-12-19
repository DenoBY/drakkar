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

extension WorkspaceMover {
    /// Checks that the project at `project` takes the workspace `source` describes.
    func check(_ id: UUID, source: MoveSource, project: URL, layout: WorktreeLayout) async throws -> MoveTargetCheck {
        try await gates.run(id) {
            let name = source.marker.name
            guard !name.isEmpty, name != ".", name != "..", !name.contains("/") else {
                throw MoveRefusal.nameTaken(name)
            }
            // The source's words reach git here as arguments: none may read as an option.
            let branch = source.fingerprint.branch
            guard BranchName.isValid(branch) else { throw MoveRefusal.branchTaken(branch) }
            guard Self.isObjectName(source.fingerprint.head), source.roots.allSatisfy(Self.isObjectName) else {
                throw MoveRefusal.otherProject
            }
            let workspace = layout.workspacesFolder(project: project).appending(path: name, directoryHint: .isDirectory)
            var kept = folders.journal(of: id)
            if let journal = kept, journal.role == .target, journal.source != source {
                // The workspace changed on the source since the draft was made: the draft goes, and so does
                // what this move made, so nothing of the old pack can be taken.
                guard journal.step < .committed else { throw MoveRefusal.committed }
                try await takeBack(journal)
                try? FileManager.default.removeItem(at: folders.journalFile(of: id))
                try? FileManager.default.removeItem(at: folders.part(.workspace, of: id))
                kept = nil
            }
            if let kept, kept.role == .target, kept.step > .checked {
                // Its own branch and draft are there by now: the checks were made before them.
                return try await targetCheck(workspace, project: project)
            }
            try await checkPlace(for: source, at: workspace, in: project)
            var journal = MoveJournal(id: id, role: .target, step: .checked, workspace: workspace, source: source)
            journal.project = project
            journal.layout = layout
            if let kept, kept.role == .target, kept.source == source { journal.expected = kept.expected }
            try folders.write(journal)
            return try await targetCheck(workspace, project: project)
        }
    }

    /// Whether `text` is a full object name, as git prints one.
    private static func isObjectName(_ text: String) -> Bool {
        [40, 64].contains(text.count) && text.allSatisfy(\.isHexDigit)
    }

    private func checkPlace(for source: MoveSource, at workspace: URL, in project: URL) async throws {
        var shared = false
        for root in source.roots where !shared {
            shared = try await git.hasCommit(root, in: project)
        }
        guard shared else { throw MoveRefusal.otherProject }
        let name = source.marker.name
        let taken = try await git.worktrees(in: project).contains { $0.path.lastPathComponent == name }
        guard !taken, !Self.exists(workspace) else { throw MoveRefusal.nameTaken(name) }
        let branch = source.fingerprint.branch
        if let tip = try await tip(of: branch, in: project) {
            let checkedOut = try await git.worktrees(in: project).contains { $0.branch == branch }
            guard tip == source.fingerprint.head, !checkedOut else { throw MoveRefusal.branchTaken(branch) }
        }
    }

    private func targetCheck(_ workspace: URL, project: URL) async throws -> MoveTargetCheck {
        let refs = try await git.refObjects(in: project)
        return MoveTargetCheck(
            workspace: workspace,
            known: Array(Set(refs)).sorted(),
            freeBytes: Self.freeBytes(at: workspace)
        )
    }

    /// The commit `branch` points at, `nil` without the branch.
    private func tip(of branch: String, in project: URL) async throws -> String? {
        try await git.revision("refs/heads/\(branch)", in: project)
    }

    /// Takes the bytes of a part as they come, telling on `stream` how many it has; a whole workspace part is
    /// unpacked into the draft.
    func receive(_ id: UUID, _ incoming: MoveUpload, stream: LiveStream) async {
        let line: MoveImportLine
        do {
            line = try await gates.run(id) { try await receive(id, incoming, stream: stream) }
        } catch let refusal as MoveRefusal {
            line = .failed(.move(refusal))
        } catch let error as HostError {
            line = .failed(error)
        } catch let error as GitError {
            line = .failed(.git(error))
        } catch {
            line = .failed(.move(.unpackFailed(ErrorText.of(error))))
        }
        try? await Self.write(line, to: stream)
        stream.finish()
    }

    private func receive(_ id: UUID, _ incoming: MoveUpload, stream: LiveStream) async throws -> MoveImportLine {
        var journal = try self.journal(id, role: .target, atLeast: .checked)
        let part = incoming.part
        let package = incoming.package
        if part == .workspace, journal.step >= .unpacked, journal.expected[part.rawValue] == package { return .done }
        let file = folders.part(part, of: id)
        if journal.expected[part.rawValue] != package {
            // Bytes of another pack: they go, and the part starts anew.
            journal.expected[part.rawValue] = package
            try? FileManager.default.removeItem(at: file)
            try folders.write(journal)
        }
        guard incoming.offset <= folders.received(part, of: id), incoming.offset <= package.size else {
            throw MoveRefusal.outOfOrder
        }
        guard let size = try await take(incoming, into: file, telling: stream), size == package.size else {
            return .received(folders.received(part, of: id))
        }
        guard (try? MovePackage.of(file, sha256: platform.sha256)) == package else {
            try? FileManager.default.removeItem(at: file)
            throw MoveRefusal.damaged
        }
        guard part == .workspace else { return .done }
        try await unpack(&journal)
        return .done
    }

    /// Writes the upload's bytes into `file` from its offset, telling on `stream` how many it has.
    ///
    /// - Returns: The size of the file once the upload ended, `nil` when the client went first: what came stays
    ///   for the next import to go on from.
    private func take(_ incoming: MoveUpload, into file: URL, telling stream: LiveStream) async throws -> UInt64? {
        let descriptor = open(file.path(percentEncoded: false), O_WRONLY | O_CREAT | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw Descriptor.lastError }
        let writer = Descriptor(descriptor)
        let offset = incoming.offset
        guard let start = off_t(exactly: offset) else { throw MoveRefusal.outOfOrder }
        guard ftruncate(descriptor, start) == 0, lseek(descriptor, start, SEEK_SET) >= 0 else {
            throw Descriptor.lastError
        }
        var size = offset
        var told = size
        do {
            for try await chunk in incoming.bytes {
                guard size + UInt64(chunk.bytes.count) <= incoming.package.size else { throw MoveRefusal.damaged }
                try writer.writeAll(Data(chunk.bytes))
                size += UInt64(chunk.bytes.count)
                await incoming.bytes.processed(chunk)
                if size - told >= Self.receivedStep {
                    told = size
                    try? await Self.write(.received(size), to: stream)
                }
                if chunk.flags.contains(.end) { return size }
            }
        } catch is InboundStream.Interruption {
            return nil
        }
        return nil
    }

    /// How many bytes come between two `received` lines.
    static let receivedStep: UInt64 = 1 << 20

    private static func write(_ line: MoveImportLine, to stream: LiveStream) async throws {
        try await stream.write(Array(try RPCCoding.encoder.encode(line)) + [UInt8(ascii: "\n")])
    }

    /// Lays the workspace part out in a draft folder beside the workspaces: the branch, a worktree of it, the index
    /// and the files of the working copy.
    private func unpack(_ journal: inout MoveJournal) async throws {
        guard let project = journal.project, let layout = journal.layout else { throw MoveRefusal.outOfOrder }
        let id = journal.id
        let source = journal.source
        try await removeDraft(of: journal)
        let draft = layout.workspacesFolder(project: project)
            .appending(path: ".drakkar-move-\(id.uuidString.lowercased())", directoryHint: .isDirectory)
            .appending(path: source.marker.name, directoryHint: .isDirectory)
        let scratch = try folders.scratch(of: id)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let reader = try MovePackReader(at: folders.part(.workspace, of: id))
        var made = false
        while let entry = try reader.next() {
            if entry.kind == .bundle {
                let bundle = scratch.appending(path: "branch.bundle")
                try write(entry, of: reader, to: bundle, mode: 0o600)
                try await git.unbundle(bundle, in: project)
                continue
            }
            if !made {
                try await makeDraft(draft, for: &journal)
                made = true
            }
            try await lay(entry, of: reader, into: draft, scratch: scratch)
        }
        if !made { try await makeDraft(draft, for: &journal) }
        journal.step = .unpacked
        try folders.write(journal)
    }

    /// Makes the branch where it is not yet, and the draft worktree on it, locked while it is a draft.
    private func makeDraft(_ draft: URL, for journal: inout MoveJournal) async throws {
        guard let project = journal.project, let layout = journal.layout else { throw MoveRefusal.outOfOrder }
        let branch = journal.source.fingerprint.branch
        let head = journal.source.fingerprint.head
        guard try await git.hasCommit(head, in: project) else {
            throw MoveRefusal.unpackFailed("The commit \(head) did not arrive.")
        }
        if let tip = try await tip(of: branch, in: project) {
            guard tip == head else { throw MoveRefusal.branchTaken(branch) }
        } else {
            try await git.createBranch(branch, at: head, checkout: false, in: project)
            journal.madeBranch = true
        }
        if let root = layout.root { try maker.prepareRoot(root) }
        try FileManager.default.createDirectory(
            at: draft.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        journal.draft = draft
        try folders.write(journal)
        try await git.addLockedWorktree(at: draft, branch: branch, in: project)
    }

    /// Lays one entry of the pack into the draft.
    private func lay(_ entry: MovePackEntry, of reader: MovePackReader, into draft: URL, scratch: URL) async throws {
        switch entry.kind {
        case .bundle:
            return
        case .index:
            let patch = scratch.appending(path: "index.patch")
            try write(entry, of: reader, to: patch, mode: 0o600)
            try await git.applyToIndex(patch, in: draft)
        case .file, .link, .deleted:
            guard let path = entry.path, let target = try Self.place(path, in: draft) else {
                throw MoveRefusal.damaged
            }
            try? FileManager.default.removeItem(at: target)
            switch entry.kind {
            case .file:
                try write(entry, of: reader, to: target, mode: entry.mode ?? 0o644)
            case .link:
                guard let destination = String(bytes: try reader.bytes(of: entry), encoding: .utf8) else {
                    throw MoveRefusal.damaged
                }
                guard symlink(destination, target.path(percentEncoded: false)) == 0 else { throw Descriptor.lastError }
            default:
                _ = try reader.bytes(of: entry)
            }
        }
    }

    /// The file at `path` inside `folder`, its folders made; `nil` for a path that would leave the folder: absolute,
    /// with `..`, or through a link.
    static func place(_ path: String, in folder: URL) throws -> URL? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        // `.git` in any case: a file of the pack must not replace the worktree's link to its repository.
        guard !path.hasPrefix("/"), !parts.isEmpty,
            !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." || $0.lowercased() == ".git" })
        else { return nil }
        var current = folder
        for part in parts.dropLast() {
            current = current.appending(path: String(part), directoryHint: .isDirectory)
            var info = stat()
            if lstat(current.path(percentEncoded: false), &info) == 0 {
                guard info.st_mode & S_IFMT == S_IFDIR else { return nil }
            } else {
                try FileManager.default.createDirectory(at: current, withIntermediateDirectories: false)
            }
        }
        return current.appending(path: String(parts.last ?? ""), directoryHint: .notDirectory)
    }

    private func write(_ entry: MovePackEntry, of reader: MovePackReader, to file: URL, mode: UInt32) throws {
        let descriptor = open(
            file.path(percentEncoded: false),
            O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW,
            0o600
        )
        guard descriptor >= 0 else { throw Descriptor.lastError }
        let writer = Descriptor(descriptor)
        try reader.copy(entry, to: writer)
        // The permission bits only: no setuid, setgid or sticky bit comes from the other machine.
        guard fchmod(descriptor, mode_t(mode & 0o777)) == 0 else { throw Descriptor.lastError }
    }

    /// Checks that the draft holds what the workspace held on the machine it left.
    ///
    /// - Throws: `MoveRefusal.mismatch` with the paths that differ.
    func verify(_ id: UUID) async throws {
        try await gates.run(id) {
            var journal = try self.journal(id, role: .target, atLeast: .unpacked)
            guard journal.step < .verified else { return }
            guard let draft = journal.draft else { throw MoveRefusal.outOfOrder }
            let expected = journal.source.fingerprint
            let found = try await MoveSnapshot.read(
                draft,
                paths: expected.files.keys,
                git: git,
                sha256: platform.sha256
            )
            let differ = expected.differences(from: found)
            guard differ.isEmpty else { throw MoveRefusal.mismatch(differ) }
            journal.step = .verified
            try folders.write(journal)
        }
    }

    /// Makes the draft the workspace: moved to its place, with its marker of the same id and ports of this machine.
    func commit(_ id: UUID, from: String, to: String) async throws -> MoveArrival {
        try await gates.run(id) {
            var journal = try self.journal(id, role: .target, atLeast: .verified)
            if let arrival = journal.arrival, journal.step >= .committed {
                note(of: &journal, arrival: arrival, from: from, to: to)
                return arrival
            }
            guard journal.draft != nil, journal.project != nil, journal.layout != nil else {
                throw MoveRefusal.outOfOrder
            }
            if journal.placing != true || journal.from != from || journal.to != to {
                journal.placing = true
                journal.from = from
                journal.to = to
                try folders.write(journal)
            }
            let arrival = try await take(&journal)
            note(of: &journal, arrival: arrival, from: from, to: to)
            return arrival
        }
    }

    /// Makes the draft the workspace, wherever a commit cut short got it to, and writes the move committed.
    private func take(_ journal: inout MoveJournal) async throws -> MoveArrival {
        guard let draft = journal.draft, let project = journal.project, let layout = journal.layout else {
            throw MoveRefusal.outOfOrder
        }
        let workspace = journal.workspace
        let source = journal.source
        let arrival = try await maker.addGate.run {
            try await place(draft, at: workspace, of: source, in: project, layout: layout)
        }
        journal.arrival = arrival
        journal.step = .committed
        try folders.write(journal)
        for part in MovePart.allCases { try? FileManager.default.removeItem(at: folders.part(part, of: journal.id)) }
        return arrival
    }

    /// Keeps the note of the move for the agents of the sessions it laid here, once: their conversations name the
    /// paths of the machine they left.
    ///
    /// A note the disk did not take goes to the log and is tried again by the next commit asked: the workspace is
    /// here all the same.
    private func note(of journal: inout MoveJournal, arrival: MoveArrival, from: String, to: String) {
        guard journal.noted != true else { return }
        let text = MoveNote.text(
            from: from,
            to: to,
            path: arrival.workspace.path.path(percentEncoded: false),
            oldPath: arrival.source.workspace.path(percentEncoded: false),
            oldHome: arrival.source.home
        )
        do {
            try folders.notes.write(text, for: sessions.sessions(laidBy: journal.id))
            journal.noted = true
            try folders.write(journal)
        } catch {
            platform.log.error("The note of a move was not kept for its sessions", detail: String(describing: error))
        }
    }

    private func place(
        _ draft: URL,
        at workspace: URL,
        of source: MoveSource,
        in project: URL,
        layout: WorktreeLayout
    ) async throws -> MoveArrival {
        if Self.exists(draft) {
            guard !Self.exists(workspace) else { throw MoveRefusal.nameTaken(source.marker.name) }
            try await git.unlockWorktreeIfLocked(at: draft, in: project)
            try await git.moveWorktree(at: draft, to: workspace, in: project)
            try? FileManager.default.removeItem(at: draft.deletingLastPathComponent())
        }
        maker.numbers.raise(to: source.marker.name, in: layout.workspacesFolder(project: project))
        var marker = source.marker
        marker.projectRoot = maker.resolvedPath(project)
        // Paths of the machine it left name nothing here: Merge goes into the parent's branch from the main checkout.
        marker.parent = nil
        marker.root = nil
        marker.instance = nil
        marker.cameBackFromTrash = false
        let file = try await git.gitPath(DrakkarWorktreeMarker.fileName, in: workspace)
        // A commit asked again keeps the ports its first run gave.
        var ports = WorktreeMarkers.read(at: file, log: platform.log)?.ports
        if ports == nil { ports = await maker.allocatePorts(for: [project], layout: layout) }
        marker.ports = ports
        try await maker.markers.write(marker, to: file)
        let arrival = Workspace(
            name: source.marker.name,
            path: workspace,
            branch: source.fingerprint.branch,
            isMain: false
        )
        return MoveArrival(workspace: arrival, id: marker.id, ports: ports, source: source)
    }

    /// Takes back what the target made: its draft, wherever the commit got it to, and the branch it made.
    ///
    /// A draft a commit cut short placed is the workspace there: when it, or a session laid for it, holds work done
    /// since, the move is taken on instead, its commit done.
    ///
    /// - Throws: `MoveRefusal.committed` once the move was taken on so.
    func takeBack(_ journal: MoveJournal) async throws {
        if try await holdsWork(journal) { try await takeOn(journal) }
        try await removeDraft(of: journal)
        try await removePlaced(journal)
        if journal.madeBranch, let project = journal.project {
            let branch = journal.source.fingerprint.branch
            do {
                try await git.deleteBranch(branch, force: true, in: project)
            } catch GitError.commandFailed(_, 1, _, let output) {
                platform.log.error("Removing a move's branch failed", detail: "\(branch): \(output)")
            }
        }
    }

    /// True when a commit cut short placed the draft at the workspace's place, and it or the sessions laid for it
    /// changed since: what is not on the machine the workspace leaves would go with them.
    private func holdsWork(_ journal: MoveJournal) async throws -> Bool {
        guard journal.placing == true, let project = journal.project else { return false }
        let workspace = PathKey.normalized(journal.workspace)
        guard try await git.worktrees(in: project).contains(where: { PathKey.normalized($0.path) == workspace }) else {
            return false
        }
        return try await changedSincePacked(journal)
    }

    /// True when the draft placed at the workspace's place, or a session laid for it, changed since it was packed.
    private func changedSincePacked(_ journal: MoveJournal) async throws -> Bool {
        if !sessions.changed(laidBy: journal.id).isEmpty { return true }
        let changes = try await MoveSnapshot.changes(
            in: journal.workspace,
            since: journal.source.fingerprint,
            git: git,
            sha256: platform.sha256
        )
        return !changes.isEmpty
    }

    /// Finishes the commit cut short whose placed draft holds work, as ``commit(_:from:to:)`` would.
    ///
    /// - Throws: `MoveRefusal.committed` once done.
    private func takeOn(_ journal: MoveJournal) async throws {
        var journal = journal
        let arrival = try await take(&journal)
        if let from = journal.from, let to = journal.to { note(of: &journal, arrival: arrival, from: from, to: to) }
        throw MoveRefusal.committed
    }

    /// Removes the draft a commit cut short moved to the workspace's place: the worktree there on the move's branch,
    /// which no other can have checked out.
    private func removePlaced(_ journal: MoveJournal) async throws {
        guard journal.placing == true, let project = journal.project else { return }
        let workspace = PathKey.normalized(journal.workspace)
        let branch = journal.source.fingerprint.branch
        let placed = try await git.worktrees(in: project).contains {
            PathKey.normalized($0.path) == workspace && $0.branch == branch
        }
        guard placed else { return }
        try await git.unlockWorktreeIfLocked(at: journal.workspace, in: project)
        // The agent may have written there since ``holdsWork(_:)`` read it: read again last, right before it goes.
        if try await changedSincePacked(journal) { try await takeOn(journal) }
        try await git.removeWorktree(at: journal.workspace, force: .locked, in: project)
    }

    private func removeDraft(of journal: MoveJournal) async throws {
        guard let draft = journal.draft, let project = journal.project else { return }
        if Self.exists(draft) {
            try await git.unlockWorktreeIfLocked(at: draft, in: project)
            try await git.removeWorktree(at: draft, force: .locked, in: project)
        } else {
            // git removes no worktree whose folder is gone, and pruning would take others' too: only its entry goes.
            let common = try await git.commonDir(in: project)
            if let entry = Self.entry(of: draft, in: common) { try FileManager.default.removeItem(at: entry) }
        }
        try? FileManager.default.removeItem(at: draft.deletingLastPathComponent())
    }

    /// The folder of git's entry for the worktree at `folder`, found by the `gitdir` file that names it.
    static func entry(of folder: URL, in common: URL) -> URL? {
        let worktrees = common.appending(path: "worktrees", directoryHint: .isDirectory)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: worktrees.path(percentEncoded: false))) ?? []
        let expected = folder.appending(path: ".git").standardizedFileURL.path(percentEncoded: false)
        return names.map { worktrees.appending(path: $0, directoryHint: .isDirectory) }.first { entry in
            guard let data = try? Data(contentsOf: entry.appending(path: "gitdir")) else { return false }
            let named = (String(bytes: data, encoding: .utf8) ?? "").trimming(.whitespacesAndNewlines)
            return URL(filePath: named).standardizedFileURL.path(percentEncoded: false) == expected
        }
    }

    /// The bytes free on the disk of `folder`, or of the nearest folder above it that is there.
    static func freeBytes(at folder: URL) -> Int64? {
        var path = folder.path(percentEncoded: false)
        while !path.isEmpty {
            var info = statvfs()
            if statvfs(path, &info) == 0 { return Int64(info.f_bavail) * Int64(info.f_frsize) }
            guard let slash = path.dropLast().lastIndex(of: "/") else { return nil }
            path = slash == path.startIndex ? "/" : String(path[..<slash])
        }
        return nil
    }
}
