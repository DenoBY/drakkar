import DrakkarLocalFiles
import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The `ask.*` group: questions to an agent about the code of a copy on this machine, and the conversations they
/// make, one file per project in `ask-conversations/`.
struct AskService: CallService {
    let parts: AskParts
    let folders: AskFolders
    let conversations: ProjectFileStore<AskConversationsFile>
    let runs: AskRuns

    var group: String { "ask" }

    /// How much of what an agent printed besides its answer a failure keeps, from its end.
    static let outputLimit = 32 * 1024

    func answer(_ call: HostCall) async throws -> CallReply {
        let request = try call.params(AskCall.self)
        guard request.method == call.method else {
            throw RPCErrorObject(code: RPCErrorObject.invalidParams, message: "params of another method")
        }
        switch request {
        case .question(let question, let id):
            await runs.expect(id)
            let runs = runs
            return .live { stream in
                let stop = ProcessStop()
                let run = await runs.add(id) {
                    AskRuns.Run(task: Task { await ask(question, stop: stop, into: stream) }, stop: stop)
                }
                guard let run else {
                    stream.finish()
                    return
                }
                await withTaskCancellationHandler {
                    _ = await run.task.value
                } onCancel: {
                    // swiftlint:disable:next unowned_task - a hop into the actor
                    Task { _ = await runs.stop(id) }
                }
                await runs.remove(id, run.task)
            }
        case .stop(let id):
            guard await runs.stop(id) else { throw HostError.internal }
            return .value(Empty())
        case .conversations(let project):
            return .streamed(await conversations.content(of: project).conversations)
        case .save(let project, let conversation):
            await conversations.change(project) { file in
                var file = file
                file.keep(conversation)
                return file
            }
            return .value(Empty())
        case .delete(let project, let sessionID):
            await conversations.change(project) { file in
                var file = file
                file.conversations.removeAll { $0.sessionID == sessionID }
                return file
            }
            return .value(Empty())
        }
    }

    /// Asks `question` and writes what comes of it to `stream`, which it then ends.
    ///
    /// After `stop` it writes nothing more, and ends once its agent's program is gone: its session may be resumed then.
    ///
    /// - Returns: False when it was cancelled before the program of the stopped question was gone.
    private func ask(_ question: AskQuestion, stop: ProcessStop, into stream: LiveStream) async -> Bool {
        let lines = LineWriter(stream: stream)
        defer { stream.finish() }
        guard let agent = parts.agents[question.agent] else {
            await lines.write(.failed(reason: "\(question.agent.displayName) can't answer questions here.", output: ""))
            return true
        }
        let request = AgentAskRequest(
            copy: URL(filePath: question.copy, directoryHint: .isDirectory),
            filesFolder: folders.runFiles(),
            question: question.text,
            session: question.session,
            model: question.model,
            configuredProgram: await parts.agentPrograms()[question.agent],
            environment: await parts.environment(),
            terminationGrace: parts.stopGrace,
            stop: stop
        )
        guard !stop.isStopped else { return true }
        var answer = Answer(agent: question.agent)
        do {
            for try await event in agent.ask(request) where !stop.isStopped {
                if let line = answer.take(event) { await lines.write(line) }
            }
        } catch let refusal as AgentHeadlessRefusal where !stop.isStopped {
            answer.ended = true
            let line: AskLine =
                refusal.cause == .programNotFound
                ? .programNotFound(reason: refusal.description) : .failed(reason: refusal.description, output: "")
            await lines.write(line)
        } catch let error where !stop.isStopped {
            answer.ended = true
            await lines.write(answer.failure("\(question.agent.displayName) stopped: \(ErrorText.of(error))"))
        } catch {
            // Stopped: what the program did since is no failure.
        }
        if !answer.ended, !stop.isStopped {
            await lines.write(answer.failure("\(question.agent.displayName) ended without a result."))
        }
        return !Task.isCancelled
    }

    /// What a question's agent said so far, and the lines its events make.
    private struct Answer {
        let agent: AgentKind
        /// The end of what its program printed besides the answer.
        var output = Data()
        /// Whether the question reached its end, a failure included.
        var ended = false

        /// The line `event` makes, `nil` for none.
        mutating func take(_ event: AgentHeadlessEvent) -> AskLine? {
            switch event {
            case .started(let session): return .started(sessionID: session)
            case .textDelta(let text): return .textDelta(text)
            case .text(let text): return .text(text)
            case .output(let data):
                output.append(data)
                if output.count > AskService.outputLimit { output = Data(output.suffix(AskService.outputLimit)) }
                return nil
            case .finished(let result):
                ended = true
                guard result.isError else { return .finished }
                return failure(result.failureReason ?? "\(agent.displayName) ended with status \(result.exitStatus).")
            case .readingFiles: return .readingFiles
            case .readingEnded: return .notReading
            case .toolUse, .toolRefused: return nil
            }
        }

        /// The failure for `reason`, with what the program printed.
        func failure(_ reason: String) -> AskLine {
            .failed(reason: reason, output: output.lossyUTF8)
        }
    }

    /// Writes lines to a live stream; once a write fails, the rest go nowhere.
    private struct LineWriter: Sendable {
        let stream: LiveStream

        func write(_ line: AskLine) async {
            guard let encoded = try? RPCCoding.encoder.encode(line) else { return }
            try? await stream.write(Array(encoded) + [UInt8(ascii: "\n")])
        }
    }
}

/// The questions under way, by the id their asker gave them.
actor AskRuns {
    /// A question under way.
    struct Run: Sendable {
        /// Asks the question; false when it was cancelled before the program of the stopped question was gone.
        let task: Task<Bool, Never>
        /// Stops the question's agent.
        let stop: ProcessStop
    }

    /// How long after its stop a question's program may take to be gone.
    private let stopLimit: Duration
    /// How long a question answered may wait for its stream: one whose connection dropped first never gets it.
    private let expectationLimit: Duration
    private var running: [UUID: Run] = [:]
    /// Questions a stop came for whose program may still run: whether it went within ``stopLimit``.
    private var stopping: [UUID: Task<Bool, Never>] = [:]
    /// Questions answered whose stream has not started yet, each with the timer that forgets it.
    private var expected: [UUID: Task<Void, Never>] = [:]
    /// Expected questions a stop came for before their stream started.
    private var stopped: Set<UUID> = []

    init(stopLimit: Duration, expectationLimit: Duration = .seconds(60)) {
        self.stopLimit = stopLimit
        self.expectationLimit = expectationLimit
    }

    /// Whether it keeps anything of questions whose stream has not started.
    var awaitsStreams: Bool {
        !expected.isEmpty || !stopped.isEmpty
    }

    /// Notes a question about to be answered, until its stream starts or ``expectationLimit`` passes.
    func expect(_ id: UUID) {
        let limit = expectationLimit
        expected[id] = Task {
            guard (try? await Task.sleep(for: limit)) != nil else { return }
            forget(id)
        }
    }

    /// Adds the work `start` makes for a question whose stream started.
    ///
    /// - Returns: The work; `nil` when a stop came first, and none was made.
    func add(_ id: UUID, _ start: @Sendable () -> Run) -> Run? {
        expected.removeValue(forKey: id)?.cancel()
        guard stopped.remove(id) == nil else { return nil }
        let run = start()
        running[id] = run
        return run
    }

    /// Drops the work of a question that ended.
    func remove(_ id: UUID, _ task: Task<Bool, Never>) {
        if running[id]?.task == task { running[id] = nil }
    }

    /// Stops a question and waits until its program is gone; a question another stop came for first, too.
    ///
    /// - Returns: False when the program was not gone within ``stopLimit``: the question's work is cancelled then.
    func stop(_ id: UUID) async -> Bool {
        if let run = running.removeValue(forKey: id) {
            // A task of its own: the time limit ends at once for a cancelled caller, such as a stop whose connection
            // dropped.
            let ending = Task { [stopLimit] in await Self.end(run, within: stopLimit) }
            stopping[id] = ending
            let gone = await ending.value
            stopping[id] = nil
            return gone
        }
        if let ending = stopping[id] { return await ending.value }
        if expected[id] != nil { stopped.insert(id) }
        return true
    }

    private func forget(_ id: UUID) {
        expected[id] = nil
        stopped.remove(id)
    }

    private static func end(_ run: Run, within limit: Duration) async -> Bool {
        run.stop.stop()
        if let gone = await TimeLimit.run(within: limit, { await run.task.value }) { return gone }
        run.task.cancel()
        return false
    }
}

/// Where a host keeps the files of each question's run, which go with it.
struct AskFolders: Sendable {
    /// The folder of the runs' files, one folder each run; `nil` for runs in the temporary folder.
    let runs: URL?

    /// The folders in the host's data folder `folder`; `nil` keeps each run's files in the temporary folder.
    init(in folder: URL?) {
        runs = folder?.appending(path: "ask-runs", directoryHint: .isDirectory)
        // A run's files go with it; those of a run a crash cut off hold its settings.
        if let runs { try? FileManager.default.removeItem(at: runs) }
    }

    /// A new folder for the files of one run.
    func runFiles() -> URL {
        let name = UUID().uuidString.lowercased()
        guard let runs else {
            return FileManager.default.temporaryDirectory.appending(
                path: "drakkar-ask-\(name)",
                directoryHint: .isDirectory
            )
        }
        return runs.appending(path: name, directoryHint: .isDirectory)
    }
}

/// What a project's file in `ask-conversations/` holds.
struct AskConversationsFile: ProjectFileContent {
    enum Versions: Int, DataFileVersions {
        case v1 = 1

        static let kind = DataFileKind.userData

        func upgraded(_ file: JSONValue) -> JSONValue? {
            switch self {
            case .v1: nil
            }
        }
    }

    static let name = "Ask conversations"
    /// The folder the files go in, in the host's data folder.
    static let folderName = "ask-conversations"

    /// The project's root, for whoever opens the file.
    var root: String
    var conversations: [AskConversation]

    private enum CodingKeys: String, CodingKey {
        case root, conversations
    }

    init(root: String) {
        self.root = root
        conversations = []
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        root = try container.decode(String.self, forKey: .root)
        conversations = try container.decodeEachIfPresent(AskConversation.self, forKey: .conversations) ?? []
    }

    var isEmpty: Bool { conversations.isEmpty }

    /// Keeps `conversation` in place of the one of its session, else after the others.
    mutating func keep(_ conversation: AskConversation) {
        if let index = conversations.firstIndex(where: { $0.sessionID == conversation.sessionID }) {
            conversations[index] = conversation
        } else {
            conversations.append(conversation)
        }
    }
}
