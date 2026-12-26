import DrakkarModel
import Foundation

extension LoginShellAgentLocator {
    package static func claude(
        runner: any ProcessRunner,
        shell: String = "/bin/zsh",
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        isExecutable: @escaping @Sendable (String) -> Bool = LoginShellAgentLocator.isExecutableFile
    ) -> LoginShellAgentLocator {
        LoginShellAgentLocator(
            command: "claude",
            knownPaths: claudePaths(home: home),
            readVersion: ClaudeHeadlessProgram.version(in:),
            askSignIn: ClaudeInstallation.askSignIn,
            runner: runner,
            shell: shell,
            isExecutable: isExecutable
        )
    }

    package static func claudePaths(home: URL) -> [String] {
        let homePath = PathKey.plain(home)
        return [
            "\(homePath)/.local/bin/claude",
            "\(homePath)/.claude/local/claude",
            "/opt/homebrew/bin/claude",
            "/usr/local/bin/claude",
        ]
    }
}
