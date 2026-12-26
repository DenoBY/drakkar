#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The user's Codex folder on a machine, which Drakkar only reads.
package struct CodexFolders: Sendable, Hashable {
    package var root: URL

    package init(root: URL) {
        self.root = root
    }

    /// The folder as Codex finds it: `CODEX_HOME`, else `~/.codex`.
    package init(environment: [String: String], home: String) {
        if let named = environment["CODEX_HOME"], !named.isEmpty {
            root = URL(filePath: named, directoryHint: .isDirectory)
        } else {
            root = URL(filePath: home, directoryHint: .isDirectory)
                .appending(path: ".codex", directoryHint: .isDirectory)
        }
    }

    package var sessions: URL { root.appending(path: "sessions", directoryHint: .isDirectory) }
    package var archivedSessions: URL {
        root.appending(path: "archived_sessions", directoryHint: .isDirectory)
    }
    /// Codex holds a lock on `<session>.lock` there while a session is open.
    package var openSessions: URL { root.appending(path: "thread-writer-locks", directoryHint: .isDirectory) }
    /// The user's sign-in: Drakkar only keeps agents from reading it.
    package var signIn: URL { root.appending(path: "auth.json", directoryHint: .notDirectory) }
    package var config: URL { root.appending(path: "config.toml", directoryHint: .notDirectory) }
}
