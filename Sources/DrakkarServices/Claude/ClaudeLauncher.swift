import DrakkarCore
import DrakkarLocalFiles
import DrakkarModel
import Foundation

/// Starts `claude` in this Mac's panes with the command ``ClaudeAgent`` builds for every machine
/// (`command(for:)`), so that it reports status to Drakkar through hooks.
///
/// What only this Mac adds: the proxy exceptions panes inherit, with loopback;
/// the plain secrets under everything; and a session of an automation starts without what reads as a secret in the
/// environment: every server it starts would inherit it.
package struct ClaudeLauncher: AgentLauncher {
    private static let noProxyNames = ["NO_PROXY", "no_proxy"]

    private let agent = ClaudeAgent()
    private let endpoint: HookEndpoint
    private let files: ClaudeLaunchFiles
    private let firstFiles: FirstFiles?
    /// The proxy exceptions panes inherit, by spelling.
    private let paneNoProxy: [String: String]
    /// What the environment panes inherit holds under names that read as secrets.
    private let secretVariables: [String]

    /// Creates a launcher.
    ///
    /// - Parameters:
    ///   - endpoint: The running hook server.
    ///   - files: Without clean settings among them, clean starts fail.
    ///   - firstFiles: The files of the first message, which `claude` reads without asking.
    ///   - environment: The environment panes inherit, for the user's proxy exceptions.
    package init(
        endpoint: HookEndpoint,
        files: ClaudeLaunchFiles,
        firstFiles: FirstFiles? = nil,
        environment: [String: String] = SessionEnvironment.current
    ) {
        self.firstFiles = firstFiles
        self.endpoint = endpoint
        self.files = files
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
        let command = try agent.command(
            for: AgentCommandRequest(
                session: start,
                addedFolders: place.additionalDirectories.map { $0.path(percentEncoded: false) },
                filesReadWithoutAsking: start.prompt.flatMap { firstFiles?.named(in: $0) } ?? [],
                profile: place.profile,
                flowFolders: place.flowFolders.map { $0.path(percentEncoded: false) },
                model: place.model,
                files: AgentOwnValue(files),
                agentID: agentID,
                hookURL: endpoint.url.absoluteString,
                token: endpoint.token
            )
        )
        var settingsVariables: [String: String] = [:]
        var isSessionOfAutomation = false
        if case .automationSession(_, let own, _) = place.profile {
            settingsVariables = own.read(as: ClaudeAutomationFiles.self)?.environment ?? [:]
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
            sessionID: start.runningSession,
            liveSourceAddress: command.liveSourceAddress
        )
    }
}
