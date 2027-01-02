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

/// The sessions of Codex that move with a workspace: their files whole, at the same place in Codex's folder.
///
/// The folder a session works in is changed by Codex itself, which also keeps names and its list of sessions in databases of its own.
struct CodexSessionMoving: AgentSessionMoving {
    let folders: CodexFolders
    let program: @Sendable () async -> CodexProgram?
    let processes: any ProcessRunner
    let log: DrakkarLog?

    private static let lockWait: Duration = .seconds(5)

    private func server() -> CodexShortServer { CodexShortServer(program: program, processes: processes) }

    // MARK: - The machine it leaves

    func sessions(of workspace: URL, workspaceID: UUID) async throws -> [AgentSessionFiles] {
        guard WorkspaceMover.exists(folders.sessions) else { return [] }
        guard await program() != nil else {
            log?.notice("Codex is gone, its sessions stay on this machine")
            return []
        }
        let server = server()
        do throws(CodexQuestionError) {
            let place = PathKey.normalized(workspace)
            let threads = try await CodexThreads.all(from: server).filter { PathKey.normalized($0.folder) == place }
            guard !threads.isEmpty else { return [] }
            let rollouts = CodexRolloutIndex(folders)
            var found = threads.map { MovedSession(id: $0.id, name: $0.name) }
            for thread in threads {
                for archived in [false, true] {
                    let subagents = try await server.rows(ofAllPages: { cursor in
                        .subagents(of: thread.id, archived: archived, after: cursor)
                    })
                    found += subagents.compactMap { $0["id"]?.stringValue }
                        .map { MovedSession(id: $0, isSubagent: true) }
                }
            }
            var seen: Set<String> = []
            var sessions: [AgentSessionFiles] = []
            for session in found where seen.insert(session.id).inserted {
                let files = rollouts.files(ofSession: session.id)
                guard !files.isEmpty else { continue }
                let bases = rollouts.bases(of: files)
                guard !(files + bases).contains(where: { $0.pathExtension == "zst" }) else {
                    throw .refused("the session \(session.id) is compressed")
                }
                sessions.append(
                    AgentSessionFiles(session: session, files: paths(of: files), borrowed: paths(of: bases))
                )
            }
            return sessions
        } catch {
            throw MoveRefusal.sessionsUnread(ErrorText.of(error))
        }
    }

    private func paths(of files: [URL]) -> [String: URL] {
        let root = PathKey.plain(folders.root)
        return files.reduce(into: [:]) { paths, file in
            if let path = PathKey.relative(PathKey.plain(file), to: root) { paths[path] = file }
        }
    }

    func leavesSessions(of workspace: URL) async -> Bool {
        guard WorkspaceMover.exists(folders.sessions), await program() == nil else { return false }
        let place = PathKey.normalized(workspace)
        let rollouts = CodexRolloutIndex([folders.sessions])
        return rollouts.sessions.contains { session in
            rollouts.files(ofSession: session).last
                .flatMap { CodexFolders.lastFolder(ofSession: session, in: $0) }
                .map { PathKey.normalized($0) == place } ?? false
        }
    }

    func running(among sessions: [String]) async -> String? { sessions.first(where: isOpen) }

    private func isOpen(_ session: String) -> Bool {
        let lock = folders.openSessions.appending(path: "\(session).lock", directoryHint: .notDirectory)
        let descriptor = open(lock.path(percentEncoded: false), O_RDONLY | O_CLOEXEC)
        guard descriptor >= 0 else { return false }
        defer { close(descriptor) }
        return flock(descriptor, LOCK_SH | LOCK_NB) != 0
    }

    func filesNow(ofSessionsIn files: [URL]) -> [URL] {
        let rollouts = CodexRolloutIndex(folders)
        return Set(files.compactMap { CodexRolloutName($0.lastPathComponent)?.session }).flatMap(
            rollouts.files(ofSession:)
        )
    }

    /// Codex removes its own files, so the trash gets copies of them, once they are gone.
    func remove(_ sessions: [String], files: [URL], with disposal: SessionDisposal) async throws {
        let copies = files.filter(WorkspaceMover.exists).map { file in
            (file: file, copy: disposal.scratch.appending(path: file.lastPathComponent, directoryHint: .notDirectory))
        }
        for (file, copy) in copies {
            try? FileManager.default.removeItem(at: copy)
            try FileManager.default.copyItem(at: file, to: copy)
        }
        defer { for (_, copy) in copies { try? FileManager.default.removeItem(at: copy) } }
        let server = server()
        // One that others go on from is not deleted before them.
        var left = sessions
        var before = 0
        repeat {
            before = left.count
            for session in left { _ = try? await server.ask(.delete(session)) }
            left = remaining(left)
        } while !left.isEmpty && left.count < before
        for (file, copy) in copies where !WorkspaceMover.exists(file) {
            do {
                try disposal.dispose(copy)
            } catch {
                log?.error("The trash did not take a copy of a session that moved", error: error)
            }
        }
        for session in left where !putAside(among: [session]).contains(session) {
            do throws(CodexQuestionError) {
                _ = try await server.ask(.archive(session))
            } catch {
                throw MoveRefusal.notRemoved(ErrorText.of(error))
            }
        }
    }

    private func remaining(_ sessions: [String]) -> [String] {
        let rollouts = CodexRolloutIndex(folders)
        return sessions.filter { !rollouts.files(ofSession: $0).isEmpty }
    }

    // MARK: - The machine it moves to

    func folder(for workspace: URL, workspaceID: UUID) -> URL { folders.root }

    func has(_ session: String) -> Bool {
        CodexRolloutIndex([folders.sessions]).files(ofSession: session).isEmpty == false
    }

    /// The beginning of a fork goes among the sessions put aside: the session it is of may come later, and is not here
    /// yet.
    func place(for path: String, of sessions: [String]) -> SessionFilePlace? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard let fileName = parts.last.map(String.init), let name = CodexRolloutName(fileName) else { return nil }
        let archived = "\(folders.archivedSessions.lastPathComponent)/\(fileName)"
        let isByDay = parts.count == 5 && parts[1...3].allSatisfy { $0.allSatisfy(\.isWholeNumber) && !$0.isEmpty }
        guard path == archived || isByDay && parts[0] == folders.sessions.lastPathComponent[...] else { return nil }
        if sessions.contains(name.session) { return SessionFilePlace(path: path, conflict: .mayGrow) }
        if let own = CodexRolloutIndex([folders.sessions]).file(ofRollout: name.rollout) {
            return paths(of: [own]).keys.first.map { SessionFilePlace(path: $0, conflict: .mayStand) }
        }
        return SessionFilePlace(path: archived, conflict: .mayGrow)
    }

    func putAside(among sessions: [String]) -> [String] {
        let archived = CodexRolloutIndex([folders.archivedSessions])
        return sessions.filter { !archived.files(ofSession: $0).isEmpty }
    }

    func bringBack(_ sessions: [String]) async throws {
        let server = server()
        for session in sessions {
            do throws(CodexQuestionError) {
                _ = try await server.ask(.unarchive(session))
            } catch {
                throw MoveRefusal.sessionNotOpened(ErrorText.of(error))
            }
        }
    }

    func putAsideAgain(_ sessions: [String]) async {
        let server = server()
        for session in sessions { _ = try? await server.ask(.archive(session)) }
    }

    func adopt(_ sessions: [MovedSession], in folder: URL, for workspace: URL) async throws -> [String: URL] {
        guard !sessions.isEmpty else { return [:] }
        do throws(CodexQuestionError) {
            let server = server()
            do throws(CodexQuestionError) {
                for session in sessions { try await take(session, for: workspace, with: server) }
            } catch {
                await server.close()
                throw error
            }
            await server.close()
            await waitUntilClosed(sessions.map(\.id))
            // A server of its own reads what Codex wrote, not what the first still had in mind.
            let listed = try await CodexThreads.all(from: self.server())
            let place = PathKey.normalized(workspace)
            let here = Set(listed.filter { PathKey.normalized($0.folder) == place }.map(\.id))
            if let missing = sessions.first(where: { !$0.isSubagent && !here.contains($0.id) }) {
                throw .refused("it does not list \(missing.id) in the workspace")
            }
        } catch {
            throw MoveRefusal.sessionNotOpened(ErrorText.of(error))
        }
        return sessions.reduce(into: [:]) { $0[$1.id] = CodexRolloutIndex(folders).files(ofSession: $1.id).last }
    }

    private func take(_ session: MovedSession, for workspace: URL, with server: CodexShortServer)
        async throws(CodexQuestionError)
    {
        // The first reading of a file puts the session on Codex's list.
        _ = try await server.ask(.thread(session.id, withTurns: false))
        let settings = folders.lastSettings(ofSession: session.id)
        do throws(CodexQuestionError) {
            _ = try await server.ask(.resume(session.id, in: PathKey.plain(workspace), with: settings))
        } catch {
            // Codex opens some subagents only from their parent, in the folder the parent is in.
            guard session.isSubagent, case .refused = error else { throw error }
            log?.notice("Codex keeps the folder of a moved subagent", error: error)
        }
        if let name = session.name { _ = try await server.ask(.rename(session.id, to: name)) }
    }

    /// A tab could not open a session the server just closed still holds.
    private func waitUntilClosed(_ sessions: [String]) async {
        let clock = ContinuousClock()
        let deadline = clock.now + Self.lockWait
        while clock.now < deadline, sessions.contains(where: isOpen) { try? await Task.sleep(for: .milliseconds(50)) }
    }

    func forget(_ sessions: [String]) async {
        guard !sessions.isEmpty else { return }
        let server = server()
        for session in sessions { _ = try? await server.ask(.delete(session)) }
    }
}

extension CodexQuestion {
    fileprivate static func subagents(of id: String, archived: Bool, after cursor: String?) -> CodexQuestion {
        CodexQuestion(
            method: "thread/list",
            parameters: [
                "ancestorThreadId": .string(id),
                "archived": .bool(archived),
                "cursor": cursor.map(JSONValue.string) ?? .null,
                "limit": 100,
                "modelProviders": [],
                "sourceKinds": ["subAgentThreadSpawn"],
            ]
        )
    }

    fileprivate static func delete(_ id: String) -> CodexQuestion { about(id, "thread/delete") }
    fileprivate static func archive(_ id: String) -> CodexQuestion { about(id, "thread/archive") }
    fileprivate static func unarchive(_ id: String) -> CodexQuestion { about(id, "thread/unarchive") }

    private static func about(_ id: String, _ method: String) -> CodexQuestion {
        CodexQuestion(method: method, parameters: ["threadId": .string(id)])
    }

    /// Opens a session in another folder, which Codex writes down at once; its permissions stay what they were.
    fileprivate static func resume(_ id: String, in folder: String, with settings: JSONValue?) -> CodexQuestion {
        var parameters: [String: JSONValue] = [
            "threadId": .string(id), "cwd": .string(folder), "excludeTurns": true,
        ]
        let profile = settings.flatMap(CodexFolders.permissionProfile)
        if profile == CodexRunFrame.profile {
            // Codex opens a session only while it knows its profile; a tab gives it the real one.
            parameters["config"] = ["permissions": [CodexRunFrame.profile: ["filesystem": [":minimal": "read"]]]]
        } else if profile == nil, settings?.writesItsFolder == true {
            // Not named, it would become read-only for good: nobody has answered yet whether the folder is trusted.
            parameters["sandbox"] = "workspace-write"
        }
        return CodexQuestion(method: "thread/resume", parameters: .object(parameters))
    }
}

extension JSONValue {
    fileprivate var writesItsFolder: Bool {
        if self["sandbox_policy"]?["type"]?.stringValue == "workspace-write" { return true }
        let entries = self["permission_profile"]?["file_system"]?["entries"]?.arrayValue ?? []
        return entries.contains { $0["access"]?.stringValue == "write" && $0["path"]?["type"]?.stringValue == "path" }
    }
}
