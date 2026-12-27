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
    private let commandCheck: AgentCommandChecking
    private let sandboxMayBeForbidden: Bool

    package init(
        runner: any ProcessRunner,
        versionTimeout: Duration = .seconds(5),
        proxy: @escaping @Sendable () async -> AgentProxy? = { nil },
        commandCheck: @escaping AgentCommandChecking,
        locate: @escaping @Sendable (_ configuredPath: String?) async -> AgentLocation,
        searchesPath: Bool = true,
        sandboxMayBeForbidden: Bool = false
    ) {
        runs = HeadlessAgentRuns(
            program: .codex,
            runner: runner,
            versionTimeout: versionTimeout,
            locate: locate,
            searchesPath: searchesPath
        )
        self.proxy = proxy
        self.commandCheck = commandCheck
        self.sandboxMayBeForbidden = sandboxMayBeForbidden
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
        let codex = CodexInstallation(program: program)
        let (copy, files) = try HeadlessAgentRuns.place(of: request)
        defer { try? FileManager.default.removeItem(atPath: files) }
        let asked = CodexProgram(executable: URL(filePath: codex.program), environment: variables)
        let provider = try await provider(of: asked, environment: request.environment, files: files)
        var frame = CodexRunFrame.question(about: copy, by: codex, environment: variables)
        frame.hiddenVariables += provider?.hiddenVariables ?? []
        frame.featuresOff = try await CodexRunFeatures.turnedOff(by: asked, processes: runs.runner)
        let sandbox = CodexSandboxCheck(codex: codex, frame: frame, folder: copy)
        try await checkSandbox(sandbox, variables, files: files, stop: request.stop)
        var process = ProcessRequest(
            executable: codex.program,
            arguments: try CodexHeadlessCommand.arguments(
                session: request.session,
                model: request.model,
                frame: frame,
                provider: provider
            ),
            currentDirectory: URL(filePath: copy, directoryHint: .isDirectory),
            environment: variables.merging(provider?.variables ?? [:]) { _, providers in providers },
            input: Data(request.question.utf8),
            terminationGrace: request.terminationGrace
        )
        process.inheritsEnvironment = false
        process.stopsProcessGroup = true
        process.stop = request.stop
        let reader = CodexRunReader(tellsReads: true, hasOwnProvider: provider?.hasOwnAddress == true)
        try await runs.follow(process, reader: reader, outputsStdout: false, emit: emit)
    }

    private func run(_ request: AgentHeadlessRequest, emit: @Sendable (AgentHeadlessEvent) -> Void) async throws {
        var variables = await proxied(Self.environment.variables(of: request))
        let program = try await runs.checkedProgram(
            configured: request.configuredProgram,
            variables: variables,
            purpose: "automations"
        )
        let codex = CodexInstallation(program: program)
        let place = try HeadlessAgentRuns.place(of: request)
        defer { try? FileManager.default.removeItem(atPath: place.files) }
        let files = try CodexRunFiles(
            servers: request.mcpServers,
            tools: request.tools,
            place: place,
            variables: variables
        )
        variables.merge(files.variables) { _, own in own }
        variables.merge(Self.noPagers) { _, own in own }
        let asked = CodexProgram(executable: URL(filePath: codex.program), environment: variables)
        let provider = try await provider(of: asked, environment: request.environment, files: place.files)
        let frame = CodexRunFrame(
            readable: try CodexRunFrame.readable(by: codex, at: place, environment: variables),
            writable: [place.data, files.temporary],
            hidden: [Self.signIn(of: variables)],
            reachesNetwork: request.reachesNetwork,
            hiddenVariables: Self.hiddenVariables(reachesNetwork: request.reachesNetwork) + files.headerVariables
                + (provider?.hiddenVariables ?? []),
            featuresOff: try await CodexRunFeatures.turnedOff(by: asked, processes: runs.runner),
            commandCheck: try await commandCheck(of: request.tools, on: asked)
        )
        let sandbox = CodexSandboxCheck(codex: codex, frame: frame, folder: place.folder)
        try await checkSandbox(sandbox, variables, files: place.files)
        var process = ProcessRequest(
            executable: codex.program,
            arguments: try CodexHeadlessCommand.arguments(
                for: request,
                frame: frame,
                servers: files.servers,
                skills: CodexRunFiles.skills(ofAutomation: place.folder),
                provider: provider
            ),
            currentDirectory: URL(filePath: place.folder, directoryHint: .isDirectory),
            environment: variables.merging(provider?.variables ?? [:]) { _, providers in providers },
            input: Data(request.prompt.utf8),
            timeout: request.timeout
        )
        process.inheritsEnvironment = false
        // The stdio servers go with it, whatever stops the run.
        process.stopsProcessGroup = true
        let reader = CodexRunReader(
            servers: request.mcpServers.map(\.name),
            hasOwnProvider: provider?.hasOwnAddress == true
        )
        try await runs.follow(process, reader: reader, emit: emit)
    }

    private func checkSandbox(
        _ check: CodexSandboxCheck,
        _ variables: [String: String],
        files: String,
        stop: ProcessStop? = nil
    ) async throws(AgentHeadlessRefusal) {
        guard sandboxMayBeForbidden else { return }
        try await check.pass(environment: variables, files: files, processes: runs.runner, stop: stop)
    }

    private func provider(of codex: CodexProgram, environment: [String: String], files: String)
        async throws(AgentHeadlessRefusal) -> CodexModelProvider?
    {
        let settingsFile = Self.settingsFile(of: codex.environment)
        guard let settings = try? StoredFile.read(Self.folders(of: codex.environment).config),
            CodexUserConfig.mayChooseProvider(toml: settings.lossyUTF8)
        else { return nil }
        let answer: JSONValue
        do throws(CodexQuestionError) {
            answer = try await codex.answer(to: .config(in: "/"), with: runs.runner)
        } catch {
            throw Self.untoldProvider(settingsFile, ErrorText.of(error))
        }
        guard let config = answer["config"], !config.isNull else {
            throw Self.untoldProvider(settingsFile, "")
        }
        guard
            var provider = try CodexModelProvider(
                config: config,
                environment: environment,
                settingsFile: settingsFile
            )
        else { return nil }
        if let text = provider.tokenScript {
            let script = PathText.appending("provider-token", to: files)
            do throws(AgentFileFailure) {
                try AgentFileFailure.write(Data(text.utf8), to: URL(filePath: script), mode: 0o700)
            } catch {
                throw HeadlessAgentRuns.notWritten(error)
            }
            provider.takeToken(from: script)
        }
        return provider
    }

    private static func untoldProvider(_ settingsFile: String, _ reason: String) -> AgentHeadlessRefusal {
        AgentHeadlessRefusal(
            cause: .filesNotWritten,
            description: "Codex did not tell which model provider \(settingsFile) chooses, so Drakkar can't "
                + "send this to the right one. \(reason)"
        )
    }

    private func commandCheck(of tools: [AgentHeadlessTool], on codex: CodexProgram)
        async throws(AgentHeadlessRefusal) -> [String]?
    {
        guard !tools.contains(.shell) else { return nil }
        let allowed = tools.compactMap { tool -> String? in
            if case .command(let command) = tool { command } else { nil }
        }
        let check = commandCheck(AgentCommandCheck(agent: .codex, allowed: allowed))
        return try await CodexCommandCheck(program: check).trusted(by: codex, processes: runs.runner)
    }

    /// No hook sees what the agent types into a running command, and a pager runs what is typed after `!`.
    static let noPagers = ["PAGER": "cat", "GIT_PAGER": "cat", "LESSSECURE": "1"]

    static var environment: AgentHeadlessEnvironment {
        AgentHeadlessEnvironment(
            sessions: AgentDefinitions.known.all.map(\.sessionVariables),
            isSignIn: CodexVariables.signIn.contains
        )
    }

    private func proxied(_ variables: [String: String]) async -> [String: String] {
        variables.merging(await proxy()?.variables ?? [:]) { _, drakkars in drakkars }
    }

    /// The proxy's password is in its URL; commands that reach no network need neither.
    static func hiddenVariables(reachesNetwork: Bool) -> [String] {
        CodexVariables.signIn + (reachesNetwork ? [] : Array(AgentProxy.variableNames))
    }

    static func signIn(of variables: [String: String]) -> String {
        PathKey.real(folders(of: variables).signIn)
    }

    static func folders(of variables: [String: String]) -> CodexFolders {
        CodexFolders(environment: variables, home: home(of: variables))
    }

    static func settingsFile(of variables: [String: String]) -> String {
        PathKey.tilde(PathKey.plain(folders(of: variables).config), home: home(of: variables))
    }

    static func home(of variables: [String: String]) -> String {
        variables["HOME"] ?? PathKey.plain(FileManager.default.homeDirectoryForCurrentUser)
    }
}
