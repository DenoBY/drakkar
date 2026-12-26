import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// What a tab needs to go on with a session of a run without a terminal: the frame that keeps its commands to what the
/// run could do, and the servers of an automation.
package struct CodexSessionFiles: Sendable {
    private let codex: @Sendable (_ configuredPath: String?) async -> CodexProgram?
    private let processes: any ProcessRunner

    package init(
        codex: @escaping @Sendable (_ configuredPath: String?) async -> CodexProgram?,
        processes: any ProcessRunner
    ) {
        self.codex = codex
        self.processes = processes
    }

    package func write(_ session: AgentSessionRequest) async throws(AgentHeadlessRefusal) -> CodexContinuation {
        guard let codex = await codex(session.configuredProgram) else {
            throw AgentHeadlessRefusal(cause: .programNotFound, description: "Codex was not found on this machine.")
        }
        let installed = CodexInstallation(program: codex.executable.path(percentEncoded: false))
        let place = try HeadlessAgentRuns.place(of: session)
        let config = try await config(of: codex, in: place.folder)
        guard let usersServers = CodexUserServer.all(inConfig: config) else {
            throw Self.unread(codex, "")
        }
        let files = try CodexRunFiles(
            servers: session.mcpServers,
            tools: session.tools,
            place: place,
            variables: CodexHeadlessRunner.environment.variables(codex.environment)
        )
        // Here the user types too: what no run would check runs without a question only where it changes nothing.
        let runsAnyCommand = session.tools.contains(.shell)
        let reachesNetwork = runsAnyCommand && session.reachesNetwork
        let frame = CodexRunFrame(
            readable: try CodexRunFrame.readable(by: installed, at: place, environment: codex.environment),
            writable: (runsAnyCommand ? [place.data] : []) + [files.temporary],
            hidden: [CodexHeadlessRunner.signIn(of: codex.environment)],
            reachesNetwork: reachesNetwork,
            hiddenVariables: CodexHeadlessRunner.hiddenVariables(reachesNetwork: reachesNetwork)
                + files.headerVariables + ["DRAKKAR_*"]
                + CodexModelProvider.variables(namedIn: config["config"] ?? .null),
            featuresOff: try await CodexRunFeatures.turnedOff(by: codex, processes: processes)
        )
        let taken = Set(usersServers.map(\.name))
        let servers = files.servers.reduce(into: [String: CodexRunServer]()) { named, server in
            named[Self.free(server.key, among: taken)] = server.value
        }
        return CodexContinuation(
            program: installed.program,
            options: try CodexHeadlessCommand.sessionOptions(
                for: session,
                frame: frame,
                servers: servers,
                usersServers: usersServers
            ),
            environment: files.variables.merging(CodexHeadlessRunner.noPagers) { own, _ in own }
        )
    }

    @concurrent
    package func question(
        _ session: String,
        about copy: URL,
        besides folders: [URL],
        program: URL
    ) async -> CodexContinuation? {
        guard let codex = await codex(program.path(percentEncoded: false)),
            CodexHeadlessRunner.folders(of: codex.environment).lastPermissionProfile(ofSession: session)
                == CodexRunFrame.profile
        else { return nil }
        let installed = CodexInstallation(program: codex.executable.path(percentEncoded: false))
        let frame = CodexRunFrame.question(
            about: PathKey.real(copy),
            besides: folders.map(PathKey.real(_:)),
            by: installed,
            environment: codex.environment
        )
        return CodexContinuation(program: installed.program, options: frame.sessionOptions, environment: [:])
    }

    /// Codex adds the settings of the user's server of the same name to Drakkar's.
    private static func free(_ name: String, among taken: Set<String>) -> String {
        var free = name
        while taken.contains(free) { free += "_run" }
        return free
    }

    private func config(of codex: CodexProgram, in folder: String) async throws(AgentHeadlessRefusal) -> JSONValue {
        do throws(CodexQuestionError) {
            return try await codex.answer(to: .config(in: folder), with: processes)
        } catch {
            throw Self.unread(codex, ErrorText.of(error))
        }
    }

    private static func unread(_ codex: CodexProgram, _ reason: String) -> AgentHeadlessRefusal {
        AgentHeadlessRefusal(
            cause: .filesNotWritten,
            description: "Codex did not tell which servers "
                + "\(CodexHeadlessRunner.settingsFile(of: codex.environment)) turns on, so Drakkar can't keep "
                + "this session to the automation's own. \(reason)"
        )
    }
}
