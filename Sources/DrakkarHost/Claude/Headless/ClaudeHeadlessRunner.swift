import DrakkarLocalFiles
import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

extension ClaudeStreamParser: HeadlessOutputReader {}

/// Runs `claude` once without a terminal on this machine, for an automation or a question about code, and removes
/// what the sessions of automations left.
package struct ClaudeHeadlessRunner: AgentHeadlessRunning, AgentAskRunning {
    private let runs: HeadlessAgentRuns
    private let proxy: @Sendable () async -> AgentProxy?
    private let sessionFolders: ClaudeFolders?

    /// Creates the runner.
    ///
    /// - Parameters:
    ///   - runner: Runs `claude`.
    ///   - versionTimeout: How long `claude --version` may take before the run is refused.
    ///   - proxy: The proxy Drakkar sets for this machine's agents, read at each run; it goes into the run's
    ///     `--settings`, over the proxy of the user's settings. `nil` leaves the run that one.
    ///   - sessionFolders: Claude Code's folder whose transcripts of a copy a question's agent reads, the one the
    ///     machine's host reads sessions from; `nil` finds it as the run's `claude` does, by its environment.
    ///   - locate: Finds `claude` by the path from Settings, or where the machine keeps it when that is `nil`;
    ///     asked only after the `PATH` of the run when `searchesPath`.
    ///   - searchesPath: Whether the run's `PATH` goes before `locate` when Settings name no `claude`: false for a
    ///     `locate` that must have the last word, as a scenario's stand-in.
    package init(
        runner: any ProcessRunner,
        versionTimeout: Duration = .seconds(5),
        proxy: @escaping @Sendable () async -> AgentProxy? = { nil },
        sessionFolders: ClaudeFolders? = nil,
        locate: @escaping @Sendable (_ configuredPath: String?) async -> AgentLocation,
        searchesPath: Bool = true
    ) {
        runs = HeadlessAgentRuns(
            program: .claude,
            runner: runner,
            versionTimeout: versionTimeout,
            locate: locate,
            searchesPath: searchesPath
        )
        self.proxy = proxy
        self.sessionFolders = sessionFolders
    }

    package func runHeadless(_ request: AgentHeadlessRequest) -> AsyncThrowingStream<AgentHeadlessEvent, any Error> {
        HeadlessAgentRuns.events { emit in try await run(request, emit: emit) }
    }

    package func ask(_ request: AgentAskRequest) -> AsyncThrowingStream<AgentHeadlessEvent, any Error> {
        HeadlessAgentRuns.events { emit in try await run(request, emit: emit) }
    }

    package func removeHeadlessSession(_ sessionID: String, ranIn folder: URL, environment: [String: String]) async {
        // The id comes from a record a tool with a shell could change: only a real id may name files here.
        guard UUID(uuidString: sessionID) != nil else { return }
        let claude = ClaudeFolders(root: Self.claudeRoot(environment: environment, home: Self.home(of: environment)))
        for projectFolder in claude.projectFolders(for: folder) {
            let session = projectFolder.appending(path: sessionID, directoryHint: .isDirectory)
            let transcript = projectFolder.appending(path: "\(sessionID).jsonl", directoryHint: .notDirectory)
            try? FileManager.default.removeItem(at: transcript)
            try? FileManager.default.removeItem(at: session)
        }
    }

    private func run(_ request: AgentHeadlessRequest, emit: @Sendable (AgentHeadlessEvent) -> Void) async throws {
        let start = try await start(
            environment: request.environment,
            configuredProgram: request.configuredProgram,
            purpose: "automations"
        ) { settings in
            ClaudeHeadlessEnvironment.variables(
                of: request,
                sessions: [ClaudeAgent.sessionVariables],
                settings: settings
            )
        }
        let place = try HeadlessAgentRuns.place(of: request)
        defer { try? FileManager.default.removeItem(atPath: place.files) }
        let files = try ClaudeRunFiles(servers: request.mcpServers, automation: place.folder, files: place.files)
        let folderEntries = try? FileManager.default.contentsOfDirectory(atPath: place.folder)
        var settingsFile: String?
        if !start.proxy.isEmpty {
            settingsFile = try ClaudeRunFiles.writeSettings(
                ClaudeHeadlessSettings.text(for: request, place: place, folderEntries: folderEntries, env: start.proxy),
                in: place.files
            )
        }
        var process = ProcessRequest(
            executable: start.program,
            arguments: try ClaudeHeadlessCommand.arguments(
                for: request,
                place: place,
                folderEntries: folderEntries,
                mcpConfig: files.mcpConfig,
                plugin: files.plugin,
                settingsFile: settingsFile
            ),
            currentDirectory: URL(filePath: place.folder, directoryHint: .isDirectory),
            environment: start.variables,
            input: Data(request.prompt.utf8),
            timeout: request.timeout
        )
        process.inheritsEnvironment = false
        // The stdio servers go with it, whatever stops the run.
        process.stopsProcessGroup = true
        try await runs.follow(process, reader: ClaudeStreamParser(servers: request.mcpServers.map(\.name)), emit: emit)
    }

    private func run(_ request: AgentAskRequest, emit: @Sendable (AgentHeadlessEvent) -> Void) async throws {
        let start = try await start(
            environment: request.environment,
            configuredProgram: request.configuredProgram,
            purpose: "questions about code",
            stop: request.stop
        ) { settings in
            ClaudeHeadlessEnvironment.variables(
                environment: request.environment,
                sessions: [ClaudeAgent.sessionVariables],
                settings: settings
            )
        }
        let sessions = sessionFolder(of: request.copy, environment: request.environment)
        let (copy, files) = try HeadlessAgentRuns.place(of: request, sessions: sessions)
        defer { try? FileManager.default.removeItem(atPath: files) }
        let settingsFile = try ClaudeRunFiles.writeSettings(
            ClaudeAskCommand.settings(copy: copy, sessions: sessions, env: start.proxy),
            in: files
        )
        var process = ProcessRequest(
            executable: start.program,
            arguments: try ClaudeAskCommand.arguments(
                session: request.session,
                model: request.model,
                sessions: sessions,
                settingsFile: settingsFile
            ),
            currentDirectory: URL(filePath: copy, directoryHint: .isDirectory),
            environment: start.variables,
            input: Data(request.question.utf8),
            terminationGrace: request.terminationGrace
        )
        process.inheritsEnvironment = false
        process.stopsProcessGroup = true
        process.stop = request.stop
        // Its stdout is the answer, every piece of it many times over: only what else it says is kept.
        try await runs.follow(process, reader: ClaudeStreamParser(tellsReads: true), outputsStdout: false, emit: emit)
    }

    package func models(
        configuredProgram: String?,
        environment: [String: String],
        within limit: Duration = .seconds(15)
    ) async throws -> ToldAgentModels {
        let start = try await start(
            environment: environment,
            configuredProgram: configuredProgram,
            purpose: "automations"
        ) { settings in
            ClaudeHeadlessEnvironment.variables(
                environment: environment,
                sessions: [ClaudeAgent.sessionVariables],
                settings: settings
            )
        }
        let files = FileManager.default.temporaryDirectory
            .appending(path: "drakkar-models-\(UUID().uuidString.lowercased())", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: files) }
        var settingsFile: String?
        if !start.proxy.isEmpty {
            try HeadlessAgentRuns.makeFolder(PathKey.plain(files))
            settingsFile = try ClaudeRunFiles.writeSettings(
                ClaudeModelsQuestion.settings(env: start.proxy),
                in: PathKey.plain(files)
            )
        }
        var process = ProcessRequest(
            executable: start.program,
            arguments: ClaudeModelsQuestion.arguments(
                usersModel: Self.usersModel(environment: environment),
                settingsFile: settingsFile
            ),
            currentDirectory: URL(filePath: "/", directoryHint: .isDirectory),
            environment: start.variables,
            input: ClaudeModelsQuestion.input,
            timeout: limit
        )
        process.inheritsEnvironment = false
        process.stopsProcessGroup = true
        let result = try await runs.runner.run(process)
        guard let told = ClaudeModelsQuestion.told(in: result.stdout) else {
            throw ClaudeToldNoModels(status: result.status)
        }
        return told
    }

    /// The folder of the transcripts of the sessions that ran in `copy`, at its real path, in ``sessionFolders`` or
    /// as `claude` finds its own folder with `environment`; `nil` before any session ran there.
    private func sessionFolder(of copy: URL, environment: [String: String]) -> String? {
        let claude =
            sessionFolders
            ?? ClaudeFolders(root: Self.claudeRoot(environment: environment, home: Self.home(of: environment)))
        for folder in claude.projectFolders(for: copy) {
            let path = PathKey.real(folder)
            if HeadlessAgentRuns.isFolder(path) { return path }
        }
        return nil
    }

    // MARK: - What every run shares

    /// What a run starts with: the program, its environment, and the proxy its `--settings` carry.
    private struct Start {
        let program: String
        let variables: [String: String]
        /// Drakkar's proxy, empty for none.
        let proxy: [String: String]
    }

    /// Finds and checks `claude`, and makes the environment of a run started from `environment`.
    ///
    /// - Parameters:
    ///   - environment: The user's environment, which also says where Claude Code keeps its settings.
    ///   - configuredProgram: The path from Settings, `nil` or empty to look for it.
    ///   - purpose: What needs the version, as a refusal names it.
    ///   - stop: Ends the check of the version too.
    ///   - variables: Makes the run's environment with the variables of the user's settings it takes.
    /// - Returns: What the run starts with.
    /// - Throws: ``AgentHeadlessRefusal`` when `claude` is not found or will not do.
    private func start(
        environment: [String: String],
        configuredProgram: String?,
        purpose: String,
        stop: ProcessStop? = nil,
        variables: (_ settings: [String: String]) -> [String: String]
    ) async throws(AgentHeadlessRefusal) -> Start {
        var settings = Self.settingsVariables(environment: environment)
        let proxy = await proxy()?.variables ?? [:]
        // The run's `--settings` carries Drakkar's proxy, over its environment: the user's is left out of that.
        if !proxy.isEmpty { settings = settings.filter { !ClaudeSettingsEnvironment.proxyNames.contains($0.key) } }
        let variables = variables(settings)
        let program = try await runs.checkedProgram(
            configured: configuredProgram,
            variables: variables,
            purpose: purpose,
            stop: stop
        )
        return Start(program: program, variables: variables, proxy: proxy)
    }

    // MARK: - The user's settings

    /// The variables of `env` in the user's Claude Code settings that a run takes, read as `claude` finds the
    /// file with `environment`: `CLAUDE_CONFIG_DIR`, else `.claude` in the `HOME` of the run, not of this process.
    ///
    /// - Returns: The variables; empty when the file is missing, unreadable or not a settings object.
    private static func settingsVariables(environment: [String: String]) -> [String: String] {
        settingsData(environment: environment).map(ClaudeSettingsEnvironment.variables(fromSettings:)) ?? [:]
    }

    private static func usersModel(environment: [String: String]) -> String? {
        ClaudeModelsQuestion.usersModel(
            inSettings: settingsData(environment: environment),
            environment: environment
        )
    }

    private static func settingsData(environment: [String: String]) -> Data? {
        let folders = ClaudeFolders(root: claudeRoot(environment: environment, home: home(of: environment)))
        return try? StoredFile.read(folders.settingsFile)
    }

    /// The `HOME` of a run with `environment`, this process's when it names none.
    private static func home(of environment: [String: String]) -> String {
        environment["HOME"].flatMap { $0.hasPrefix("/") ? $0 : nil } ?? processHome
    }

    /// Claude Code's folder with `environment`: `CLAUDE_CONFIG_DIR` when it is an absolute path once `~` is the
    /// home of this process, else `.claude` in `home`.
    private static func claudeRoot(environment: [String: String], home: String) -> URL {
        let configured = environment["CLAUDE_CONFIG_DIR"].map { PathKey.expandingTilde($0, localHome: processHome) }
        if let configured, configured.hasPrefix("/") {
            return URL(filePath: configured, directoryHint: .isDirectory)
        }
        return URL(filePath: home, directoryHint: .isDirectory).appending(path: ".claude", directoryHint: .isDirectory)
    }

    /// The home folder of this process, without a trailing slash.
    private static var processHome: String {
        PathKey.plain(FileManager.default.homeDirectoryForCurrentUser)
    }
}
