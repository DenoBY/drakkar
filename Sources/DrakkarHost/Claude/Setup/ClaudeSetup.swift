import DrakkarLocalFiles
import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// What a server's host keeps of Claude Code for its agents: its versions, the user's instructions and settings,
/// and the sign-in.
package struct ClaudeSetup: AgentSetupParts {
    package let claude: ClaudeSetupFolders
    package let installer: AgentInstaller
    package let instructions: AgentInstructionsSync
    package let settings: ClaudeSettingsSync
    package let auth: ClaudeAuth
    package let agentProxy: HostAgentProxy
    package let processes: any ProcessRunner
    private let language: String?

    /// The host's Claude Code in `folders`, on `platform`.
    ///
    /// - Parameters:
    ///   - folders: Where it keeps everything.
    ///   - platform: The machine.
    ///   - hostEnvironment: The host's own environment, for its proxy when the client gave none, and its language.
    package init(folders: ClaudeSetupFolders, platform: any HostPlatform, hostEnvironment: [String: String]) {
        claude = folders
        let proxy = HostAgentProxy(secrets: folders.agent.secrets, hostEnvironment: hostEnvironment)
        agentProxy = proxy
        installer = AgentInstaller(
            .claude,
            releases: ClaudeReleases(),
            folders: folders.agent,
            platform: platform,
            proxy: { proxy.ofPrograms() }
        )
        instructions = AgentInstructionsSync(folders: folders.agent, holds: ClaudeInstructions.holds)
        settings = ClaudeSettingsSync(folders: folders)
        processes = platform.processes
        let language = hostEnvironment["LANG"]
        self.language = language
        auth = ClaudeAuth(folders: folders, installer: installer, runner: platform.processes) {
            Self.variables(folders: folders, proxy: proxy.ofPrograms(), signIn: nil, language: language)
        }
    }

    package var kind: AgentKind { .claude }
    package var folders: AgentSetupFolders { claude.agent }
    package var signIn: any HostAgentSignIn { auth }
    package var proxyProbe: AgentProxyProbe { .claude }

    package func syncSettings(_ mac: JSONValue) async throws(AgentSetupFailure) -> AgentSettingsSyncResult {
        try await settings.sync(mac)
    }

    /// The environment of an agent the host starts: the sign-in's variable included; the proxy the client gave is in
    /// its settings file instead (``agentSettingsEnvironment()``).
    package func agentEnvironment() -> [String: String] {
        Self.variables(
            folders: claude,
            proxy: agentProxy.ofAgents(),
            signIn: auth.signInVariable(),
            language: language
        )
    }

    /// Claude Code's own updater writes the user's `~/.local/bin/claude`; the host updates its own versions instead.
    static let noUpdater = "DISABLE_AUTOUPDATER"

    static func variables(
        folders: ClaudeSetupFolders,
        proxy: [String: String],
        signIn: (name: String, value: String)?,
        language: String?
    ) -> [String: String] {
        var own = [
            "CLAUDE_CONFIG_DIR": folders.config.path(percentEncoded: false),
            noUpdater: "1",
        ]
        if let signIn { own[signIn.name] = signIn.value }
        return HostAgentEnvironment.variables(home: folders.home, proxy: proxy, language: language, own: own)
    }

    package func headlessRunner(processes: any ProcessRunner) -> any AgentHeadlessRunning & AgentAskRunning {
        claudeRunner(processes: processes)
    }

    func claudeRunner(processes: any ProcessRunner) -> ClaudeHeadlessRunner {
        let (installer, proxy) = (installer, agentProxy)
        return ClaudeHeadlessRunner(
            runner: processes,
            proxy: { proxy.kept() },
            sessionFolders: claude.claudeFolders,
            locate: { _ in installer.current().map(AgentLocation.found) ?? .notFound(configuredPath: nil) }
        )
    }

    package func liesByWorkspaceID(session: String, workspace id: UUID) -> Bool {
        let byID = claude.claudeFolders.projects.appending(
            path: ProjectFolderName.workspace(id),
            directoryHint: .isDirectory
        )
        return FileManager.default.fileExists(
            atPath: byID.appending(path: session + ".jsonl").path(percentEncoded: false)
        )
    }
}
