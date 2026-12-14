import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif
#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#endif

/// Runs `claude` once without a terminal on this machine, for an automation or a question about code, and removes
/// what the sessions of automations left.
package struct ClaudeHeadlessRunner: AgentHeadlessRunning, AgentAskRunning {
    private let runner: any ProcessRunner
    private let versionTimeout: Duration
    private let locate: @Sendable (_ configuredPath: String?) async -> AgentLocation
    private let searchesPath: Bool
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
        self.searchesPath = searchesPath
        self.runner = runner
        self.versionTimeout = versionTimeout
        self.proxy = proxy
        self.sessionFolders = sessionFolders
        self.locate = locate
    }

    package func runHeadless(_ request: AgentHeadlessRequest) -> AsyncThrowingStream<AgentHeadlessEvent, any Error> {
        Self.events { emit in try await run(request, emit: emit) }
    }

    package func ask(_ request: AgentAskRequest) -> AsyncThrowingStream<AgentHeadlessEvent, any Error> {
        Self.events { emit in try await run(request, emit: emit) }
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

    /// The events `work` emits, until it returns or throws; ending the iteration cancels it.
    private static func events(
        _ work: @escaping @Sendable (_ emit: @Sendable (AgentHeadlessEvent) -> Void) async throws -> Void
    ) -> AsyncThrowingStream<AgentHeadlessEvent, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await work { continuation.yield($0) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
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
        let place = try Self.place(of: request)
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
        try await follow(process, parser: ClaudeStreamParser(servers: request.mcpServers.map(\.name)), emit: emit)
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
        let copy = ClaudeFolders.realPath(of: request.copy)
        let files = ClaudeFolders.realPath(of: request.filesFolder)
        guard Self.isFolder(copy) else { throw Self.unusable("The copy's folder is gone: \(copy)") }
        let sessions = sessionFolder(of: request.copy, environment: request.environment)
        for folder in [copy, sessions].compactMap(\.self) where files == folder || files.hasPrefix(folder + "/") {
            throw Self.unusable("The files of a question must stay outside \(folder).")
        }
        do {
            try FileManager.default.createDirectory(
                atPath: files,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        } catch {
            throw AgentHeadlessRefusal(
                cause: .filesNotWritten,
                description: "The run's files could not be written: \(FileFailure.text(of: error))"
            )
        }
        defer { try? FileManager.default.removeItem(atPath: files) }
        let settingsFile = try ClaudeRunFiles.writeSettings(
            ClaudeAskCommand.settings(copy: copy, sessions: sessions, env: start.proxy),
            in: files
        )
        var process = ProcessRequest(
            executable: start.program,
            arguments: try ClaudeAskCommand.arguments(
                session: request.session,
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
        try await follow(process, parser: ClaudeStreamParser(readFolder: copy), outputsStdout: false, emit: emit)
    }

    /// The folder of the transcripts of the sessions that ran in `copy`, at its real path, in ``sessionFolders`` or
    /// as `claude` finds its own folder with `environment`; `nil` before any session ran there.
    private func sessionFolder(of copy: URL, environment: [String: String]) -> String? {
        let claude =
            sessionFolders
            ?? ClaudeFolders(root: Self.claudeRoot(environment: environment, home: Self.home(of: environment)))
        for folder in claude.projectFolders(for: copy) {
            let path = ClaudeFolders.realPath(of: folder)
            if Self.isFolder(path) { return path }
        }
        return nil
    }

    private static func unusable(_ description: String) -> AgentHeadlessRefusal {
        AgentHeadlessRefusal(cause: .unusableFolder, description: description)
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
        let program = try await findProgram(configured: configuredProgram, variables: variables)
        try await checkVersion(of: program, variables: variables, purpose: purpose, stop: stop)
        return Start(program: program, variables: variables, proxy: proxy)
    }

    /// Runs `process` and tells what its output says, up to `.finished`.
    ///
    /// - Parameters:
    ///   - process: The run of `claude`.
    ///   - parser: Reads its stdout.
    ///   - outputsStdout: Whether `.output` carries stdout too, not only stderr.
    ///   - emit: Told each event.
    /// - Throws: `ProcessError`, as the program's runner fails.
    private func follow(
        _ process: ProcessRequest,
        parser: ClaudeStreamParser,
        outputsStdout: Bool = true,
        emit: @Sendable (AgentHeadlessEvent) -> Void
    ) async throws {
        var parser = parser
        var errorOutput = Data()
        for try await event in runner.stream(process) {
            switch event {
            case .stdout(let data):
                if outputsStdout { emit(.output(data)) }
                parser.consume(data).forEach(emit)
            case .stderr(let data):
                emit(.output(data))
                errorOutput.append(data)
            case .exited(let status):
                emit(.finished(parser.finish(exitStatus: status, errorOutput: errorOutput)))
            }
        }
    }

    /// Finds `claude`: the path from Settings, then the `PATH` of the run, then where `locate` looks.
    ///
    /// `PATH` goes before `locate`: the user's interactive shell knows a `claude` its login shell may not.
    ///
    /// - Returns: The program's path.
    private func findProgram(
        configured: String?,
        variables: [String: String]
    ) async throws(AgentHeadlessRefusal) -> String {
        let configured = configured.flatMap { $0.isEmpty ? nil : $0 }
        if configured == nil, searchesPath,
            let found = ClaudeHeadlessProgram.search(path: variables["PATH"], isExecutable: Self.isExecutableFile)
        {
            // A relative folder of `PATH` names a program in this process's folder, not in the run's.
            return URL(filePath: found).path(percentEncoded: false)
        }
        switch await locate(configured) {
        case .found(let program):
            return program.path(percentEncoded: false)
        case .notFound(let configuredPath):
            throw ClaudeHeadlessProgram.notFound(configuredPath: configuredPath)
        }
    }

    /// Refuses a `claude` that cannot keep the agent in its folders, or that does not say what it is.
    ///
    /// In the run's environment, not the host's: a `claude` that needs an interpreter from the user's `PATH`
    /// cannot even tell its version without it.
    private func checkVersion(of program: String, variables: [String: String], purpose: String, stop: ProcessStop?)
        async
        throws(AgentHeadlessRefusal)
    {
        var request = ProcessRequest(
            executable: program,
            arguments: ["--version"],
            environment: variables,
            timeout: versionTimeout
        )
        request.inheritsEnvironment = false
        request.stop = stop
        let output = try? await runner.run(request)
        try ClaudeHeadlessProgram.check(
            version: output.flatMap { $0.succeeded ? ClaudeHeadlessProgram.version(in: $0.stdoutText) : nil },
            purpose: purpose
        )
    }

    /// The folders of `request` at their real paths, checked.
    private static func place(of request: AgentHeadlessRequest) throws(AgentHeadlessRefusal) -> ClaudeHeadlessPlace {
        try ClaudeHeadlessPlace(
            folder: ClaudeFolders.realPath(of: request.folder),
            data: ClaudeFolders.realPath(of: request.dataFolder),
            files: ClaudeFolders.realPath(of: request.filesFolder),
            project: request.project.map(ClaudeFolders.realPath(of:)),
            isFolder: isFolder
        )
    }

    /// Whether `path` is a folder or a link to one.
    private static func isFolder(_ path: String) -> Bool {
        var info = stat()
        return stat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
    }

    /// Whether `path`, links followed, is something other than a folder that this process may run.
    private static func isExecutableFile(_ path: String) -> Bool {
        var info = stat()
        return stat(path, &info) == 0 && info.st_mode & S_IFMT != S_IFDIR && access(path, X_OK) == 0
    }

    // MARK: - The user's settings

    /// The variables of `env` in the user's Claude Code settings that a run takes, read as `claude` finds the
    /// file with `environment`: `CLAUDE_CONFIG_DIR`, else `.claude` in the `HOME` of the run, not of this process.
    ///
    /// - Returns: The variables; empty when the file is missing, unreadable or not a settings object.
    private static func settingsVariables(environment: [String: String]) -> [String: String] {
        let settings = ClaudeFolders(root: claudeRoot(environment: environment, home: home(of: environment))).settings
        guard let data = try? StoredFile.read(settings) else { return [:] }
        return ClaudeSettingsEnvironment.variables(fromSettings: data)
    }

    /// The `HOME` of a run with `environment`, this process's when it names none.
    private static func home(of environment: [String: String]) -> String {
        environment["HOME"].flatMap { $0.hasPrefix("/") ? $0 : nil } ?? processHome
    }

    /// Claude Code's folder with `environment`: `CLAUDE_CONFIG_DIR` when it is an absolute path once `~` is the
    /// home of this process, else `.claude` in `home`.
    private static func claudeRoot(environment: [String: String], home: String) -> URL {
        if let configured = environment["CLAUDE_CONFIG_DIR"].map(expandingTilde), configured.hasPrefix("/") {
            return URL(filePath: configured, directoryHint: .isDirectory)
        }
        return URL(filePath: home, directoryHint: .isDirectory).appending(path: ".claude", directoryHint: .isDirectory)
    }

    /// The home folder of this process, without a trailing slash.
    private static var processHome: String {
        let path = FileManager.default.homeDirectoryForCurrentUser.path(percentEncoded: false)
        return path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
    }

    /// `path` with a leading `~` made the home of this process and `~name` the home of that user; a user that is
    /// not known leaves it as it is.
    private static func expandingTilde(_ path: String) -> String {
        guard path.hasPrefix("~") else { return path }
        let rest = path.dropFirst()
        let user = rest.prefix { $0 != "/" }
        let tail = rest.dropFirst(user.count)
        if user.isEmpty { return processHome + tail }
        guard let entry = getpwnam(String(user)), let directory = entry.pointee.pw_dir else { return path }
        return String(cString: directory) + tail
    }
}
