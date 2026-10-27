import DrakkarCore
import Foundation

/// How `claude` starts in a pane; every start names its session, so the pane knows it from the start.
///
/// There is no `claude --continue`: it picks a session by itself, possibly one that is live in
/// another pane. `latestResumable(in:sessions:live:open:)` picks one for "continue" instead.
package enum ClaudeStart: Sendable, Hashable {
    /// A new session with an id Drakkar chose.
    case new(sessionID: UUID)
    /// A new session that starts with `prompt` already sent.
    case request(sessionID: UUID, prompt: String)
    /// The session `sessionID`, continued under the same id.
    case resume(sessionID: String)
    /// A copy of `sessionID` under the new id `newSessionID`; the original stays as it was.
    case fork(sessionID: String, newSessionID: UUID)

    /// Resumes the most recent session that ran in `directory` and runs nowhere now.
    ///
    /// - Parameters:
    ///   - directory: Working directory of the pane.
    ///   - sessions: Summaries from `SessionStore.sessions(in:)`.
    ///   - live: Running processes from `SessionStore.liveSessions()`.
    ///   - open: Session ids of Drakkar's own panes, running or not.
    /// - Returns: `.resume` of that session, `nil` when there is none. SDK sessions are skipped.
    package static func latestResumable(
        in directory: URL,
        sessions: [SessionSummary],
        live: [LiveSession],
        open: Set<String>
    ) -> ClaudeStart? {
        let paths = Set([ClaudeHome.plainPath(of: directory), ClaudeHome.realPath(of: directory)])
        let busy = open.union(live.map(\.sessionID))
        let candidates = sessions.filter { session in
            !session.isSDK && !busy.contains(session.id)
                && !paths.isDisjoint(with: [
                    ClaudeHome.plainPath(of: session.cwd), ClaudeHome.realPath(of: session.cwd),
                ])
        }
        return candidates.max { $0.updatedAt < $1.updatedAt }.map { .resume(sessionID: $0.id) }
    }
}

/// The command, environment and folder for a pane running `claude`.
package struct ClaudeLaunch: Sendable, Hashable {
    package var executable: URL
    package var arguments: [String]
    /// Variables to set on top of the app's environment.
    package var environment: [String: String]
    package var workingDirectory: URL
    /// Session id the pane runs.
    package var sessionID: String

    /// The command line for a terminal surface, every word quoted for the shell.
    package var commandLine: String {
        ([executable.path(percentEncoded: false)] + arguments).map(ShellQuote.word).joined(separator: " ")
    }
}

/// Builds `claude` command lines that report status to Drakkar through hooks.
///
/// Every start passes `--settings` with the hook file, resumes and forks included: the hooks live
/// only in that file, never in the user's `~/.claude/settings.json`. Every start also passes
/// `--mcp-config` with Drakkar's MCP server, so a resumed agent keeps its tools, and `--plugin-dir`
/// with the project's flow plugins (`FlowPluginWriter`), so a resumed or forked agent keeps its
/// skills and roles.
package struct ClaudeLauncher: Sendable {
    /// Hosts that must not go through a proxy: the hook server listens on loopback.
    static let loopbackHosts = ["127.0.0.1", "localhost"]
    /// The option that gives `claude` access to one more folder.
    static let addDirOption = "--add-dir"

    /// The option that adds MCP servers from a file; the user's own servers stay.
    static let mcpConfigOption = "--mcp-config"

    /// The option that loads plugins for one session; a folder of plugins loads each child.
    static let pluginDirOption = "--plugin-dir"

    private let endpoint: HookEndpoint
    private let settingsFile: URL
    private let mcpConfigFile: URL?
    private let noProxy: String

    /// The secret its agents carry as `DRAKKAR_TOKEN`, and every process they start with them.
    package var token: String { endpoint.token }

    /// Creates a launcher.
    ///
    /// - Parameters:
    ///   - endpoint: The running hook server.
    ///   - settingsFile: The file `HookSettings.write(for:in:)` wrote for `endpoint`.
    ///   - mcpConfigFile: The file `MCPConfig.write(for:in:)` wrote for `endpoint`; `nil` starts
    ///     agents without Drakkar's tools.
    ///   - environment: The environment panes inherit, for the user's proxy exceptions.
    package init(
        endpoint: HookEndpoint,
        settingsFile: URL,
        mcpConfigFile: URL? = nil,
        environment: [String: String] = SessionEnvironment.current
    ) {
        self.endpoint = endpoint
        self.settingsFile = settingsFile
        self.mcpConfigFile = mcpConfigFile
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
    ///   - start: New session, resume or fork.
    ///   - claude: Path of the `claude` executable.
    ///   - agentID: Id of the pane, sent back with every hook event.
    ///   - directory: Working directory; a resumed session must start in the folder it ran in.
    ///   - additionalDirectories: The other worktrees of a linked workspace, or the projects a workspace of
    ///     a folder of several left out, passed with `--add-dir` to every start, resumes and forks included,
    ///     together with their `CLAUDE.md`.
    ///   - pluginFolder: The project's folder of flow plugins, passed with `--plugin-dir`; `nil` for none.
    /// - Returns: The command, environment and folder for the terminal surface.
    package func launch(
        _ start: ClaudeStart,
        claude: URL,
        agentID: String,
        in directory: URL,
        additionalDirectories: [URL] = [],
        pluginFolder: URL? = nil
    ) -> ClaudeLaunch {
        let sessionArguments: [String]
        let sessionID: String
        var prompt: String?
        switch start {
        case .new(let id):
            sessionID = id.uuidString.lowercased()
            sessionArguments = ["--session-id", id.uuidString.lowercased()]
        case .request(let id, let text):
            sessionID = id.uuidString.lowercased()
            sessionArguments = ["--session-id", id.uuidString.lowercased()]
            prompt = text
        case .resume(let id):
            sessionID = id
            sessionArguments = ["--resume", id]
        case .fork(let id, let newID):
            // Claude Code accepts --session-id next to --resume only together with --fork-session.
            sessionID = newID.uuidString.lowercased()
            sessionArguments = ["--resume", id, "--fork-session", "--session-id", newID.uuidString.lowercased()]
        }
        // `--add-dir` takes several values: each goes before another option, never before a prompt.
        let directoryArguments = additionalDirectories.flatMap {
            [Self.addDirOption, $0.path(percentEncoded: false)]
        }
        // One value; it also ends the values of `--add-dir`.
        let pluginArguments = pluginFolder.map { [Self.pluginDirOption, $0.path(percentEncoded: false)] } ?? []
        // `--mcp-config` takes several values too; `--settings` after it ends the list.
        let mcpArguments = mcpConfigFile.map { [Self.mcpConfigOption, $0.path(percentEncoded: false)] } ?? []
        var environment = [
            ClaudeEnvironment.agentID: agentID,
            ClaudeEnvironment.token: endpoint.token,
            ClaudeEnvironment.hookURL: endpoint.url.absoluteString,
            // Claude Code sends http hooks through HTTPS_PROXY when it is set, even to loopback;
            // the proxy refuses 127.0.0.1 and every hook fails (seen with Claude Code 2.1.296).
            "NO_PROXY": noProxy,
            "no_proxy": noProxy,
        ]
        if !additionalDirectories.isEmpty {
            environment[ClaudeEnvironment.additionalDirectoriesClaudeMD] = "1"
        }
        return ClaudeLaunch(
            executable: claude,
            // The prompt goes last, after `--`: Claude Code starts interactive and sends it.
            arguments: sessionArguments + directoryArguments + pluginArguments + mcpArguments + [
                "--settings", settingsFile.path(percentEncoded: false),
            ] + (prompt.map { ["--", $0] } ?? []),
            environment: environment,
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
