import DrakkarLocalFiles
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

/// The sessions of Claude Code that move with a workspace: `<id>.jsonl` and the folder `<id>/` beside it, moved
/// whole and never rewritten.
///
/// On the machine the workspace leaves they are packed into the move's ``MovePart/sessions`` part, which keeps
/// them outside Claude Code's folder until the move is done, and removed once the other machine took them. On the
/// machine it moves to they go into the folder Claude Code reads for the workspace, so `--resume <transcript>` and
/// the user's own `claude --resume` find them.
struct SessionMover: AgentSessionMoving {
    let home: ClaudeFolders
    let folders: MoveFolders
    let gates: MoveGates
    let platform: any HostPlatform
    /// True on a server, whose agents keep their sessions in a folder named after the workspace's id
    /// (``ProjectFolderName/workspace(_:)``), false where Claude Code names the folder after the workspace's path.
    let byWorkspaceID: Bool
    /// The sessions whose agents run now.
    let running: @Sendable () async -> [AgentPresence]

    /// What a host keeps of the sessions of a move, beside its journal.
    struct Record: Codable, Hashable, Sendable {
        var role: MoveStatus.Role
        /// Every file it took or laid, by its path on the host, with what ``MoveSnapshot/fileEntry(_:)`` read of it.
        var files: [String: String]
        var sessions: [String]
        var transcripts: [String: URL] = [:]
        /// What the target was asked to lay, by path in the agent's folder: an import of other files lays anew.
        var asked: [String: String] = [:]
    }

    private static func recordFile(of move: UUID, in folders: MoveFolders) -> URL {
        folders.folder(of: move).appending(path: "sessions.json", directoryHint: .notDirectory)
    }

    private func recordFile(of move: UUID) -> URL {
        Self.recordFile(of: move, in: folders)
    }

    /// The record, version 1 which it does not state, one line as `JSONEncoder` writes it.
    static func storedRecord(of move: UUID, in folders: MoveFolders) -> VersionedFile<Record> {
        VersionedFile(
            url: recordFile(of: move, in: folders),
            versions: RecordVersions.self,
            stamp: .implied,
            coding: .compact
        )
    }

    private enum RecordVersions: Int, DataFileVersions {
        case v1 = 1

        static let kind = DataFileKind.cache

        func upgraded(_ file: JSONValue) -> JSONValue? {
            switch self {
            case .v1: nil
            }
        }
    }

    private static func record(of move: UUID, in folders: MoveFolders) -> Record? {
        storedRecord(of: move, in: folders).read().content
    }

    private func record(of move: UUID) -> Record? {
        Self.record(of: move, in: folders)
    }

    /// The sessions the move laid on this machine, the one the workspace moves to.
    static func sessions(laidBy move: UUID, in folders: MoveFolders) -> [String] {
        guard let record = record(of: move, in: folders), record.role == .target else { return [] }
        return record.sessions
    }

    private func write(_ record: Record, of move: UUID) throws {
        try folders.make(move)
        try Self.storedRecord(of: move, in: folders).write(record)
    }

    // MARK: - Export

    /// Packs the sessions that ran in the workspace at `workspace`.
    ///
    /// - Throws: `MoveRefusal.sessionRunning` while the agent of one of them runs.
    func export(_ move: UUID, workspace: URL, workspaceID: UUID) async throws -> SessionsExport {
        try await gates.run(move) {
            let found = sessionFiles(of: workspace, workspaceID: workspaceID)
            let ids = Set(found.keys.compactMap(Self.session(ofTranscript:)))
            if let running = await running().first(where: { ids.contains($0.sessionID) }) {
                throw MoveRefusal.sessionRunning(running.sessionID)
            }
            var files: [String: String] = [:]
            var taken: [String: String] = [:]
            for (path, file) in found {
                guard let entry = try MoveSnapshot.fileEntry(file, sha256: platform.sha256) else { continue }
                files[path] = entry
                taken[file.path(percentEncoded: false)] = entry
            }
            let pack = folders.part(.sessions, of: move)
            guard !files.isEmpty else {
                try? FileManager.default.removeItem(at: pack)
                try write(Record(role: .source, files: [:], sessions: []), of: move)
                return SessionsExport(sessions: [], files: [:], package: nil)
            }
            let record = Record(role: .source, files: taken, sessions: ids.sorted())
            if self.record(of: move) == record, let package = try? MovePackage.of(pack, sha256: platform.sha256) {
                return SessionsExport(sessions: record.sessions, files: files, package: package)
            }
            try folders.make(move)
            let writer = try MovePackWriter(at: pack, sha256: platform.sha256)
            for path in found.keys.sorted() {
                guard let file = found[path], files[path] != nil else { continue }
                var info = stat()
                guard lstat(file.path(percentEncoded: false), &info) == 0 else { continue }
                try writer.add(.file, path: path, mode: UInt32(info.st_mode) & 0o777, file: file)
            }
            let package = writer.finish()
            try write(record, of: move)
            return SessionsExport(sessions: record.sessions, files: files, package: package)
        }
    }

    /// How many bytes the sessions that ran in the workspace at `workspace` hold: what a move of it carries of them.
    func size(of workspace: URL, workspaceID: UUID) -> UInt64 {
        sessionFiles(of: workspace, workspaceID: workspaceID).values.reduce(0) { total, file in
            var info = stat()
            guard lstat(file.path(percentEncoded: false), &info) == 0 else { return total }
            return total + UInt64(max(info.st_size, 0))
        }
    }

    /// The files of the sessions that ran in the workspace, by their path in its folder of Claude Code: each
    /// transcript, and every file in the folder of its id.
    private func sessionFiles(of workspace: URL, workspaceID: UUID) -> [String: URL] {
        var folders = home.projectFolders(for: workspace)
        folders.append(
            home.projects.appending(path: ProjectFolderName.workspace(workspaceID), directoryHint: .isDirectory)
        )
        var files: [String: URL] = [:]
        var seen: Set<String> = []
        for folder in folders {
            let real = PathKey.real(folder)
            guard seen.insert(real).inserted else { continue }
            let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []
            for name in names.sorted() where name.hasSuffix(".jsonl") && files[name] == nil {
                files[name] = folder.appending(path: name, directoryHint: .notDirectory)
                let id = String(name.dropLast(".jsonl".count))
                Self.walk(id, in: folder, into: &files)
            }
        }
        return files
    }

    /// Adds the files under `path` of `folder` to `files`.
    private static func walk(_ path: String, in folder: URL, into files: inout [String: URL]) {
        let url = folder.appending(path: path, directoryHint: .isDirectory)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: url.path(percentEncoded: false))) ?? []
        for name in names {
            let inner = path + "/" + name
            var info = stat()
            guard lstat(folder.appending(path: inner).path(percentEncoded: false), &info) == 0 else { continue }
            if info.st_mode & S_IFMT == S_IFDIR {
                walk(inner, in: folder, into: &files)
            } else if info.st_mode & S_IFMT == S_IFREG {
                files[inner] = folder.appending(path: inner, directoryHint: .notDirectory)
            }
        }
    }

    /// The session of a transcript's path in the folder, `nil` for any other file.
    static func session(ofTranscript path: String) -> String? {
        guard !path.contains("/"), path.hasSuffix(".jsonl") else { return nil }
        return String(path.dropLast(".jsonl".count))
    }

    // MARK: - Import

    /// Lays the move's sessions into the folder Claude Code reads for the workspace that will be at `workspace`.
    ///
    /// - Throws: `MoveRefusal.sessionTaken` when the machine has a session of one of their ids already,
    ///   `MoveRefusal.mismatch` when a file does not hash as `files` says.
    func `import`(_ move: UUID, workspace: URL, workspaceID: UUID, files: [String: String]) async throws
        -> SessionsImport
    {
        try await gates.run(move) {
            if let record = record(of: move), record.role == .target {
                // Asked again once the workspace was taken, or with the same files: what was laid holds.
                if files.isEmpty || record.asked == files, !record.transcripts.isEmpty || files.isEmpty {
                    return SessionsImport(transcripts: record.transcripts)
                }
                // Asked with other files, as after the workspace changed on the source: what this move laid goes.
                Self.remove(laid: record)
                try? FileManager.default.removeItem(at: recordFile(of: move))
            }
            guard !files.isEmpty else {
                try write(Record(role: .target, files: [:], sessions: []), of: move)
                return SessionsImport(transcripts: [:])
            }
            let folder =
                byWorkspaceID
                ? home.projects.appending(path: ProjectFolderName.workspace(workspaceID), directoryHint: .isDirectory)
                : home.projectFolders(for: workspace)[0]
            let sessions = files.keys.compactMap(Self.session(ofTranscript:)).sorted()
            for session in sessions where hasTranscript(session) { throw MoveRefusal.sessionTaken(session) }
            var record = Record(role: .target, files: [:], sessions: sessions, asked: files)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let reader = try MovePackReader(at: folders.part(.sessions, of: move))
            while let entry = try reader.next() {
                guard entry.kind == .file, let path = entry.path, let file = try WorkspaceMover.place(path, in: folder)
                else { throw MoveRefusal.damaged }
                // Opened before it is recorded: a file that was there is not this move's to take back.
                let writer = try Self.create(file)
                record.files[file.path(percentEncoded: false)] = files[path] ?? ""
                try write(record, of: move)
                try Self.lay(entry, of: reader, into: writer)
                guard try MoveSnapshot.fileEntry(file, sha256: platform.sha256) == files[path] else {
                    throw MoveRefusal.mismatch([path])
                }
            }
            for session in sessions {
                record.transcripts[session] = folder.appending(path: "\(session).jsonl", directoryHint: .notDirectory)
            }
            try write(record, of: move)
            return SessionsImport(transcripts: record.transcripts)
        }
    }

    /// True when a transcript of `session` is in any folder of Claude Code's projects.
    private func hasTranscript(_ session: String) -> Bool {
        let projects = home.projects.path(percentEncoded: false)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: projects)) ?? []
        return names.contains { WorkspaceMover.exists(home.projects.appending(path: "\($0)/\(session).jsonl")) }
    }

    /// Makes the file at `file`, which must not be there yet.
    private static func create(_ file: URL) throws -> Descriptor {
        let descriptor = open(
            file.path(percentEncoded: false),
            O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW,
            0o600
        )
        guard descriptor >= 0 else { throw Descriptor.lastError }
        return Descriptor(descriptor)
    }

    private static func lay(_ entry: MovePackEntry, of reader: MovePackReader, into writer: Descriptor) throws {
        try reader.copy(entry, to: writer)
        guard fchmod(writer.descriptor, mode_t((entry.mode ?? 0o600) & 0o777)) == 0 else {
            throw Descriptor.lastError
        }
    }

    // MARK: - Release and abort

    /// Removes the sessions the other machine took, and the pack that kept them.
    ///
    /// - Throws: `MoveRefusal.changed` with the files that changed since they were packed: they stay.
    func release(_ move: UUID) async throws {
        try await gates.run(move) {
            guard var record = record(of: move), record.role == .source else { return }
            // A file a session wrote after the pack is not on the other machine.
            let changed = Self.changes(of: record, sha256: platform.sha256)
            guard changed.isEmpty else { throw MoveRefusal.changed(changed) }
            // Each session goes whole, its transcript and its folder, as the user would find it in the trash.
            let sessions = Set(record.sessions)
            for path in record.files.keys.sorted() {
                let file = URL(filePath: path)
                guard let session = Self.session(ofTranscript: file.lastPathComponent), sessions.contains(session)
                else {
                    continue
                }
                try remove(file.deletingPathExtension())
                try remove(file)
            }
            record.files = [:]
            try write(record, of: move)
            try? FileManager.default.removeItem(at: folders.part(.sessions, of: move))
            // A note of an earlier move here is for an agent that no longer runs here.
            folders.notes.remove(record.sessions)
        }
    }

    /// The files of `record` that changed since they were packed or laid, and those a session wrote beside them
    /// since: its agent went on with it.
    private static func changes(of record: Record, sha256: SHA256Source) -> [String] {
        var changed = record.files.filter { path, entry in
            WorkspaceMover.exists(URL(filePath: path))
                && (try? MoveSnapshot.fileEntry(URL(filePath: path), sha256: sha256)) != entry
        }
        .map(\.key)
        for path in record.files.keys {
            let file = URL(filePath: path)
            guard let session = session(ofTranscript: file.lastPathComponent) else { continue }
            var inside: [String: URL] = [:]
            walk(session, in: file.deletingLastPathComponent(), into: &inside)
            changed += inside.values.map { $0.path(percentEncoded: false) }.filter { record.files[$0] == nil }
        }
        return changed.sorted()
    }

    /// The files of the sessions `move` laid on this machine, the one the workspace moves to, that changed since.
    static func changed(laidBy move: UUID, in folders: MoveFolders, sha256: SHA256Source) -> [String] {
        guard let record = record(of: move, in: folders), record.role == .target else { return [] }
        return changes(of: record, sha256: sha256)
    }

    /// Removes the files `move` laid on this machine, the one the workspace moves to, as an abort does.
    static func takeBack(laidBy move: UUID, in folders: MoveFolders) {
        guard let record = record(of: move, in: folders), record.role == .target else { return }
        remove(laid: record)
    }

    /// Takes back what `export` or `import` did: the pack, and on the machine the workspace moves to the files laid.
    ///
    /// From the target's commit on, the files laid go back with the workspace or stay with it: the abort of the
    /// workspace's move decides (``WorkspaceMover/abort(_:)``).
    ///
    /// - Throws: `MoveRefusal.committed` once the target took the workspace or the source released it: the
    ///   sessions are the workspace's there.
    func abort(_ move: UUID) async throws {
        try await gates.run(move) {
            if let journal = folders.journal(of: move) {
                guard journal.step < .committed else { throw MoveRefusal.committed }
                if journal.role == .target, journal.placing == true { return }
            }
            guard let record = record(of: move) else { return }
            if record.role == .target { Self.remove(laid: record) }
            try? FileManager.default.removeItem(at: recordFile(of: move))
            try? FileManager.default.removeItem(at: folders.part(.sessions, of: move))
        }
    }

    /// Removes the files an import laid, and the folders of their sessions that are left empty.
    private static func remove(laid record: Record) {
        for path in record.files.keys.sorted(by: >) {
            try? FileManager.default.removeItem(at: URL(filePath: path))
        }
        for (_, transcript) in record.transcripts {
            removeEmptyFolders(transcript.deletingPathExtension())
        }
        for path in record.files.keys {
            guard let session = session(ofTranscript: URL(filePath: path).lastPathComponent) else { continue }
            removeEmptyFolders(URL(filePath: path).deletingLastPathComponent().appending(path: session))
        }
    }

    /// Moves a file to the machine's trash; on a server whose trash does not take it, removes it.
    ///
    /// - Throws: `MoveRefusal.notRemoved` when it stays: the session stays on the machine, as before the release.
    private func remove(_ file: URL) throws {
        guard WorkspaceMover.exists(file) else { return }
        do {
            try platform.trash(file)
        } catch {
            guard platform.removesWhatTrashRefuses else { throw MoveRefusal.notRemoved(ErrorText.of(error)) }
            do {
                try FileManager.default.removeItem(at: file)
            } catch {
                throw MoveRefusal.notRemoved(ErrorText.of(error))
            }
        }
    }

    /// Removes `folder` and the folders inside it while they hold nothing else.
    private static func removeEmptyFolders(_ folder: URL) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []
        for name in names { removeEmptyFolders(folder.appending(path: name, directoryHint: .isDirectory)) }
        rmdir(folder.path(percentEncoded: false))
    }
}
