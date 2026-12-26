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

/// The sessions of Claude Code that move with a workspace: `<id>.jsonl` and the folder `<id>/` beside it, moved whole and
/// never rewritten.
///
/// On the machine it moves to they go into the folder Claude Code reads for the workspace, so
/// `--resume <transcript>` and the user's own `claude --resume` find them.
struct ClaudeSessionMoving: AgentSessionMoving {
    let home: ClaudeFolders
    /// True on a server, whose agents keep their sessions in a folder named after the workspace's id
    /// (``ProjectFolderName/workspace(_:)``), false where Claude Code names the folder after the workspace's path.
    let byWorkspaceID: Bool
    /// The sessions whose agents run now.
    let running: @Sendable () async -> [AgentPresence]

    func sessions(of workspace: URL, workspaceID: UUID) async throws -> [AgentSessionFiles] {
        var found: [String: AgentSessionFiles] = [:]
        var seen: Set<String> = []
        for folder in home.projectFolders(for: workspace) + [folder(ofWorkspace: workspaceID)] {
            guard seen.insert(PathKey.real(folder)).inserted else { continue }
            let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []
            for name in names {
                guard let id = Self.session(ofTranscript: name), found[id] == nil else { continue }
                var files = [name: folder.appending(path: name, directoryHint: .notDirectory)]
                Self.walk(id, in: folder, into: &files)
                found[id] = AgentSessionFiles(session: MovedSession(id: id), files: files)
            }
        }
        return Array(found.values)
    }

    func running(among sessions: [String]) async -> String? {
        await running().first { sessions.contains($0.sessionID) }?.sessionID
    }

    func filesNow(ofSessionsIn files: [URL]) -> [URL] {
        files.flatMap { file -> [URL] in
            guard let session = Self.session(ofTranscript: file.lastPathComponent) else { return [] }
            var inside: [String: URL] = [:]
            Self.walk(session, in: file.deletingLastPathComponent(), into: &inside)
            return Array(inside.values)
        }
    }

    func folder(for workspace: URL, workspaceID: UUID) -> URL {
        byWorkspaceID ? folder(ofWorkspace: workspaceID) : home.projectFolders(for: workspace)[0]
    }

    private func folder(ofWorkspace id: UUID) -> URL {
        home.projects.appending(path: ProjectFolderName.workspace(id), directoryHint: .isDirectory)
    }

    /// True when a transcript of `session` is in any folder of Claude Code's projects.
    func has(_ session: String) -> Bool {
        let projects = home.projects.path(percentEncoded: false)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: projects)) ?? []
        return names.contains { WorkspaceMover.exists(home.projects.appending(path: "\($0)/\(session).jsonl")) }
    }

    func place(for path: String, of sessions: [String]) -> SessionFilePlace? {
        let session = Self.session(ofTranscript: path) ?? String(path.prefix { $0 != "/" })
        return sessions.contains(session) ? SessionFilePlace(path: path, conflict: .refuse) : nil
    }

    func putAside(among sessions: [String]) -> [String] { [] }
    func bringBack(_ sessions: [String]) async throws {}
    func putAsideAgain(_ sessions: [String]) async {}

    func adopt(_ sessions: [MovedSession], in folder: URL, for workspace: URL) async throws -> [String: URL] {
        sessions.reduce(into: [:]) { transcripts, session in
            transcripts[session.id] = folder.appending(path: "\(session.id).jsonl", directoryHint: .notDirectory)
        }
    }

    func forget(_ sessions: [String]) async {}

    /// Each session goes whole, its transcript and its folder, as the user would find it in the trash.
    func remove(_ sessions: [String], files: [URL], with disposal: SessionDisposal) async throws {
        for file in files {
            guard let session = Self.session(ofTranscript: file.lastPathComponent), sessions.contains(session)
            else { continue }
            try disposal.dispose(file.deletingPathExtension())
            try disposal.dispose(file)
        }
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
    private static func session(ofTranscript path: String) -> String? {
        guard !path.contains("/"), path.hasSuffix(".jsonl") else { return nil }
        return String(path.dropLast(".jsonl".count))
    }
}
