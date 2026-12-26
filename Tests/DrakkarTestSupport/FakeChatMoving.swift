#if DEBUG
    import DrakkarHost
    import DrakkarModel
    import DrakkarProtocol
    import Foundation

    /// Moves the chats of Fake Agent: `<id>.chat` in one folder for every workspace, whose last `in <path>` line is where
    /// it works.
    ///
    /// A chat with the line `stays` does not open on another machine.
    package struct FakeChatMoving: AgentSessionMoving {
        package static let stays = "stays"
        let folder: URL

        package init(folder: URL) {
            self.folder = folder
        }

        package func write(_ id: String, in workspace: URL, saying text: String) throws {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data("\(Self.line(workspace))\(text)\n".utf8).write(to: file(of: id))
        }

        package func text(of id: String) -> String? { try? String(contentsOf: file(of: id), encoding: .utf8) }

        package func file(of id: String) -> URL { folder.appending(path: "\(id).chat", directoryHint: .notDirectory) }

        private static func line(_ workspace: URL) -> String { "in \(PathKey.normalized(workspace))\n" }

        private var chats: [String] {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []
            return names.filter { $0.hasSuffix(".chat") }.map { String($0.dropLast(".chat".count)) }
        }

        package func sessions(of workspace: URL, workspaceID: UUID) async throws -> [AgentSessionFiles] {
            chats.filter { id in
                let places = text(of: id)?.split(separator: "\n").filter { $0.hasPrefix("in ") }
                return places?.last.map { "\($0)\n" } == Self.line(workspace)
            }
            .map { AgentSessionFiles(session: MovedSession(id: $0), files: ["\($0).chat": file(of: $0)]) }
        }

        package func running(among sessions: [String]) async -> String? { nil }
        package func filesNow(ofSessionsIn files: [URL]) -> [URL] { [] }
        package func folder(for workspace: URL, workspaceID: UUID) -> URL { folder }
        package func has(_ session: String) -> Bool { chats.contains(session) }
        package func place(for path: String, of sessions: [String]) -> SessionFilePlace? {
            sessions.contains { path == "\($0).chat" } ? SessionFilePlace(path: path, conflict: .refuse) : nil
        }
        package func putAside(among sessions: [String]) -> [String] { [] }
        package func bringBack(_ sessions: [String]) async throws {}
        package func putAsideAgain(_ sessions: [String]) async {}

        package func adopt(_ sessions: [MovedSession], in folder: URL, for workspace: URL) async throws
            -> [String: URL]
        {
            for session in sessions {
                guard let text = text(of: session.id), !text.contains(Self.stays) else {
                    throw MoveRefusal.sessionNotOpened("it stays")
                }
                try Data((text + Self.line(workspace)).utf8).write(to: file(of: session.id))
            }
            return sessions.reduce(into: [:]) { $0[$1.id] = file(of: $1.id) }
        }

        package func forget(_ sessions: [String]) async {}

        package func remove(_ sessions: [String], files: [URL], with disposal: SessionDisposal) async throws {
            for file in files { try disposal.dispose(file) }
        }
    }
#endif
