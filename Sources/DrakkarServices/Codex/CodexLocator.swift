import DrakkarModel
import Foundation

extension LoginShellAgentLocator {
    package static func codex(
        runner: any ProcessRunner,
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> LoginShellAgentLocator {
        LoginShellAgentLocator(
            command: "codex",
            knownPaths: codexPaths(home: home),
            readVersion: CodexAgent.version(in:),
            runner: runner
        )
    }

    package static func codexPaths(home: URL) -> [String] {
        ["\(PathKey.plain(home))/.local/bin/codex", "/opt/homebrew/bin/codex", "/usr/local/bin/codex"]
    }
}
