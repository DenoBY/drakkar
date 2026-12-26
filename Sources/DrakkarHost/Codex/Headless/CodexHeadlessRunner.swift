import DrakkarLocalFiles
import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

extension CodexRunReader: HeadlessOutputReader {}

package struct CodexHeadlessRunner: AgentHeadlessRunning, AgentAskRunning {
    private let runs: HeadlessAgentRuns
    private let proxy: @Sendable () async -> AgentProxy?

    package init(
        runner: any ProcessRunner,
        versionTimeout: Duration = .seconds(5),
        proxy: @escaping @Sendable () async -> AgentProxy? = { nil },
        locate: @escaping @Sendable (_ configuredPath: String?) async -> AgentLocation,
        searchesPath: Bool = true
    ) {
        runs = HeadlessAgentRuns(
            program: .codex,
            runner: runner,
            versionTimeout: versionTimeout,
            locate: locate,
            searchesPath: searchesPath
        )
        self.proxy = proxy
    }

    package func runHeadless(_ request: AgentHeadlessRequest) -> AsyncThrowingStream<AgentHeadlessEvent, any Error> {
        HeadlessAgentRuns.events { emit in try await run(request, emit: emit) }
    }

    package func ask(_ request: AgentAskRequest) -> AsyncThrowingStream<AgentHeadlessEvent, any Error> {
        HeadlessAgentRuns.events { emit in try await run(request, emit: emit) }
    }

    package func removeHeadlessSession(_ sessionID: String, ranIn folder: URL, environment: [String: String]) async {
        let variables = Self.environment.variables(environment)
        // The id comes from a record a tool with a shell could change: it may name only a session of this folder.
        guard UUID(uuidString: sessionID) != nil,
            let ranIn = Self.folders(of: variables).folder(ofSession: sessionID),
            PathKey.normalized(ranIn) == PathKey.normalized(folder)
        else { return }
        guard
            let program = try? await runs.checkedProgram(
                configured: nil,
                variables: variables,
                purpose: "automations"
            )
        else { return }
        var request = ProcessRequest(
            executable: program,
            arguments: ["delete", "--force", sessionID],
            environment: variables,
            timeout: .seconds(10)
        )
        request.inheritsEnvironment = false
        _ = try? await runs.runner.run(request)
    }

    private func run(_ request: AgentAskRequest, emit: @Sendable (AgentHeadlessEvent) -> Void) async throws {
        let variables = await proxied(Self.environment.variables(request.environment))
        let program = try await runs.checkedProgram(
            configured: request.configuredProgram,
            variables: variables,
            purpose: "questions about code",
            stop: request.stop
        )
        let (copy, files) = try HeadlessAgentRuns.place(of: request)
        defer { try? FileManager.default.removeItem(atPath: files) }
        var process = ProcessRequest(
            executable: program,
            arguments: try CodexHeadlessCommand.arguments(
                session: request.session,
                hiddenVariables: Self.hiddenVariables(reachesNetwork: false)
            ),
            currentDirectory: URL(filePath: copy, directoryHint: .isDirectory),
            environment: variables,
            input: Data(request.question.utf8),
            terminationGrace: request.terminationGrace
        )
        process.inheritsEnvironment = false
        process.stopsProcessGroup = true
        process.stop = request.stop
        try await runs.follow(process, reader: CodexRunReader(tellsReads: true), outputsStdout: false, emit: emit)
    }

    private func run(_ request: AgentHeadlessRequest, emit: @Sendable (AgentHeadlessEvent) -> Void) async throws {
        var variables = await proxied(Self.environment.variables(of: request))
        let program = try await runs.checkedProgram(
            configured: request.configuredProgram,
            variables: variables,
            purpose: "automations"
        )
        let place = try HeadlessAgentRuns.place(of: request)
        defer { try? FileManager.default.removeItem(atPath: place.files) }
        let files = try CodexRunFiles(
            servers: request.mcpServers,
            tools: request.tools,
            place: place,
            variables: variables
        )
        variables.merge(files.variables) { _, own in own }
        let frame = CodexRunFrame(
            writable: [place.data, files.temporary],
            hidden: [files.secrets, Self.signIn(of: variables)],
            reachesNetwork: request.reachesNetwork,
            hiddenVariables: Self.hiddenVariables(reachesNetwork: request.reachesNetwork) + files.headerVariables
        )
        var process = ProcessRequest(
            executable: program,
            arguments: try CodexHeadlessCommand.arguments(
                for: request,
                frame: frame,
                servers: files.servers,
                skills: CodexRunFiles.skills(ofAutomation: place.folder)
            ),
            currentDirectory: URL(filePath: place.folder, directoryHint: .isDirectory),
            environment: variables,
            input: Data(request.prompt.utf8),
            timeout: request.timeout
        )
        process.inheritsEnvironment = false
        // The stdio servers go with it, whatever stops the run.
        process.stopsProcessGroup = true
        try await runs.follow(process, reader: CodexRunReader(servers: request.mcpServers.map(\.name)), emit: emit)
    }

    private static var environment: AgentHeadlessEnvironment {
        AgentHeadlessEnvironment(
            sessions: AgentDefinitions.known.all.map(\.sessionVariables),
            isSignIn: CodexVariables.signIn.contains
        )
    }

    private func proxied(_ variables: [String: String]) async -> [String: String] {
        variables.merging(await proxy()?.variables ?? [:]) { _, drakkars in drakkars }
    }

    /// The proxy's password is in its URL; commands that reach no network need neither.
    private static func hiddenVariables(reachesNetwork: Bool) -> [String] {
        CodexVariables.signIn + (reachesNetwork ? [] : Array(AgentProxy.variableNames))
    }

    private static func signIn(of variables: [String: String]) -> String {
        PathKey.real(folders(of: variables).signIn)
    }

    private static func folders(of variables: [String: String]) -> CodexFolders {
        let home = variables["HOME"] ?? PathKey.plain(FileManager.default.homeDirectoryForCurrentUser)
        return CodexFolders(environment: variables, home: home)
    }
}
