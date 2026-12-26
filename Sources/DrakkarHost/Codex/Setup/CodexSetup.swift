import DrakkarLocalFiles
import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// What a server's host keeps of Codex for its agents: its versions, the user's instructions and the sign-in, with a
/// `CODEX_HOME` of its own.
package struct CodexSetup: AgentSetupParts {
    package let folders: AgentSetupFolders
    package let installer: AgentInstaller
    package let instructions: AgentInstructionsSync
    package let signIn: any HostAgentSignIn
    package let agentProxy: HostAgentProxy
    package let processes: any ProcessRunner
    private let language: String?
    private let commandCheck: CodexCommandChecking

    package init(
        folders: AgentSetupFolders,
        platform: any HostPlatform,
        hostEnvironment: [String: String],
        commandCheck: @escaping CodexCommandChecking
    ) {
        self.folders = folders
        self.commandCheck = commandCheck
        let proxy = HostAgentProxy(secrets: folders.secrets, hostEnvironment: hostEnvironment)
        agentProxy = proxy
        let installer = AgentInstaller(
            .codex,
            releases: CodexReleases(),
            folders: folders,
            platform: platform,
            proxy: { proxy.ofPrograms() }
        )
        self.installer = installer
        instructions = AgentInstructionsSync(folders: folders, holds: CodexInstructions.holds)
        processes = platform.processes
        let language = hostEnvironment["LANG"]
        self.language = language
        signIn = CodexHostSignIn(
            program: { Self.program(installer, folders: folders, proxy: proxy, language: language) },
            prepareHome: { () throws(AgentFileFailure) in try Self.prepareHome(folders) },
            processes: platform.processes
        )
    }

    package var kind: AgentKind { .codex }
    package var proxyProbe: AgentProxyProbe { CodexAgent().proxyProbe }
    package var codexFolders: CodexFolders { CodexFolders(root: folders.config) }

    /// The Codex installed, as Drakkar itself runs it on the server: through the proxy, which a tab reads from its file.
    package func ownProgram() -> CodexProgram? {
        Self.program(installer, folders: folders, proxy: agentProxy, language: language)
    }

    private static func program(
        _ installer: AgentInstaller,
        folders: AgentSetupFolders,
        proxy: HostAgentProxy,
        language: String?
    ) -> CodexProgram? {
        installer.current().map {
            CodexProgram(
                executable: $0,
                environment: variables(folders: folders, proxy: proxy.ofPrograms(), language: language)
            )
        }
    }

    /// Codex reads nothing of the Mac's `config.toml`: it holds keys of the user's servers and paths of the Mac.
    package func syncSettings(_ mac: JSONValue) async throws(AgentSetupFailure) -> AgentSettingsSyncResult {
        AgentSettingsSyncResult(skipped: [])
    }

    package func agentEnvironment() -> [String: String] {
        Self.variables(folders: folders, proxy: agentProxy.ofAgents(), language: language)
    }

    private static func variables(folders: AgentSetupFolders, proxy: [String: String], language: String?)
        -> [String: String]
    {
        HostAgentEnvironment.variables(
            home: folders.home,
            proxy: proxy,
            language: language,
            own: ["CODEX_HOME": PathKey.plain(folders.config)]
        )
    }

    package func headlessRunner(processes: any ProcessRunner) -> any AgentHeadlessRunning & AgentAskRunning {
        let (installer, proxy) = (installer, agentProxy)
        return CodexHeadlessRunner(
            runner: processes,
            proxy: { proxy.kept() },
            commandCheck: commandCheck,
            locate: { _ in installer.current().map(AgentLocation.found) ?? .notFound(configuredPath: nil) },
            searchesPath: false,
            sandboxMayBeForbidden: true
        )
    }

    package func liesByWorkspaceID(session: String, workspace id: UUID) -> Bool { false }

    /// Makes the agents' `CODEX_HOME`, without which Codex does not start, and its `config.toml`, once: from then on it
    /// is Codex's and the user's.
    func prepareHome() throws(AgentFileFailure) { try Self.prepareHome(folders) }

    private static func prepareHome(_ folders: AgentSetupFolders) throws(AgentFileFailure) {
        let config = CodexFolders(root: folders.config).config
        guard !FileManager.default.fileExists(atPath: config.path(percentEncoded: false)) else { return }
        try AgentFileFailure.write(Data(firstConfig.utf8), to: config, mode: 0o600)
    }

    /// The host installs newer versions itself: Codex would offer to put one into the system.
    private static let firstConfig = "check_for_update_on_startup = false\n"
}
