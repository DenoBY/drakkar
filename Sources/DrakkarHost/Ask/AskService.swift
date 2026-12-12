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
                let task = Task { await ask(question, into: stream) }
                guard await runs.add(id, task) else {
                    task.cancel()
                    await task.value
                    return
                }
                await withTaskCancellationHandler {
                    await task.value
                } onCancel: {
                    task.cancel()
                }
                await runs.remove(id, task)
            }
        case .stop(let id):
            await runs.stop(id)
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
    /// A question stopped midway ends only once its agent's program is gone: the program gets SIGKILL at the grace,
    /// and its session may be resumed after.
    private func ask(_ question: AskQuestion, into stream: LiveStream) async {
        let lines = LineWriter(stream: stream)
        defer { stream.finish() }
        guard let agent = parts.agents[question.agent] else {
            await lines.write(.failed(reason: "\(question.agent.name) can't answer questions here.", output: ""))
            return
        }
        let request = AgentAskRequest(
            copy: URL(filePath: question.copy, directoryHint: .isDirectory),
            filesFolder: folders.runFiles(),
            question: question.text,
            session: question.session,
            configuredProgram: await parts.agentPrograms()[question.agent],
            environment: await parts.environment(),
            terminationGrace: parts.stopGrace
        )
        guard !Task.isCancelled else { return }
        var answer = Answer(agent: question.agent, copy: question.copy)
        do {
            for try await event in agent.ask(request) {
                if let line = answer.take(event) { await lines.write(line) }
            }
        } catch let refusal as AgentHeadlessRefusal {
            answer.ended = true
            let line: AskLine =
                refusal.cause == .programNotFound
                ? .programNotFound(reason: refusal.description) : .failed(reason: refusal.description, output: "")
            await lines.write(line)
        } catch let error where !Task.isCancelled {
            answer.ended = true
            await lines.write(answer.failure("\(question.agent.name) stopped: \(error)"))
        } catch {
            // Stopped: what the program did since is no failure.
        }
        guard !answer.ended else { return }
        if Task.isCancelled {
            await waitForKill()
        } else {
            await lines.write(answer.failure("\(question.agent.name) ended without a result."))
        }
    }

    /// What a question's agent said so far, and the lines its events make.
    private struct Answer {
        let agent: AgentKind
        /// The copy's root, which the files the agent reads are told from.
        let copy: String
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
                return failure(result.failureReason ?? "\(agent.name) ended with status \(result.exitStatus).")
            case .toolUse(let name, let detail?) where name == Self.readTool:
                return Self.path(detail, inCopyAt: copy).map(AskLine.reading)
            case .toolUse, .toolRefused: return nil
            }
        }

        /// The agent's tool that reads a file.
        private static let readTool = "Read"

        /// The path of `file` from the copy's root at `root`; `nil` for a file outside it.
        static func path(_ file: String, inCopyAt root: String) -> String? {
            let prefix = root.hasSuffix("/") ? root : root + "/"
            guard file.hasPrefix(prefix), file.count > prefix.count else { return nil }
            return String(file.dropFirst(prefix.count))
        }

        /// The failure for `reason`, with what the program printed.
        func failure(_ reason: String) -> AskLine {
            .failed(reason: reason, output: output.lossyUTF8)
        }
    }

    /// Waits until the program of a stopped question has surely gone: its runner kills it at the grace.
    private func waitForKill() async {
        let grace = parts.stopGrace
        // The question's task is cancelled already, and a sleep in it would end at once.
        await Task { try? await Task.sleep(for: grace + Self.killMargin) }.value
    }

    /// How long after the grace a killed program is taken as gone.
    private static let killMargin = Duration.milliseconds(250)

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
    private var running: [UUID: Task<Void, Never>] = [:]
    /// Questions answered whose stream has not started yet.
    private var expected: Set<UUID> = []
    /// Expected questions a stop came for before their stream started.
    private var stopped: Set<UUID> = []

    /// Notes a question about to be answered.
    func expect(_ id: UUID) {
        expected.insert(id)
    }

    /// Adds the work of a question whose stream started.
    ///
    /// - Returns: False when a stop came first: the work must not run.
    func add(_ id: UUID, _ task: Task<Void, Never>) -> Bool {
        expected.remove(id)
        guard stopped.remove(id) == nil else { return false }
        running[id] = task
        return true
    }

    /// Drops the work of a question that ended.
    func remove(_ id: UUID, _ task: Task<Void, Never>) {
        if running[id] == task { running[id] = nil }
    }

    /// Stops a question and waits for its end.
    func stop(_ id: UUID) async {
        if let task = running.removeValue(forKey: id) {
            task.cancel()
            await task.value
        } else if expected.remove(id) != nil {
            stopped.insert(id)
        }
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
    static let currentVersion = 1
    static let name = "Ask conversations"
    /// The folder the files go in, in the host's data folder.
    static let folderName = "ask-conversations"

    var version = Self.currentVersion
    /// The project's root, for whoever opens the file.
    var root: String
    var conversations: [AskConversation]

    private enum CodingKeys: String, CodingKey {
        case version, root, conversations
    }

    init(root: String) {
        self.root = root
        conversations = []
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decode(Int.self, forKey: .version)
        root = try container.decode(String.self, forKey: .root)
        // A conversation this Drakkar cannot read costs only itself.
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
