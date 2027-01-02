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

/// Moves the sessions of a workspace with it, those of every agent at once: a move goes whole or is taken back whole.
///
/// On the machine the workspace leaves they are packed into the move's ``MovePart/sessions`` part, which keeps
/// them outside the agents' folders until the move is done, and removed once the other machine took them. On the
/// machine it moves to they go into the folders the agents read. What an agent's sessions are, and what makes them its
/// own there, its ``AgentSessionMoving`` tells.
struct SessionMover: Sendable {
    let agents: [(kind: AgentKind, sessions: any AgentSessionMoving)]
    let folders: MoveFolders
    let gates: TurnGates<UUID>
    let platform: any HostPlatform

    /// What a host keeps of the sessions of a move, beside its journal.
    struct Record: Codable, Hashable, Sendable {
        var role: MoveStatus.Role
        var parts: [Part]

        struct Part: Codable, Hashable, Sendable {
            var agent: AgentKind
            var sessions: [MovedSession]
            /// Every file it took or laid, by its path on the host, with what ``MoveSnapshot/fileEntry(_:)`` read of it.
            var files: [String: String]
            var transcripts: [String: URL] = [:]
            /// What the target was asked to lay, by path in the agent's folder: an import of other files lays anew.
            var asked: [String: String] = [:]
            /// The size of each file that was there and grew into the one laid.
            var grown: [String: UInt64] = [:]
            var broughtBack: [String] = []

            var ids: [String] { sessions.map(\.id) }
        }

        var hasLaidAll: Bool { parts.allSatisfy { Set($0.ids).isSubset(of: $0.transcripts.keys) } }

        func wasAsked(for asked: [MovedAgentSessions]) -> Bool {
            parts.map { MovedAgentSessions(agent: $0.agent, sessions: $0.sessions, files: $0.asked) } == asked
        }
    }

    private static func recordFile(of move: UUID, in folders: MoveFolders) -> URL {
        folders.folder(of: move).appending(path: "sessions.json", directoryHint: .notDirectory)
    }

    private func recordFile(of move: UUID) -> URL {
        Self.recordFile(of: move, in: folders)
    }

    /// The record, one line as `JSONEncoder` writes it.
    static func storedRecord(of move: UUID, in folders: MoveFolders) -> VersionedFile<Record> {
        VersionedFile(
            url: recordFile(of: move, in: folders),
            versions: RecordVersions.self,
            stamp: .implied,
            coding: .compact
        )
    }

    private enum RecordVersions: Int, DataFileVersions {
        /// The sessions of one agent, Claude Code.
        case v1 = 1
        case v2

        static let kind = DataFileKind.cache

        func upgraded(_ file: JSONValue) -> JSONValue? {
            switch self {
            case .v1:
                file["role"].map { role in
                    let sessions = file["sessions"]?.arrayValue ?? []
                    let part: JSONValue = [
                        "agent": "claude",
                        "sessions": .array(sessions.map { ["id": $0, "isSubagent": false] }),
                        "files": file["files"] ?? [:],
                        "transcripts": file["transcripts"] ?? [:],
                        "asked": file["asked"] ?? [:],
                        "grown": [:],
                        "broughtBack": [],
                    ]
                    return ["role": role, "parts": sessions.isEmpty ? [] : [part]]
                }
            case .v2: nil
            }
        }
    }

    private func record(of move: UUID) -> Record? {
        Self.storedRecord(of: move, in: folders).read().content
    }

    private func targetRecord(of move: UUID) -> Record? {
        record(of: move).flatMap { $0.role == .target ? $0 : nil }
    }

    private func write(_ record: Record, of move: UUID) throws {
        try folders.make(move)
        try Self.storedRecord(of: move, in: folders).write(record)
    }

    private func agent(_ kind: AgentKind) throws -> any AgentSessionMoving {
        guard let agent = agents.first(where: { $0.kind == kind }) else {
            throw MoveRefusal.sessionNotOpened("This machine has no \(kind.productName).")
        }
        return agent.sessions
    }

    /// The sessions of the user's `move` laid on this machine, the one the workspace moves to; those of subagents left out.
    func sessions(laidBy move: UUID) -> [String] {
        targetRecord(of: move)?.parts.flatMap(\.sessions).filter { !$0.isSubagent }.map(\.id) ?? []
    }

    // MARK: - Export

    /// Packs the sessions that ran in the workspace at `workspace`.
    ///
    /// - Throws: `MoveRefusal.sessionRunning` while the agent of one of them runs.
    func export(_ move: UUID, workspace: URL, workspaceID: UUID) async throws -> SessionsExport {
        try await gates.run(move) {
            var parts: [MovedAgentSessions] = []
            var record = Record(role: .source, parts: [])
            var packed: [(path: String, file: URL)] = []
            for (kind, agent) in agents {
                let found = try await agent.sessions(of: workspace, workspaceID: workspaceID)
                    .sorted { $0.session.id < $1.session.id }
                guard !found.isEmpty else { continue }
                if let running = await agent.running(among: found.map(\.session.id)) {
                    throw MoveRefusal.sessionRunning(running)
                }
                var part = MovedAgentSessions(agent: kind, sessions: found.map(\.session), files: [:])
                var taken = Record.Part(agent: kind, sessions: part.sessions, files: [:])
                let own = found.reduce(into: [:]) { $0.merge($1.files) { first, _ in first } }
                let borrowed = found.reduce(into: [:]) { $0.merge($1.borrowed) { first, _ in first } }
                for (path, file) in own.merging(borrowed, uniquingKeysWith: { own, _ in own }).sorted(by: {
                    $0.key < $1.key
                }) {
                    guard let entry = try MoveSnapshot.fileEntry(file, sha256: platform.sha256) else { continue }
                    part.files[path] = entry
                    if own[path] != nil { taken.files[file.path(percentEncoded: false)] = entry }
                    packed.append((Self.packed(path, of: kind), file))
                }
                parts.append(part)
                record.parts.append(taken)
            }
            return SessionsExport(parts: parts, package: try pack(packed, as: record, of: move))
        }
    }

    private static func packed(_ path: String, of agent: AgentKind) -> String { "\(agent.rawValue)/\(path)" }

    private static func unpacked(_ packed: String) -> (agent: String, path: String)? {
        guard let slash = packed.firstIndex(of: "/") else { return nil }
        return (String(packed[..<slash]), String(packed[packed.index(after: slash)...]))
    }

    private func pack(_ files: [(path: String, file: URL)], as record: Record, of move: UUID) throws -> MovePackage? {
        let pack = folders.part(.sessions, of: move)
        guard !files.isEmpty else {
            try? FileManager.default.removeItem(at: pack)
            try write(record, of: move)
            return nil
        }
        if self.record(of: move) == record, let package = try? MovePackage.of(pack, sha256: platform.sha256) {
            return package
        }
        try folders.make(move)
        let writer = try MovePackWriter(at: pack, sha256: platform.sha256)
        for (path, file) in files {
            var info = stat()
            guard lstat(file.path(percentEncoded: false), &info) == 0 else { continue }
            try writer.add(.file, path: path, mode: UInt32(info.st_mode) & 0o777, file: file)
        }
        let package = writer.finish()
        try write(record, of: move)
        return package
    }

    /// How many bytes the sessions that ran in the workspace at `workspace` hold: what a move of it carries of them.
    func size(of workspace: URL, workspaceID: UUID) async throws -> UInt64 {
        var total: UInt64 = 0
        for (_, agent) in agents {
            let files = try await agent.sessions(of: workspace, workspaceID: workspaceID)
                .flatMap { Array($0.files.values) + Array($0.borrowed.values) }
            total += Set(files).reduce(0) { $0 + Self.size(of: $1) }
        }
        return total
    }

    func agentsLeavingSessions(of workspace: URL) async -> [AgentKind] {
        var leaving: [AgentKind] = []
        for (kind, agent) in agents where await agent.leavesSessions(of: workspace) { leaving.append(kind) }
        return leaving
    }

    private static func size(of file: URL) -> UInt64 {
        var info = stat()
        guard lstat(file.path(percentEncoded: false), &info) == 0 else { return 0 }
        return UInt64(max(info.st_size, 0))
    }

    // MARK: - Import

    /// Lays the move's sessions where the agents read those of the workspace that will be at `workspace`, and has each
    /// agent take its own.
    ///
    /// - Throws: `MoveRefusal.sessionTaken` when the machine has a session of one of their ids already,
    ///   `MoveRefusal.mismatch` when a file does not hash as `parts` say, `MoveRefusal.sessionNotOpened` when an agent
    ///   does not open one.
    func `import`(_ move: UUID, workspace: URL, workspaceID: UUID, parts: [MovedAgentSessions]) async throws
        -> SessionsImport
    {
        try await gates.run(move) {
            if let record = targetRecord(of: move) {
                // Asked again once the workspace was taken, or with the same files: what was laid holds.
                if parts.isEmpty || record.wasAsked(for: parts) && record.hasLaidAll { return Self.laid(record) }
                // Asked with other files, as after the workspace changed on the source: what this move laid goes.
                await remove(laid: record)
                try? FileManager.default.removeItem(at: recordFile(of: move))
            }
            var record = Record(role: .target, parts: [])
            for part in parts {
                let agent = try agent(part.agent)
                for session in part.sessions where agent.has(session.id) { throw MoveRefusal.sessionTaken(session.id) }
                let aside = agent.putAside(among: part.sessions.map(\.id))
                record.parts.append(
                    Record.Part(
                        agent: part.agent,
                        sessions: part.sessions,
                        files: [:],
                        asked: part.files,
                        broughtBack: aside
                    )
                )
            }
            try write(record, of: move)
            for part in record.parts where !part.broughtBack.isEmpty {
                try await agent(part.agent).bringBack(part.broughtBack)
            }
            if !parts.isEmpty { try lay(&record, of: move, workspace: workspace, workspaceID: workspaceID) }
            for index in record.parts.indices {
                try await adopt(&record.parts[index], workspace: workspace, workspaceID: workspaceID)
                try write(record, of: move)
            }
            return Self.laid(record)
        }
    }

    private static func laid(_ record: Record) -> SessionsImport {
        SessionsImport(transcripts: record.parts.reduce(into: [:]) { $0.merge($1.transcripts) { first, _ in first } })
    }

    private func adopt(_ part: inout Record.Part, workspace: URL, workspaceID: UUID) async throws {
        let agent = try agent(part.agent)
        let folder = agent.folder(for: workspace, workspaceID: workspaceID)
        part.transcripts = try await agent.adopt(part.sessions, in: folder, for: workspace)
        // The agent may write in them as it takes them.
        for path in part.files.keys {
            part.files[path] = try MoveSnapshot.fileEntry(URL(filePath: path), sha256: platform.sha256)
        }
    }

    private func lay(_ record: inout Record, of move: UUID, workspace: URL, workspaceID: UUID) throws {
        let reader = try MovePackReader(at: folders.part(.sessions, of: move))
        while let entry = try reader.next() {
            guard entry.kind == .file, let (name, path) = entry.path.flatMap(Self.unpacked),
                let index = record.parts.firstIndex(where: { $0.agent.rawValue == name })
            else { throw MoveRefusal.damaged }
            let agent = try agent(record.parts[index].agent)
            let folder = agent.folder(for: workspace, workspaceID: workspaceID)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            guard let hash = record.parts[index].asked[path],
                let place = agent.place(for: path, of: record.parts[index].ids),
                let file = try WorkspaceMover.place(place.path, in: folder)
            else { throw MoveRefusal.damaged }
            if place.conflict != .refuse, WorkspaceMover.exists(file) {
                let incoming = folders.folder(of: move).appending(path: "incoming", directoryHint: .notDirectory)
                try? FileManager.default.removeItem(at: incoming)
                defer { try? FileManager.default.removeItem(at: incoming) }
                try lay(entry, of: reader, into: Self.create(incoming), at: incoming, hash: hash)
                try grow(file, into: incoming, onlyStands: place.conflict == .mayStand) { size in
                    record.parts[index].grown[file.path(percentEncoded: false)] = size
                    record.parts[index].files[file.path(percentEncoded: false)] = hash
                    try write(record, of: move)
                }
                continue
            }
            // Opened before it is recorded: a file that was there is not this move's to take back.
            let writer = try Self.create(file)
            record.parts[index].files[file.path(percentEncoded: false)] = hash
            try write(record, of: move)
            try lay(entry, of: reader, into: writer, at: file, hash: hash)
        }
    }

    private func lay(
        _ entry: MovePackEntry,
        of reader: MovePackReader,
        into writer: Descriptor,
        at file: URL,
        hash: String
    ) throws {
        try reader.copy(entry, to: writer)
        guard fchmod(writer.descriptor, mode_t((entry.mode ?? 0o600) & 0o777)) == 0 else {
            throw Descriptor.lastError
        }
        guard try MoveSnapshot.fileEntry(file, sha256: platform.sha256) == hash else {
            throw MoveRefusal.mismatch([entry.path.flatMap(Self.unpacked)?.path].compactMap(\.self))
        }
    }

    /// Adds to `file` what `incoming` has beyond it; one that holds all of it already stays as it is.
    ///
    /// - Parameters:
    ///   - file: The file that was there.
    ///   - incoming: The file that moved.
    ///   - onlyStands: True for a file that must not grow: a session of its own.
    ///   - growing: Told the size `file` had before it grows.
    /// - Throws: `MoveRefusal.sessionTaken` when neither begins with the other.
    private func grow(
        _ file: URL,
        into incoming: URL,
        onlyStands: Bool,
        growing: (UInt64) throws -> Void
    ) throws {
        let there = try Data(contentsOf: file, options: .mappedIfSafe)
        let new = try Data(contentsOf: incoming, options: .mappedIfSafe)
        let shared = min(there.count, new.count)
        guard there.prefix(shared) == new.prefix(shared), !onlyStands || new.count == shared else {
            throw MoveRefusal.sessionTaken(file.lastPathComponent)
        }
        guard new.count > shared else { return }
        let descriptor = open(file.path(percentEncoded: false), O_WRONLY | O_APPEND | O_CLOEXEC | O_NOFOLLOW)
        guard descriptor >= 0 else { throw Descriptor.lastError }
        let writer = Descriptor(descriptor)
        try growing(UInt64(shared))
        try writer.writeAll(new.dropFirst(shared))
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

    // MARK: - Release and abort

    /// Removes the sessions the other machine took, and the pack that kept them.
    ///
    /// - Throws: `MoveRefusal.changed` with the files that changed since they were packed: they stay.
    func release(_ move: UUID) async throws {
        try await gates.run(move) {
            guard var record = record(of: move), record.role == .source else { return }
            // A file a session wrote after the pack is not on the other machine.
            let changed = try changes(of: record)
            guard changed.isEmpty else { throw MoveRefusal.changed(changed) }
            let scratch = folders.folder(of: move)
            for (index, part) in record.parts.enumerated() {
                try await agent(part.agent).remove(
                    part.ids,
                    files: part.files.keys.sorted().map { URL(filePath: $0) },
                    with: SessionDisposal(scratch: scratch) { try dispose($0) }
                )
                record.parts[index].files = [:]
                try write(record, of: move)
            }
            try? FileManager.default.removeItem(at: folders.part(.sessions, of: move))
            // A note of an earlier move here is for an agent that no longer runs here.
            folders.notes.remove(record.parts.flatMap(\.ids))
        }
    }

    /// The files of `record` that changed since they were packed or laid, and those a session wrote beside them
    /// since: its agent went on with it.
    private func changes(of record: Record) throws -> [String] {
        try record.parts.flatMap { part -> [String] in
            let changed = part.files.filter { path, entry in
                WorkspaceMover.exists(URL(filePath: path))
                    && (try? MoveSnapshot.fileEntry(URL(filePath: path), sha256: platform.sha256)) != entry
            }
            var files = part.files.keys.map { URL(filePath: $0) }
            // A release cut short removed some sessions already, or put them aside.
            if record.role == .source { files.removeAll { !WorkspaceMover.exists($0) } }
            let now = try agent(part.agent).filesNow(ofSessionsIn: files)
            return changed.keys + now.map { $0.path(percentEncoded: false) }.filter { part.files[$0] == nil }
        }
        .sorted()
    }

    /// The files of the sessions `move` laid on this machine, the one the workspace moves to, that changed since.
    func changed(laidBy move: UUID) throws -> [String] {
        try targetRecord(of: move).map(changes(of:)) ?? []
    }

    /// Removes the files `move` laid on this machine, the one the workspace moves to, as the abort of a commit cut
    /// short does.
    ///
    /// From the commit on, ``abort(_:)`` leaves them to the workspace's. Sessions that changed since they were laid stay.
    func takeBack(laidBy move: UUID) async {
        guard let record = targetRecord(of: move) else { return }
        // Its agent may have gone on with a session as its workspace went: what it wrote since stays.
        guard (try? changes(of: record))?.isEmpty == true else { return }
        await remove(laid: record)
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
            if record.role == .target { await remove(laid: record) }
            try? FileManager.default.removeItem(at: recordFile(of: move))
            try? FileManager.default.removeItem(at: folders.part(.sessions, of: move))
        }
    }

    /// Removes the files an import laid, and the folders it leaves empty; those that grew get their size back.
    private func remove(laid record: Record) async {
        for part in record.parts {
            for path in part.files.keys.sorted(by: >) {
                let file = URL(filePath: path)
                if let size = part.grown[path] {
                    shrink(path, to: size, of: part)
                } else {
                    try? FileManager.default.removeItem(at: file)
                    var folder = file.deletingLastPathComponent()
                    while rmdir(folder.path(percentEncoded: false)) == 0 { folder.deleteLastPathComponent() }
                }
            }
            guard let agent = try? agent(part.agent) else { continue }
            await agent.forget(part.ids.filter { !part.broughtBack.contains($0) })
            await agent.putAsideAgain(part.broughtBack)
        }
    }

    /// The agent may have gone on with a session once it was its own again: what it wrote stays.
    private func shrink(_ path: String, to size: UInt64, of part: Record.Part) {
        let file = URL(filePath: path)
        if !part.transcripts.isEmpty,
            (try? MoveSnapshot.fileEntry(file, sha256: platform.sha256)) != part.files[path]
        {
            platform.log.error("A session file changed since a move grew it, and keeps what it holds")
            return
        }
        if truncate(path, off_t(size)) != 0 {
            platform.log.error("A session file a move grew did not get its size back", error: Descriptor.lastError)
        }
    }

    /// Moves a file to the machine's trash; on a server whose trash does not take it, removes it.
    ///
    /// - Throws: `MoveRefusal.notRemoved` when it stays: the session stays on the machine, as before the release.
    private func dispose(_ file: URL) throws {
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
}
