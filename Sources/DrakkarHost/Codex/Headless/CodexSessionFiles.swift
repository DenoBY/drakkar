import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Writes what a tab needs to go on with a session of an automation: the servers of its run and the frame that keeps
/// its commands to what the run could do.
package struct CodexSessionFiles: Sendable {
    private let codex: @Sendable (_ configuredPath: String?) async -> CodexProgram?
    private let processes: any ProcessRunner
    private let hiddenFolders: [URL]

    /// - Parameters:
    ///   - codex: The program with the environment the tabs' servers get.
    ///   - hiddenFolders: Folders with secrets of Drakkar's own, which the session's commands don't read.
    package init(
        codex: @escaping @Sendable (_ configuredPath: String?) async -> CodexProgram?,
        processes: any ProcessRunner,
        hiddenFolders: [URL]
    ) {
        self.codex = codex
        self.processes = processes
        self.hiddenFolders = hiddenFolders
    }

    package func write(_ session: AgentSessionRequest) async throws(AgentHeadlessRefusal) -> CodexAutomationFiles {
        guard let codex = await codex(session.configuredProgram) else {
            throw AgentHeadlessRefusal(cause: .programNotFound, description: "Codex was not found on this Mac.")
        }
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
            writable: (runsAnyCommand ? [place.data] : []) + [files.temporary],
            hidden: [files.secrets, CodexHeadlessRunner.signIn(of: codex.environment)]
                + DrakkarSecrets.hidden(hiddenFolders, besides: place),
            reachesNetwork: reachesNetwork,
            hiddenVariables: CodexHeadlessRunner.hiddenVariables(reachesNetwork: reachesNetwork)
                + files.headerVariables + ["DRAKKAR_*"]
        )
        let taken = Set(usersServers.map(\.name))
        let servers = files.servers.reduce(into: [String: CodexRunServer]()) { named, server in
            named[Self.free(server.key, among: taken)] = server.value
        }
        return CodexAutomationFiles(
            options: try CodexHeadlessCommand.sessionOptions(
                for: session,
                frame: frame,
                servers: servers,
                usersServers: usersServers
            ),
            environment: files.variables.merging(CodexHeadlessRunner.noPagers) { own, _ in own }
        )
    }

    /// Codex adds the settings of the user's server of the same name to Drakkar's.
    private static func free(_ name: String, among taken: Set<String>) -> String {
        var free = name
        while taken.contains(free) { free += "_run" }
        return free
    }

    private func usersServers(of codex: CodexProgram, in folder: String) async throws(AgentHeadlessRefusal) -> [CodexUserServer] {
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
