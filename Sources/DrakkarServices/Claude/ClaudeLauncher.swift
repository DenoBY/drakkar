import DrakkarCore
import DrakkarModel
import Foundation

/// Starts `claude` in this Mac's panes with the command ``ClaudeAgent`` builds for every machine
/// (`command(for:)`), so that it reports status to Drakkar through hooks.
///
/// What only this Mac adds: the settings file of the start, the regular one or the one that only reports status
/// (`HookSettings.cleanJSON(for:statusLine:)` of the host) for a clean start
/// (``AgentLaunchProfile/clean(permissionMode:)``) and a session of an automation
/// (``AgentLaunchProfile/automationSession(tools:files:model:)``); the proxy exceptions panes inherit, with loopback;
/// the plain secrets under everything; and a session of an automation starts without what reads as a secret in the
/// environment: every server it starts would inherit it.
package struct ClaudeLauncher: AgentLauncher {
    private static let noProxyNames = ["NO_PROXY", "no_proxy"]

    private let agent = ClaudeAgent()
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
        let command = agent.command(
            for: AgentCommandRequest(
                session: start.session,
                addedFolders: place.additionalDirectories.map { $0.path(percentEncoded: false) },
                profile: place.profile,
                pluginFolders: place.pluginFolders.map { $0.path(percentEncoded: false) },
                settings: settingsFile.path(percentEncoded: false),
                mcpConfig: mcpConfigFile?.path(percentEncoded: false),
                agentID: agentID,
                hookURL: endpoint.url.absoluteString,
                token: endpoint.token
            )
        )
        var settingsVariables: [String: String] = [:]
        var isSessionOfAutomation = false
        if case .automationSession(_, let files, _) = place.profile {
            settingsVariables = files.environment
            isSessionOfAutomation = true
        }
        // `claude` puts its settings' `env` over its own: a spelling there replaces the pane's.
        let noProxy = NoProxy.adding(
            NoProxy.loopbackHosts,
            to: Self.noProxyNames.map { settingsVariables[$0] ?? paneNoProxy[$0] }
        )
        var environment = command.environment
        // Claude Code sends http hooks through HTTPS_PROXY when it is set, even to loopback;
        // the proxy refuses 127.0.0.1 and every hook fails (seen with Claude Code 2.1.296).
        for name in Self.noProxyNames { environment[name] = noProxy }
        // The secrets go under everything the launch sets itself.
        environment = place.secrets.filter { !$0.key.hasPrefix("DRAKKAR_") }.merging(environment) { _, own in own }
        // What the session of an automation inherits as secrets goes, but for the ones turned on for it.
        let unset = isSessionOfAutomation ? secretVariables.filter { place.secrets[$0] == nil } : []
        return AgentLaunch(
            executable: unset.isEmpty ? program : URL(filePath: "/usr/bin/env"),
            arguments: unset.isEmpty
                ? command.arguments
                : unset.flatMap { ["-u", $0] } + [program.path(percentEncoded: false)] + command.arguments,
            environment: environment,
            workingDirectory: place.directory,
            sessionID: start.session.runningSession
        )
    }
}
