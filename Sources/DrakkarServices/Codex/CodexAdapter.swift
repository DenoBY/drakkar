import DrakkarModel
import Foundation

/// Runs the user's own Codex in this Mac's panes.
package struct CodexAdapter: AgentAdapter {
    package let agent: any AgentDefinition = CodexAgent()
    package let locator: any AgentLocator
    private let writeFiles: @Sendable (HookEndpoint, _ proxy: [String: String]) throws -> CodexLaunchFiles
    private let writeAutomationFiles:
        @Sendable (AgentSessionRequest) async throws(AgentHeadlessRefusal) -> CodexAutomationFiles

    /// - Parameters:
    ///   - locator: Finds `codex`.
    ///   - writeFiles: Writes what a tab starts with for an endpoint, with the proxy variables Codex gets.
    ///   - writeAutomationFiles: Writes what a session of an automation goes on with.
    package init(
        locator: any AgentLocator,
        writeFiles: @escaping @Sendable (HookEndpoint, _ proxy: [String: String]) throws -> CodexLaunchFiles,
        writeAutomationFiles:
            @escaping @Sendable (AgentSessionRequest) async throws(AgentHeadlessRefusal)
            -> CodexAutomationFiles
    ) {
        self.locator = locator
        self.writeFiles = writeFiles
        self.writeAutomationFiles = writeAutomationFiles
    }

    package func writeSessionFiles(_ session: AgentSessionRequest) async throws(AgentHeadlessRefusal)
        -> AgentOwnValue
    {
        AgentOwnValue(try await writeAutomationFiles(session))
    }

    /// The Codex the tabs of this Mac start, with its version; `nil` without one, or when it does not tell.
    package static func installed(configuredPath: String?, by locator: any AgentLocator, _ runner: any ProcessRunner)
        async -> MacAgentProgram?
    {
        guard case .found(let program) = await locator.locate(configuredPath: configuredPath) else { return nil }
        let request = ProcessRequest(
            executable: program.path(percentEncoded: false),
            arguments: ["--version"],
            timeout: .seconds(10)
        )
        guard let result = try? await runner.run(request), result.succeeded,
            let version = CodexAgent.version(in: result.stdoutText).flatMap(AgentVersion.init)
        else { return nil }
        return MacAgentProgram(version: version, folder: program.deletingLastPathComponent())
    }

    /// Codex takes a proxy only from its environment, so the scripts it starts with read it from an owner-only file:
    /// the password stays out of the panes' shells and off command lines.
    package func launcher(
        for endpoint: HookEndpoint,
        environment: [String: String],
        proxy: AgentProxy?
    ) throws -> any AgentLauncher {
        CodexLauncher(endpoint: endpoint, files: try writeFiles(endpoint, proxy?.variables ?? [:]))
    }
}

struct CodexLauncher: AgentLauncher {
    let endpoint: HookEndpoint
    let files: CodexLaunchFiles

    func launch(
        _ start: AgentStart,
        program: URL,
        agentID: String,
        in place: AgentLaunchPlace
    ) throws(AgentLaunchError) -> AgentLaunch {
        let command = try CodexAgent().command(
            for: AgentCommandRequest(
                session: start,
                addedFolders: place.additionalDirectories.map { $0.path(percentEncoded: false) },
                profile: place.profile,
                folder: place.directory.path(percentEncoded: false),
                flowFolders: place.flowFolders.map { $0.path(percentEncoded: false) },
                asksTrust: place.asksTrust,
                files: AgentOwnValue(files),
                agentID: agentID,
                hookURL: endpoint.url.absoluteString,
                token: endpoint.token
            )
        )
        let secrets = place.secrets.filter { !$0.key.hasPrefix("DRAKKAR_") }
        var program = program
        if case .automationSession(_, let own, _) = place.profile, let files = own.read(as: CodexAutomationFiles.self) {
            program = URL(filePath: files.program)
        }
        return AgentLaunch(
            executable: files.tab,
            arguments: Array(command.line(of: program).dropFirst()),
            environment: secrets.merging(command.environment) { _, own in own },
            workingDirectory: place.directory,
            sessionID: start.runningSession,
            liveSourceAddress: command.liveSourceAddress
        )
    }
}
