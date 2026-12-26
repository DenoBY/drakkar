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
            throw AgentHeadlessRefusal(cause: .programNotFound, description: "Codex was not found on this Mac.")
        }
        let installed = CodexInstallation(program: codex.executable.path(percentEncoded: false))
        let place = try HeadlessAgentRuns.place(of: session)
        let usersServers = try await usersServers(of: codex, in: place.folder)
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

    private func usersServers(of codex: CodexProgram, in folder: String) async throws(AgentHeadlessRefusal)
        -> [CodexUserServer]
    {
        let answer: JSONValue
        do throws(CodexQuestionError) {
            answer = try await codex.answer(to: .config(in: folder), with: processes)
        } catch {
            throw Self.unread(ErrorText.of(error))
        }
        guard let servers = CodexUserServer.all(inConfig: answer) else { throw Self.unread("") }
        return servers
    }

    private static func unread(_ reason: String) -> AgentHeadlessRefusal {
        AgentHeadlessRefusal(
            cause: .filesNotWritten,
            description: "Codex did not tell which servers your ~/.codex/config.toml turns on, so Drakkar can't keep "
                + "this session to the automation's own. \(reason)"
        )
    }
}
