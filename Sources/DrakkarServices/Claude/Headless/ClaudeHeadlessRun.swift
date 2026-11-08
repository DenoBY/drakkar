import DrakkarModel
import Foundation

/// Runs `claude` once without a terminal.
struct ClaudeHeadlessRun: Sendable {
    /// The first version with the settings that block reading and writing outside the folders of a run, and with
    /// every sandbox setting of a run with commands.
    static let minimumVersion = "2.1.314"
    private static let programName = "claude"

    let locator: any AgentLocator
    let runner: any ProcessRunner
    /// How long `claude --version` may take before the run is refused.
    let versionTimeout: Duration

    /// Starts the run; see ``AgentAdapter/runHeadless(_:)``.
    func stream(_ request: AgentHeadlessRequest) -> AsyncThrowingStream<AgentHeadlessEvent, any Error> {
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

    private func run(_ request: AgentHeadlessRequest, emit: @Sendable (AgentHeadlessEvent) -> Void) async throws {
        let settings = ClaudeSettingsEnvironment.variables(environment: request.environment)
        let variables = ClaudeHeadlessEnvironment.variables(of: request, settings: settings)
        let program = try await findProgram(for: request, variables: variables)
        try await checkVersion(of: program, variables: variables)
        let place = try ClaudeHeadlessPlace(request)
        defer { try? FileManager.default.removeItem(atPath: place.files) }
        let files = try ClaudeHeadlessFiles(writing: request, place: place)
        var process = ProcessRequest(
            executable: program.path(percentEncoded: false),
            arguments: try ClaudeHeadlessCommand.arguments(
                for: request,
                place: place,
                mcpConfig: files.mcpConfig,
                plugin: files.plugin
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

    /// Finds `claude`: the path from Settings, then the `PATH` of the run, then where the locator looks.
    ///
    /// `PATH` goes before the locator: the user's interactive shell knows a `claude` its login shell may not.
    private func findProgram(
        for request: AgentHeadlessRequest,
        variables: [String: String]
    ) async throws(AgentHeadlessRefusal) -> URL {
        let configured = request.configuredProgram.flatMap { $0.isEmpty ? nil : $0 }
        if configured == nil, let found = Self.search(path: variables["PATH"]) { return found }
        switch await locator.locate(configuredPath: configured) {
        case .found(let program):
            return program
        case .notFound(let configuredPath):
            let problem = configuredPath.map { "\($0) is not a program" } ?? "\(Self.programName) was not found"
            throw AgentHeadlessRefusal(
                cause: .programNotFound,
                description: "Claude Code can't start: \(problem). Check Settings or install it."
            )
        }
    }

    private static func search(path: String?) -> URL? {
        for folder in (path ?? "").split(separator: ":") {
            let candidate = (String(folder) as NSString).appendingPathComponent(programName)
            if LoginShellClaudeLocator.isExecutableFile(candidate) { return URL(filePath: candidate) }
        }
        return nil
    }

    /// Refuses a `claude` that cannot keep the agent in its folders, or that does not say what it is.
    ///
    /// In the run's environment, not the app's: a `claude` that needs an interpreter from the user's `PATH`
    /// cannot even tell its version without it.
    private func checkVersion(of program: URL, variables: [String: String]) async throws(AgentHeadlessRefusal) {
        var request = ProcessRequest(
            executable: program.path(percentEncoded: false),
            arguments: ["--version"],
            environment: variables,
            timeout: versionTimeout
        )
        request.inheritsEnvironment = false
        let output = try? await runner.run(request)
        let version = output.flatMap { $0.succeeded ? LoginShellClaudeLocator.version(in: $0.stdoutText) : nil }
        guard let version else {
            throw AgentHeadlessRefusal(
                cause: .versionUnknown,
                description: "Claude Code did not tell its version, and automations need "
                    + "\(Self.minimumVersion) or newer. Check that \(Self.programName) --version works."
            )
        }
        guard Self.isSupported(version) else {
            throw AgentHeadlessRefusal(
                cause: .versionTooOld,
                description: "Claude Code \(version) is too old: automations need \(Self.minimumVersion) or newer. "
                    + "Update it and run again."
            )
        }
    }

    /// Whether `version`, such as `2.1.317`, is at least ``minimumVersion``, number by number.
    static func isSupported(_ version: String) -> Bool {
        version.compare(minimumVersion, options: .numeric) != .orderedAscending
    }
}
