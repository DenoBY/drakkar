import Foundation

/// How `claude` starts in a pane.
package enum ClaudeStart: Sendable, Hashable {
    /// A new session with an id Drakkar chose, so the pane knows it before the first hook.
    case new(sessionID: UUID)
    /// The session `sessionID`, continued under the same id.
    case resume(sessionID: String)
    /// A copy of `sessionID` under the new id `newSessionID`; the original stays as it was.
    case fork(sessionID: String, newSessionID: UUID)
    /// The most recent session of the working directory; its id arrives with the first hook.
    case continueLast
}

/// The command, environment and folder for a pane running `claude`.
package struct ClaudeLaunch: Sendable, Hashable {
    package var executable: URL
    package var arguments: [String]
    /// Variables to set on top of the app's environment.
    package var environment: [String: String]
    package var workingDirectory: URL
    /// Session id the pane runs, `nil` for `continueLast` until a hook reports it.
    package var sessionID: String?

    /// The command line for a terminal surface, every word quoted for the shell.
    package var commandLine: String {
        ([executable.path(percentEncoded: false)] + arguments).map(ShellQuote.word).joined(separator: " ")
    }
}

/// Builds `claude` command lines that report status to Drakkar through hooks.
///
/// Every start passes `--settings` with the hook file, resumes and forks included: the hooks live
/// only in that file, never in the user's `~/.claude/settings.json`.
package struct ClaudeLauncher: Sendable {
    /// Hosts that must not go through a proxy: the hook server listens on loopback.
    static let loopbackHosts = ["127.0.0.1", "localhost"]

    private let endpoint: HookEndpoint
    private let settingsFile: URL
    private let noProxy: String

    /// Creates a launcher.
    ///
    /// - Parameters:
    ///   - endpoint: The running hook server.
    ///   - settingsFile: The file `HookSettings.write(for:in:)` wrote for `endpoint`.
    ///   - environment: The environment panes inherit, for the user's proxy exceptions.
    package init(
        endpoint: HookEndpoint,
        settingsFile: URL,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) {
        self.endpoint = endpoint
        self.settingsFile = settingsFile
        noProxy = Self.noProxy(adding: Self.loopbackHosts, to: [environment["NO_PROXY"], environment["no_proxy"]])
    }

    /// The user's proxy exceptions with `hosts` added, without duplicates.
    static func noProxy(adding hosts: [String], to values: [String?]) -> String {
        var entries: [String] = []
        let existing = values.compactMap(\.self).flatMap { $0.split(separator: ",") }
        for entry in existing.map({ $0.trimmingCharacters(in: .whitespaces) }) + hosts
        where !entry.isEmpty && !entries.contains(entry) {
            entries.append(entry)
        }
        return entries.joined(separator: ",")
    }

    /// Describes how to start `claude` in a pane.
    ///
    /// - Parameters:
    ///   - start: New session, resume, fork or continue.
    ///   - claude: Path of the `claude` executable.
    ///   - agentID: Id of the pane, sent back with every hook event.
    ///   - directory: Working directory; a resumed session must start in the folder it ran in.
    /// - Returns: The command, environment and folder for the terminal surface.
    package func launch(_ start: ClaudeStart, claude: URL, agentID: String, in directory: URL) -> ClaudeLaunch {
        let sessionArguments: [String]
        let sessionID: String?
        switch start {
        case .new(let id):
            sessionID = id.uuidString.lowercased()
            sessionArguments = ["--session-id", id.uuidString.lowercased()]
        case .resume(let id):
            sessionID = id
            sessionArguments = ["--resume", id]
        case .fork(let id, let newID):
            // Claude Code accepts --session-id next to --resume only together with --fork-session.
            sessionID = newID.uuidString.lowercased()
            sessionArguments = ["--resume", id, "--fork-session", "--session-id", newID.uuidString.lowercased()]
        case .continueLast:
            sessionID = nil
            sessionArguments = ["--continue"]
        }
        return ClaudeLaunch(
            executable: claude,
            arguments: sessionArguments + ["--settings", settingsFile.path(percentEncoded: false)],
            environment: [
                ClaudeEnvironment.agentID: agentID,
                ClaudeEnvironment.token: endpoint.token,
                ClaudeEnvironment.hookURL: endpoint.url.absoluteString,
                // Claude Code sends http hooks through HTTPS_PROXY when it is set, even to loopback;
                // the proxy refuses 127.0.0.1 and every hook fails (seen with Claude Code 2.1.296).
                "NO_PROXY": noProxy,
                "no_proxy": noProxy,
            ],
            workingDirectory: directory,
            sessionID: sessionID
        )
    }
}

/// Quoting for POSIX shells.
enum ShellQuote {
    /// `word` as one shell word: unchanged when it is safe, single-quoted otherwise.
    static func word(_ word: String) -> String {
        let safe = CharacterSet(
            charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_./=:@%+,"
        )
        if !word.isEmpty, word.unicodeScalars.allSatisfy(safe.contains) {
            return word
        }
        return "'" + word.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
    }
}
