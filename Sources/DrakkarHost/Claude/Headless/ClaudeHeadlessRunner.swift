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

/// Runs `claude` once without a terminal on this machine, and removes what its sessions left.
package struct ClaudeHeadlessRunner: AgentHeadlessRunning {
    private let runner: any ProcessRunner
    private let versionTimeout: Duration
    private let locate: @Sendable (_ configuredPath: String?) async -> AgentLocation
    private let proxy: @Sendable () async -> AgentProxy?

    /// Creates the runner.
    ///
    /// - Parameters:
    ///   - runner: Runs `claude`.
    ///   - versionTimeout: How long `claude --version` may take before the run is refused.
    ///   - proxy: The proxy Drakkar sets for this machine's agents, read at each run; it goes into the run's
    ///     `--settings`, over the proxy of the user's settings. `nil` leaves the run that one.
    ///   - locate: Finds `claude` by the path from Settings, or where the machine keeps it when that is `nil`;
    ///     asked only after the `PATH` of the run.
    package init(
        runner: any ProcessRunner,
        versionTimeout: Duration = .seconds(5),
        proxy: @escaping @Sendable () async -> AgentProxy? = { nil },
        locate: @escaping @Sendable (_ configuredPath: String?) async -> AgentLocation
    ) {
        self.runner = runner
        self.versionTimeout = versionTimeout
        self.proxy = proxy
        self.locate = locate
    }

    package func runHeadless(_ request: AgentHeadlessRequest) -> AsyncThrowingStream<AgentHeadlessEvent, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await run(request) { continuation.yield($0) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    package func removeHeadlessSession(_ sessionID: String, ranIn folder: URL, environment: [String: String]) async {
        // The id comes from a record a tool with a shell could change: only a real id may name files here.
        guard UUID(uuidString: sessionID) != nil else { return }
        let claude = ClaudeFolders(root: Self.claudeRoot(environment: environment, home: Self.processHome))
        for projectFolder in claude.projectFolders(for: folder) {
            let session = projectFolder.appending(path: sessionID, directoryHint: .isDirectory)
            let transcript = projectFolder.appending(path: "\(sessionID).jsonl", directoryHint: .notDirectory)
            try? FileManager.default.removeItem(at: transcript)
            try? FileManager.default.removeItem(at: session)
        }
    }

    private func run(_ request: AgentHeadlessRequest, emit: @Sendable (AgentHeadlessEvent) -> Void) async throws {
        var settings = Self.settingsVariables(environment: request.environment)
        let proxy = await proxy()?.variables ?? [:]
        // The run's `--settings` carries Drakkar's proxy, over its environment: the user's is left out of that.
        if !proxy.isEmpty { settings = settings.filter { !ClaudeSettingsEnvironment.proxyNames.contains($0.key) } }
        let variables = ClaudeHeadlessEnvironment.variables(
            of: request,
            sessions: [ClaudeAgent.sessionVariables],
            settings: settings
        )
        let program = try await findProgram(for: request, variables: variables)
        try await checkVersion(of: program, variables: variables)
        let place = try Self.place(of: request)
        defer { try? FileManager.default.removeItem(atPath: place.files) }
        let files = try ClaudeRunFiles(servers: request.mcpServers, automation: place.folder, files: place.files)
        let folderEntries = try? FileManager.default.contentsOfDirectory(atPath: place.folder)
        var settingsFile: String?
        if !proxy.isEmpty {
            settingsFile = try ClaudeRunFiles.writeSettings(
                ClaudeHeadlessSettings.text(for: request, place: place, folderEntries: folderEntries, env: proxy),
                in: place.files
            )
        }
        var process = ProcessRequest(
            executable: program,
            arguments: try ClaudeHeadlessCommand.arguments(
                for: request,
                place: place,
                folderEntries: folderEntries,
                mcpConfig: files.mcpConfig,
                plugin: files.plugin,
                settingsFile: settingsFile
            ),
            currentDirectory: URL(filePath: place.folder, directoryHint: .isDirectory),
            environment: variables,
            input: Data(request.prompt.utf8),
            timeout: request.timeout
        )
        process.inheritsEnvironment = false
        // The stdio servers go with it, whatever stops the run.
        process.stopsProcessGroup = true

        var parser = ClaudeStreamParser(servers: request.mcpServers.map(\.name))
        var errorOutput = Data()
        for try await event in runner.stream(process) {
            switch event {
            case .stdout(let data):
                emit(.output(data))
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
        for request: AgentHeadlessRequest,
        variables: [String: String]
    ) async throws(AgentHeadlessRefusal) -> String {
        let configured = request.configuredProgram.flatMap { $0.isEmpty ? nil : $0 }
        if configured == nil,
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
    private func checkVersion(of program: String, variables: [String: String]) async throws(AgentHeadlessRefusal) {
        var request = ProcessRequest(
            executable: program,
            arguments: ["--version"],
            environment: variables,
            timeout: versionTimeout
        )
        request.inheritsEnvironment = false
        let output = try? await runner.run(request)
        try ClaudeHeadlessProgram.check(
            version: output.flatMap { $0.succeeded ? ClaudeHeadlessProgram.version(in: $0.stdoutText) : nil }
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
        let home = environment["HOME"].flatMap { $0.hasPrefix("/") ? $0 : nil } ?? processHome
        let settings = ClaudeFolders(root: claudeRoot(environment: environment, home: home)).settings
        guard let data = try? StoredFile.read(settings) else { return [:] }
        return ClaudeSettingsEnvironment.variables(fromSettings: data)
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
