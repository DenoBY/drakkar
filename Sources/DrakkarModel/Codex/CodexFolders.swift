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
    /// The user's sign-in: Drakkar only keeps agents from reading it.
    package var signIn: URL { root.appending(path: "auth.json", directoryHint: .notDirectory) }
    package var config: URL { root.appending(path: "config.toml", directoryHint: .notDirectory) }
}
