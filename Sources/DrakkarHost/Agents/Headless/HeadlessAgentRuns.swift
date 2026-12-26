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

protocol HeadlessOutputReader {
    /// Whether the agent waits for something that is not coming: its run is stopped.
    var hasGivenUp: Bool { get }

    mutating func consume(_ chunk: Data) -> [AgentHeadlessEvent]

    mutating func finish(exitStatus: Int32, errorOutput: Data) -> AgentHeadlessResult
}

extension HeadlessOutputReader {
    var hasGivenUp: Bool { false }
}

struct HeadlessAgentRuns: Sendable {
    let program: AgentHeadlessProgram
    let runner: any ProcessRunner
    let versionTimeout: Duration
    let locate: @Sendable (_ configuredPath: String?) async -> AgentLocation
    let searchesPath: Bool

    static func events(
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

    func checkedProgram(
        configured: String?,
        variables: [String: String],
        purpose: String,
        stop: ProcessStop? = nil
    ) async throws(AgentHeadlessRefusal) -> String {
        let path = try await find(configured: configured, variables: variables)
        // In the run's environment, not the host's: a program that needs an interpreter from the user's `PATH`
        // cannot even tell its version without it.
        var request = ProcessRequest(
            executable: path,
            arguments: ["--version"],
            environment: variables,
            timeout: versionTimeout
        )
        request.inheritsEnvironment = false
        request.stop = stop
        let output = try? await runner.run(request)
        try program.check(
            version: output.flatMap { $0.succeeded ? program.version($0.stdoutText) : nil },
            purpose: purpose
        )
        return path
    }

    /// `PATH` goes before ``locate``: the user's interactive shell knows a program its login shell may not.
    private func find(
        configured: String?,
        variables: [String: String]
    ) async throws(AgentHeadlessRefusal) -> String {
        let configured = configured.flatMap { $0.isEmpty ? nil : $0 }
        if configured == nil, searchesPath,
            let found = program.search(path: variables["PATH"], isExecutable: Self.isExecutableFile)
        {
            // A relative folder of `PATH` names a program in this process's folder, not in the run's.
            return URL(filePath: found).path(percentEncoded: false)
        }
        switch await locate(configured) {
        case .found(let program):
            return program.path(percentEncoded: false)
        case .notFound(let configuredPath):
            throw program.notFound(configuredPath: configuredPath)
        }
    }

    func follow(
        _ process: ProcessRequest,
        reader: some HeadlessOutputReader,
        outputsStdout: Bool = true,
        emit: @Sendable (AgentHeadlessEvent) -> Void
    ) async throws {
        var (process, reader) = (process, reader)
        // Its own: a caller whose stop came expects no reason, and a run that gave up has one to tell.
        let stop = ProcessStop()
        process.stop?.whenStopped { stop.stop() }
        process.stop = stop
        var errorOutput = Data()
        for try await event in runner.stream(process) {
            switch event {
            case .stdout(let data):
                if outputsStdout { emit(.output(data)) }
                reader.consume(data).forEach(emit)
                if reader.hasGivenUp { stop.stop() }
            case .stderr(let data):
                emit(.output(data))
                errorOutput.append(data)
            case .exited(let status):
                emit(.finished(reader.finish(exitStatus: status, errorOutput: errorOutput)))
            }
        }
    }

    // MARK: - Folders and files

    static func place(of request: AgentHeadlessRequest) throws(AgentHeadlessRefusal) -> AgentHeadlessPlace {
        try AgentHeadlessPlace(
            folder: PathKey.real(request.folder),
            data: PathKey.real(request.dataFolder),
            files: PathKey.real(request.filesFolder),
            project: request.project.map(PathKey.real(_:)),
            isFolder: isFolder
        )
    }

    static func place(of session: AgentSessionRequest) throws(AgentHeadlessRefusal) -> AgentHeadlessPlace {
        try AgentHeadlessPlace(
            folder: PathKey.real(session.folder),
            data: PathKey.real(session.dataFolder),
            files: PathKey.real(session.filesFolder),
            project: session.project.map(PathKey.real(_:)),
            isFolder: isFolder
        )
    }

    static func place(of request: AgentAskRequest, sessions: String? = nil)
        throws(AgentHeadlessRefusal) -> (copy: String, files: String)
    {
        let copy = PathKey.real(request.copy)
        let files = PathKey.real(request.filesFolder)
        guard isFolder(copy) else { throw unusable("The copy's folder is gone: \(copy)") }
        for folder in [copy, sessions].compactMap(\.self) where PathKey.isWithin(files, folder) {
            throw unusable("The files of a question must stay outside \(folder).")
        }
        try makeFolder(files)
        return (copy, files)
    }

    static func makeFolder(_ path: String) throws(AgentHeadlessRefusal) {
        do {
            try FileManager.default.createDirectory(
                atPath: path,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        } catch {
            throw notWritten(error)
        }
    }

    static func notWritten(_ error: any Error) -> AgentHeadlessRefusal {
        AgentHeadlessRefusal(
            cause: .filesNotWritten,
            description: "The run's files could not be written: \(ErrorText.of(error))"
        )
    }

    static func isFolder(_ path: String) -> Bool {
        var info = stat()
        return stat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
    }

    private static func unusable(_ description: String) -> AgentHeadlessRefusal {
        AgentHeadlessRefusal(cause: .unusableFolder, description: description)
    }

    private static func isExecutableFile(_ path: String) -> Bool {
        var info = stat()
        return stat(path, &info) == 0 && info.st_mode & S_IFMT != S_IFDIR && access(path, X_OK) == 0
    }
}
