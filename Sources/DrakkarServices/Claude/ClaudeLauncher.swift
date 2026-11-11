import DrakkarCore
import DrakkarModel
import Foundation

/// Builds `claude` command lines that report status to Drakkar through hooks.
///
/// Every start passes `--settings` with the hook file, resumes and forks included: the hooks live
/// only in that file, never in the user's `~/.claude/settings.json`. Every start also passes
/// `--mcp-config` with Drakkar's MCP server, so a resumed agent keeps its tools, and `--plugin-dir`
/// with the project's flow plugins (which this Mac's host builds, `FlowPluginBuilder`), so a resumed or forked
/// agent keeps its skills and roles.
///
/// A clean start (``AgentLaunchProfile/clean(permissionMode:)``) passes no plugins: `--settings` names the
/// file that only reports status (`HookSettings.cleanJSON(for:statusLine:)` of the host), `--permission-mode` the mode of the
/// start, and `--mcp-config` the same server, which by the pane offers it no workspaces. A session of an automation
/// (``AgentLaunchProfile/automationSession(tools:files:model:)``)
/// takes that same file and what its run had instead, and starts without what reads as a secret in the
/// environment: every server it starts would inherit it.
package struct ClaudeLauncher: AgentLauncher {
    /// Hosts that must not go through a proxy: the hook server listens on loopback.
    static let loopbackHosts = ClaudeCommandLine.loopbackHosts
    private static let noProxyNames = ["NO_PROXY", "no_proxy"]
    /// The option that gives `claude` access to one more folder.
    static let addDirOption = ClaudeCommandLine.addDirOption

    /// The option that adds MCP servers from a file; the user's own servers stay.
    static let mcpConfigOption = ClaudeCommandLine.mcpConfigOption

    /// The option that loads plugins for one session; a folder of plugins loads each child.
    static let pluginDirOption = ClaudeCommandLine.pluginDirOption

    /// The option that sets the permission mode of one session.
    static let permissionModeOption = "--permission-mode"

    /// The option that lets tools run without asking, for one session.
    static let allowedToolsOption = "--allowedTools"

    private let endpoint: HookEndpoint
    private let settingsFile: URL
    private let cleanSettingsFile: URL?
    private let mcpConfigFile: URL?
    /// The proxy exceptions panes inherit, by spelling.
    private let paneNoProxy: [String: String]
    /// What the environment panes inherit holds under names that read as secrets.
    private let secretVariables: [String]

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
        paneNoProxy = environment.filter { Self.noProxyNames.contains($0.key) }
        // Drakkar's own the launch sets again: unset after that, the session's hooks would lose their token.
        secretVariables = environment.keys
            .filter { !$0.hasPrefix("DRAKKAR_") && ClaudeHeadlessEnvironment.holdsSecret($0) }
            .sorted()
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

    package func launch(
        _ start: AgentStart,
        program: URL,
        agentID: String,
        in place: AgentLaunchPlace
    ) throws(AgentLaunchError) -> AgentLaunch {
        if case .regular = place.profile {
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
        var settingsVariables: [String: String] = [:]
        if case .automationSession(_, let files, _) = place.profile { settingsVariables = files.environment }
        // `claude` puts its settings' `env` over its own: a spelling there replaces the pane's.
        let noProxy = Self.noProxy(
            adding: Self.loopbackHosts,
            to: Self.noProxyNames.map { settingsVariables[$0] ?? paneNoProxy[$0] }
        )
        var environment = settingsVariables.merging([
            DrakkarEnvironment.agentID: agentID,
            DrakkarEnvironment.token: endpoint.token,
            DrakkarEnvironment.hookURL: endpoint.url.absoluteString,
            // Claude Code sends http hooks through HTTPS_PROXY when it is set, even to loopback;
            // the proxy refuses 127.0.0.1 and every hook fails (seen with Claude Code 2.1.296).
            "NO_PROXY": noProxy,
            "no_proxy": noProxy,
        ]) { _, own in own }
        var isSessionOfAutomation = false
        if case .automationSession = place.profile { isSessionOfAutomation = true }
        // The folder a session of an automation reads is not one whose instructions it follows.
        if !additionalDirectories.isEmpty, !isSessionOfAutomation {
            environment[ClaudeCommandLine.additionalDirectoriesClaudeMD] = "1"
        }
        // The prompt goes last, after `--`: Claude Code starts interactive and sends it.
        let arguments =
            sessionArguments + directoryArguments + toolArguments + [
                "--settings", settingsFile.path(percentEncoded: false),
            ]
            + (prompt.map { ["--", $0] } ?? [])
        let unset = isSessionOfAutomation ? secretVariables : []
        return AgentLaunch(
            executable: unset.isEmpty ? program : URL(filePath: "/usr/bin/env"),
            arguments: unset.isEmpty
                ? arguments : unset.flatMap { ["-u", $0] } + [program.path(percentEncoded: false)] + arguments,
            environment: environment,
            workingDirectory: directory,
            sessionID: sessionID
        )
    }

    /// What goes between the folders and `--settings`: the plugins and the MCP config, or a clean start's permission
    /// mode and the MCP config, whose tools Drakkar's server narrows by the pane.
    private func toolArguments(for place: AgentLaunchPlace) -> [String] {
        switch place.profile {
        case .clean(let mode):
            // On the command line: the clean settings file also serves sessions of automations, where a connection
            // may go by the name of Drakkar's server.
            let tools = mcpConfigFile.map {
                [
                    Self.mcpConfigOption, $0.path(percentEncoded: false), Self.allowedToolsOption,
                    ClaudeCommandLine.toolsPermission,
                ]
            }
            return [Self.permissionModeOption, Self.argument(for: mode)] + (tools ?? [])
        case .automationSession(let tools, let files, let model):
            return ClaudeHeadlessCommand.sessionArguments(tools: tools, files: files, model: model)
        case .regular:
            break
        }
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
