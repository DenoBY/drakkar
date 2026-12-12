import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The `lsp.*` group: language servers the host runs for its clients' editors.
///
/// A server is a program of the machine's runner with stdin streamed in (``ProcessInput``): its stdout goes on a live
/// stream under the connection's credits, the client's stream goes to its stdin as fast as the server reads it. It
/// is the connection's: it stops when the connection ends, `lsp.close` stops it, and the end of its stdout ends the
/// stream. Whether a project's servers may run at all the client asks its user, as it does on a Mac.
struct LanguageServerService: CallService {
    let setup: LanguageServerSetup
    let processes: any ProcessRunner
    let runs: LanguageServerRuns
    let indexes: LanguageServerIndexes

    /// The longest `lsp.stderr` waits for a server's stderr to close.
    static let longestErrorWait: Duration = .seconds(10)

    var group: String { "lsp" }

    func answer(_ call: HostCall) async throws -> CallReply {
        let request = try call.params(LanguageServerCall.self)
        guard request.method == call.method else {
            throw RPCErrorObject(code: RPCErrorObject.invalidParams, message: "params of another method")
        }
        switch request {
        case .find(let programs):
            return .value(find(programs))
        case .projectRoot(let file, let repositoryRoot, let markers):
            return .value(LanguageServerRoot(root: Self.projectRoot(of: file, in: repositoryRoot, markers: markers)))
        case .open(let id, let launch, let inputStream):
            return try await open(id, launch, input: await call.connection.inboundStream(inputStream))
        case .close(let id):
            await runs.stop(id)
            return .value(Empty())
        case .stderr(let id, let waitMilliseconds):
            let wait = min(.milliseconds(max(waitMilliseconds, 0)), Self.longestErrorWait)
            return .value(LanguageServerErrors(text: await runs.errors(of: id, waitingUpTo: wait)))
        }
    }

    private func find(_ programs: [String]) -> LanguageServerSearch {
        let environment = setup.environment()
        var found: [String: String] = [:]
        for name in programs {
            if let path = setup.program(named: name, in: environment) { found[name] = path }
        }
        return LanguageServerSearch(
            home: setup.home,
            cacheFolder: setup.cacheFolder,
            processId: setup.processId,
            programs: found
        )
    }

    /// Starts a server once its answer goes: a live stream that ends with its stdout.
    private func open(_ id: UUID, _ launch: LanguageServerLaunch, input: InboundStream) async throws -> CallReply {
        guard launch.executable.hasPrefix("/"), LanguageServerSetup.isProgram(launch.executable) else {
            throw HostError.refused(.notInstalled)
        }
        guard LanguageServerSetup.isFolder(launch.directory) else { throw HostError.notFound }
        // Known before the answer goes: a close that comes before the stream starts still stops it. A close or a
        // cancel that came before this call got here, as calls run side by side, starts nothing.
        guard await runs.expect(id) else { throw HostError.cancelled }
        do {
            try Task.checkCancellation()
        } catch {
            await runs.stop(id)
            throw error
        }
        indexes.noteStart(language: launch.language, root: launch.directory)
        let program = program(for: launch)
        return .live { stream in
            let work = Task { await run(program, id: id, input: input, output: stream) }
            guard await runs.add(id, work) else {
                work.cancel()
                await work.value
                stream.finish()
                return
            }
            await withTaskCancellationHandler {
                await work.value
            } onCancel: {
                work.cancel()
            }
        }
    }

    /// The program of a server: the host's environment with `PATH` searched as its programs are found, the launch's
    /// variables on top.
    private func program(for launch: LanguageServerLaunch) -> ProcessRequest {
        let path = setup.searchPath(in: setup.environment()).joined(separator: ":")
        var request = ProcessRequest(
            executable: launch.executable,
            arguments: launch.arguments,
            currentDirectory: URL(filePath: launch.directory, directoryHint: .isDirectory),
            environment: ["PATH": path].merging(launch.environment) { $1 },
            terminationGrace: setup.stopGrace
        )
        request.streamedInput = ProcessInput()
        return request
    }

    /// Runs a server until its stdout ends, the client stops it, or the connection ends; then ends its stream.
    private func run(_ request: ProcessRequest, id: UUID, input: InboundStream, output: LiveStream) async {
        guard let stdin = request.streamedInput else { return }
        let feeding = Task {
            // A chunk counts as processed once the next is asked for, after the server took this one: a server that
            // reads slowly holds the client back by the connection's window.
            do {
                for try await chunk in input {
                    await stdin.write(chunk.bytes)
                    if chunk.flags.contains(.end) { break }
                }
            } catch {
                // The connection ended: so does the server, below.
            }
            stdin.close()
        }
        do {
            for try await event in processes.stream(request) {
                switch event {
                case .stdout(let bytes): try await output.write(Array(bytes))
                case .stderr(let bytes): await runs.noteErrors(Array(bytes), of: id)
                case .exited: break
                }
            }
        } catch let error as ProcessError {
            await runs.noteErrors(Array("could not start: \(error)".utf8), of: id)
        } catch {
            // Stopped, or the connection ended: leaving the iteration stops the program.
        }
        feeding.cancel()
        stdin.end()
        await runs.end(id)
        output.finish()
    }

    /// The root of the project `file` belongs to: the nearest folder with one of `markers`, never above
    /// `repositoryRoot`; the repository's root without markers.
    static func projectRoot(of file: String, in repositoryRoot: String, markers: [String]) -> String {
        guard !markers.isEmpty else { return repositoryRoot }
        let directory = LanguageServerSetup.isFolder(file) ? file : ProjectRoot.parent(of: file)
        return ProjectRoot.resolve(directory: directory, repositoryRoot: repositoryRoot) { folder in
            markers.contains { FileManager.default.fileExists(atPath: folder + "/" + $0) }
        }
    }
}

/// The language servers of a host by the id their client gave: `lsp.close` stops the right one from any
/// connection, and `lsp.stderr` reads what a server wrote after it ended.
actor LanguageServerRuns {
    private struct Run {
        var work: Task<Void, Never>?
        var errors = ErrorLines()
        var ended = false
        /// Calls of `lsp.stderr` waiting for the server's end.
        var waiting: [AsyncStream<Void>.Continuation] = []
    }

    /// Servers that ended kept for what they wrote to stderr, besides the running ones.
    static let endedKept = 16
    /// Closes of servers not started yet kept at most: a close of an id no open ever names must not stay for ever.
    static let earlyStopsKept = 64

    private var runs: [UUID: Run] = [:]
    /// Servers a close stopped before their stream started, or before their open came, the oldest first.
    private var stoppedEarly: [UUID] = []
    /// Ended servers, the oldest first.
    private var ended: [UUID] = []

    /// Notes a server about to be answered.
    ///
    /// - Returns: False when a close of it came first: it must not start.
    func expect(_ id: UUID) -> Bool {
        if stopsEarly(id) { return false }
        runs[id] = Run()
        return true
    }

    /// Adds the work of a server whose stream started.
    ///
    /// - Returns: False when a close already stopped it: the work must not run.
    func add(_ id: UUID, _ work: Task<Void, Never>) -> Bool {
        guard !stopsEarly(id) else {
            runs[id] = nil
            return false
        }
        runs[id, default: Run()].work = work
        return true
    }

    func noteErrors(_ bytes: [UInt8], of id: UUID) {
        runs[id]?.errors.append(bytes)
    }

    /// Notes that a server ended: what it wrote is all there is.
    func end(_ id: UUID) {
        guard var run = runs[id] else { return }
        run.ended = true
        run.work = nil
        for waiter in run.waiting { waiter.finish() }
        run.waiting = []
        runs[id] = run
        ended.append(id)
        while ended.count > Self.endedKept {
            runs[ended.removeFirst()] = nil
        }
    }

    /// Stops a server; one that has not started will not.
    ///
    /// One that ended stays among the last ``endedKept``: the client may still ask what it wrote, its stop and that
    /// question racing.
    func stop(_ id: UUID) {
        guard let run = runs[id] else {
            stopEarly(id)
            return
        }
        if run.ended {
            return
        } else if let work = run.work {
            work.cancel()
        } else {
            runs[id] = nil
            stopEarly(id)
        }
    }

    private func stopEarly(_ id: UUID) {
        stoppedEarly.append(id)
        if stoppedEarly.count > Self.earlyStopsKept { stoppedEarly.removeFirst() }
    }

    /// Whether a close came before the server started; it is forgotten once told.
    private func stopsEarly(_ id: UUID) -> Bool {
        guard let index = stoppedEarly.firstIndex(of: id) else { return false }
        stoppedEarly.remove(at: index)
        return true
    }

    /// The last lines a server wrote to stderr, once it ended or after `wait`; empty for a server the host does not
    /// know.
    func errors(of id: UUID, waitingUpTo wait: Duration) async -> String {
        guard let run = runs[id] else { return "" }
        if !run.ended, wait > .zero {
            let (ending, waiter) = AsyncStream.makeStream(of: Void.self)
            runs[id]?.waiting.append(waiter)
            let timer = Task {
                try? await Task.sleep(for: wait)
                waiter.finish()
            }
            for await _ in ending {}
            timer.cancel()
        }
        return runs[id]?.errors.text ?? ""
    }
}

/// The end of what a program wrote to stderr: its last lines.
struct ErrorLines: Sendable {
    /// Lines given at most.
    static let lineLimit = 20
    /// Bytes kept at most: a server that prints progress without newlines does not grow it for as long as it runs.
    static let byteLimit = 16 * 1024

    private var bytes: [UInt8] = []

    mutating func append(_ more: [UInt8]) {
        bytes += more
        if bytes.count > Self.byteLimit { bytes.removeFirst(bytes.count - Self.byteLimit) }
    }

    /// The last ``lineLimit`` lines, trimmed; a character cut by the limit reads as U+FFFD.
    var text: String {
        // A cut character must not cost the lines around it.
        // swiftlint:disable:next optional_data_string_conversion
        let lines = String(decoding: bytes, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false)
        return lines.suffix(Self.lineLimit).joined(separator: "\n").trimming(.whitespacesAndNewlines)
    }
}
