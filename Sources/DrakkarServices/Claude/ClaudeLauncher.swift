import DrakkarCore
import Foundation

/// Builds `claude` command lines that report status to Drakkar through hooks.
///
/// Every start passes `--settings` with the hook file, resumes and forks included: the hooks live
/// only in that file, never in the user's `~/.claude/settings.json`. Every start also passes
/// `--mcp-config` with Drakkar's MCP server, so a resumed agent keeps its tools, and `--plugin-dir`
/// with the project's flow plugins (`FlowPluginWriter`), so a resumed or forked agent keeps its
/// skills and roles.
///
/// A clean start (``AgentLaunchProfile/clean(permissionMode:)``) passes neither: `--settings` names the
/// file that only reports status (``HookSettings/cleanJSON(for:statusLine:)``), and `--permission-mode`
/// the mode of the start.
package struct ClaudeLauncher: AgentLauncher {
    /// Hosts that must not go through a proxy: the hook server listens on loopback.
    static let loopbackHosts = ["127.0.0.1", "localhost"]
    /// The option that gives `claude` access to one more folder.
    static let addDirOption = "--add-dir"

    /// The option that adds MCP servers from a file; the user's own servers stay.
    static let mcpConfigOption = "--mcp-config"

    /// The option that loads plugins for one session; a folder of plugins loads each child.
    static let pluginDirOption = "--plugin-dir"

    /// The option that sets the permission mode of one session.
    static let permissionModeOption = "--permission-mode"

    private let endpoint: HookEndpoint
    private let settingsFile: URL
    private let cleanSettingsFile: URL?
    private let mcpConfigFile: URL?
    private let noProxy: String

    /// Creates a launcher.
    ///
    /// - Parameters:
    ///   - endpoint: The running hook server.
    ///   - settingsFile: The file `HookSettings.write(for:in:)` wrote for `endpoint`.
    ///   - mcpConfigFile: The file `MCPConfig.write(for:in:)` wrote for `endpoint`; `nil` starts
    ///     agents without Drakkar's tools.
    ///   - cleanSettingsFile: The file `HookSettings.writeClean(for:in:)` wrote for `endpoint`; `nil` makes
    ///     clean starts fail.
    ///   - environment: The environment panes inherit, for the user's proxy exceptions.
    package init(
        endpoint: HookEndpoint,
        settingsFile: URL,
        mcpConfigFile: URL? = nil,
        cleanSettingsFile: URL? = nil,
        environment: [String: String] = SessionEnvironment.current
    ) {
        self.endpoint = endpoint
        self.settingsFile = settingsFile
        self.mcpConfigFile = mcpConfigFile
        self.cleanSettingsFile = cleanSettingsFile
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
    ///   - program: Path of the `claude` executable.
    ///   - agentID: Id of the pane, sent back with every hook event.
    ///   - directory: Working directory; a resumed session must start in the folder it ran in.
    ///   - additionalDirectories: Folders passed with `--add-dir`, together with their `CLAUDE.md`.
    ///   - pluginFolder: The project's folder of flow plugins, passed with `--plugin-dir`; `nil` for none.
    /// - Returns: The command, environment and folder for the terminal surface.
    package func launch(
        _ start: AgentStart,
        program: URL,
        agentID: String,
        in directory: URL,
        additionalDirectories: [URL] = [],
        pluginFolder: URL? = nil
    ) -> AgentLaunch {
        let place = AgentLaunchPlace(
            directory: directory,
            additionalDirectories: additionalDirectories,
            pluginFolder: pluginFolder
        )
        return launch(start, program: program, agentID: agentID, in: place, settingsFile: settingsFile)
    }

    package func launch(
        _ start: AgentStart,
        program: URL,
        agentID: String,
        in place: AgentLaunchPlace
    ) throws(AgentLaunchError) -> AgentLaunch {
        guard case .clean = place.profile else {
            return launch(start, program: program, agentID: agentID, in: place, settingsFile: settingsFile)
        }
        guard let cleanSettingsFile else { throw .cleanSettingsMissing }
        return launch(start, program: program, agentID: agentID, in: place, settingsFile: cleanSettingsFile)
    }

    private func launch(
        _ start: AgentStart,
        program: URL,
        agentID: String,
        in place: AgentLaunchPlace,
        settingsFile: URL
    ) -> AgentLaunch {
        let directory = place.directory
        let additionalDirectories = place.additionalDirectories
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
        let toolArguments = toolArguments(for: place)
        var environment = [
            DrakkarEnvironment.agentID: agentID,
            DrakkarEnvironment.token: endpoint.token,
            DrakkarEnvironment.hookURL: endpoint.url.absoluteString,
            // Claude Code sends http hooks through HTTPS_PROXY when it is set, even to loopback;
            // the proxy refuses 127.0.0.1 and every hook fails (seen with Claude Code 2.1.296).
            "NO_PROXY": noProxy,
            "no_proxy": noProxy,
        ]
        if !additionalDirectories.isEmpty {
            environment[ClaudeEnvironment.additionalDirectoriesClaudeMD] = "1"
        }
        return AgentLaunch(
            executable: program,
            // The prompt goes last, after `--`: Claude Code starts interactive and sends it.
            arguments: sessionArguments + directoryArguments + toolArguments + [
                "--settings", settingsFile.path(percentEncoded: false),
            ] + (prompt.map { ["--", $0] } ?? []),
            environment: environment,
            workingDirectory: directory,
            sessionID: sessionID
        )
    }

    /// What goes between the folders and `--settings`: the plugins and the MCP config, or the permission mode
    /// of a clean start.
    private func toolArguments(for place: AgentLaunchPlace) -> [String] {
        if case .clean(let mode) = place.profile { return [Self.permissionModeOption, Self.argument(for: mode)] }
        // One value; it also ends the values of `--add-dir`.
        let plugins = place.pluginFolder.map { [Self.pluginDirOption, $0.path(percentEncoded: false)] } ?? []
        // `--mcp-config` takes several values too; `--settings` after it ends the list.
        let mcp = mcpConfigFile.map { [Self.mcpConfigOption, $0.path(percentEncoded: false)] } ?? []
        return plugins + mcp
    }

    /// The value of `--permission-mode`; `default`, the mode's older name, every version of `claude` accepts.
    private static func argument(for mode: AgentPermissionMode) -> String {
        switch mode {
        case .manual: "default"
        case .acceptEdits: "acceptEdits"
        case .auto: "auto"
        case .dontAsk: "dontAsk"
        case .plan: "plan"
        case .bypassPermissions: "bypassPermissions"
        }
    }
}
