import DrakkarModel
import Synchronization

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

package struct CodexProgram: Sendable {
    package var executable: URL
    package var environment: [String: String]
    /// The options before its subcommand.
    package var options: [String]

    package init(executable: URL, environment: [String: String], options: [String] = []) {
        self.executable = executable
        self.environment = environment
        self.options = options
    }
}

struct CodexQuestion: Sendable {
    let method: String
    let parameters: JSONValue

    static func threads(after cursor: String?) -> CodexQuestion {
        CodexQuestion(
            method: "thread/list",
            parameters: [
                "cursor": cursor.map(JSONValue.string) ?? .null,
                "limit": 100,
                // By any other key Codex tells the folder a moved session started in, not the one it is in now.
                "sortKey": "recency_at",
                "sourceKinds": .array(CodexThread.listedSources.map(JSONValue.string)),
                // None named is every provider's; without the key, only the configured one's.
                "modelProviders": [],
            ]
        )
    }

    static func thread(_ id: String, withTurns: Bool) -> CodexQuestion {
        CodexQuestion(
            method: "thread/read",
            parameters: ["threadId": .string(id), "includeTurns": .bool(withTurns)]
        )
    }

    static func turns(of thread: String, before cursor: String? = nil, atMost most: Int) -> CodexQuestion {
        CodexQuestion(
            method: "thread/turns/list",
            parameters: [
                "threadId": .string(thread),
                "cursor": cursor.map(JSONValue.string) ?? .null,
                "limit": .number(Double(most)),
                "sortDirection": "desc",
                "itemsView": "full",
            ]
        )
    }

    static func startQueue(of thread: String) -> CodexQuestion {
        CodexQuestion(method: "thread/queue/start", parameters: ["threadId": .string(thread)])
    }

    static func queue(of thread: String) -> CodexQuestion {
        CodexQuestion(method: "thread/queue/list", parameters: ["threadId": .string(thread)])
    }

    static func turnNames(of thread: String, atMost most: Int) -> CodexQuestion {
        CodexQuestion(
            method: "thread/turns/list",
            parameters: [
                "threadId": .string(thread), "limit": .number(Double(most)), "sortDirection": "desc",
                "itemsView": "notLoaded",
            ]
        )
    }

    static func interrupt(turn: String, of thread: String) -> CodexQuestion {
        CodexQuestion(method: "turn/interrupt", parameters: ["threadId": .string(thread), "turnId": .string(turn)])
    }

    static func config(in folder: String) -> CodexQuestion {
        CodexQuestion(method: "config/read", parameters: ["includeLayers": false, "cwd": .string(folder)])
    }

    static let hooks = CodexQuestion(method: "hooks/list", parameters: ["cwds": ["/"]])
    static let loadedThreads = CodexQuestion(method: "thread/loaded/list", parameters: [:])

    static func features(after cursor: String?) -> CodexQuestion {
        CodexQuestion(method: "experimentalFeature/list", parameters: ["cursor": cursor.map(JSONValue.string) ?? .null])
    }

    static func models(after cursor: String?) -> CodexQuestion {
        CodexQuestion(method: "model/list", parameters: ["cursor": cursor.map(JSONValue.string) ?? .null])
    }

    static func setModel(_ model: String, effort: String?, ofThread thread: String) -> CodexQuestion {
        var settings: [String: JSONValue] = ["threadId": .string(thread), "model": .string(model)]
        settings["effort"] = effort.map(JSONValue.string)
        return CodexQuestion(method: "thread/settings/update", parameters: .object(settings))
    }

    static func rename(_ id: String, to name: String) -> CodexQuestion {
        CodexQuestion(method: "thread/name/set", parameters: ["threadId": .string(id), "name": .string(name)])
    }
}

enum CodexQuestionError: Error, Sendable, Hashable {
    case noProgram
    case ended
    case noAnswer
    case refused(String)
}

extension CodexQuestionError: UserFacingError {
    var sentence: String {
        switch self {
        case .noProgram: "Codex was not found on this machine."
        case .ended: "Codex stopped before it answered."
        case .noAnswer: "Codex did not answer in time."
        case .refused(let reason): "Codex refused: \(reason)"
        }
    }
}

extension CodexProgram {
    /// Asks `question` of a server started for it alone.
    func answer(to question: CodexQuestion, with processes: any ProcessRunner) async throws(CodexQuestionError)
        -> JSONValue
    {
        try await ownServer(with: processes).ask(question)
    }

    func answer(
        toAllPages page: @Sendable (_ cursor: String?) -> CodexQuestion,
        with processes: any ProcessRunner
    ) async throws(CodexQuestionError) -> [JSONValue] {
        try await ownServer(with: processes).rows(ofAllPages: page)
    }

    private func ownServer(with processes: any ProcessRunner) -> CodexShortServer {
        CodexShortServer(
            program: { self },
            processes: processes,
            limits: CodexShortServer.Limits(answer: .seconds(10), idle: .zero)
        )
    }
}

extension CodexShortServer {
    func rows(ofAllPages page: @Sendable (_ cursor: String?) -> CodexQuestion) async throws(CodexQuestionError)
        -> [JSONValue]
    {
        var rows: [JSONValue] = []
        var cursor: String?
        repeat {
            let answer = try await ask(page(cursor))
            guard let data = answer["data"]?.arrayValue else { throw .noAnswer }
            rows += data
            cursor = answer["nextCursor"]?.stringValue
        } while cursor != nil
        return rows
    }
}

actor CodexShortServer {
    struct Limits: Sendable {
        var answer: Duration = .seconds(20)
        var idle: Duration = .seconds(5)
    }

    private let program: @Sendable () async -> CodexProgram?
    private let processes: any ProcessRunner
    private let limits: Limits
    private var starting: Task<Result<CodexStdioLink, CodexQuestionError>, Never>?
    private var closing: Task<Void, Never>?
    private var waiting = 0

    init(
        program: @escaping @Sendable () async -> CodexProgram?,
        processes: any ProcessRunner,
        limits: Limits = Limits()
    ) {
        self.program = program
        self.processes = processes
        self.limits = limits
    }

    func ask(_ question: CodexQuestion) async throws(CodexQuestionError) -> JSONValue {
        waiting += 1
        closing?.cancel()
        defer {
            waiting -= 1
            if waiting == 0 { closeSoon() }
        }
        return try await link().ask(question, within: limits.answer)
    }

    private func link() async throws(CodexQuestionError) -> CodexStdioLink {
        while let running = starting {
            if case .success(let link) = await running.value, !link.hasEnded { return link }
            if starting == running { starting = nil }
        }
        let (program, processes, limit) = (program, processes, limits.answer)
        let start = Task { () -> Result<CodexStdioLink, CodexQuestionError> in
            guard let program = await program() else { return .failure(.noProgram) }
            do throws(CodexQuestionError) {
                return .success(try await CodexStdioLink.open(program, with: processes, within: limit))
            } catch {
                return .failure(error)
            }
        }
        starting = start
        return try await start.value.get()
    }

    /// Lets go of the sessions it opened.
    func close() async {
        closing?.cancel()
        guard let starting else { return }
        self.starting = nil
        if case .success(let link) = await starting.value { link.close() }
    }

    private func closeSoon() {
        closing = Task {
            try? await Task.sleep(for: limits.idle)
            guard !Task.isCancelled, waiting == 0, let starting else { return }
            self.starting = nil
            if case .success(let link) = await starting.value { link.close() }
        }
    }
}

private final class CodexStdioLink: Sendable {
    private let input = ProcessInput()
    private let stop = ProcessStop()
    private let questions = CodexOpenQuestions()

    var hasEnded: Bool { questions.hasEnded }

    static func open(
        _ program: CodexProgram,
        with processes: any ProcessRunner,
        within limit: Duration
    ) async throws(CodexQuestionError) -> CodexStdioLink {
        let link = CodexStdioLink()
        var request = ProcessRequest(
            executable: program.executable.path(percentEncoded: false),
            arguments: program.options + ["app-server"],
            // Codex reads the settings of the folder it starts in: here there are none.
            currentDirectory: URL(filePath: "/", directoryHint: .isDirectory),
            environment: program.environment
        )
        request.inheritsEnvironment = false
        request.streamedInput = link.input
        request.stop = link.stop
        let events = processes.stream(request)
        // swiftlint:disable:next unowned_task - reads one connection, which ends it
        Task { await link.read(events) }
        do throws(CodexQuestionError) {
            let hello = CodexQuestion(
                method: CodexRequest.initialize.method,
                parameters: CodexRequest.initialize.parameters
            )
            _ = try await link.ask(hello, within: limit)
        } catch {
            link.close()
            throw error
        }
        await link.send(["method": "initialized"])
        return link
    }

    func ask(_ question: CodexQuestion, within limit: Duration) async throws(CodexQuestionError) -> JSONValue {
        try await questions.ask(question, within: limit) {
            await self.send($0)
        } giveUp: {
            self.close()
        }
    }

    func close() {
        questions.end()
        input.close()
        // swiftlint:disable:next unowned_task - the closed connection's own timer
        Task {
            try? await Task.sleep(for: .seconds(2))
            stop.stop()
        }
    }

    private func send(_ message: JSONValue) async {
        guard var line = try? JSONEncoder().encode(message) else { return }
        line.append(UInt8(ascii: "\n"))
        await input.write(Array(line))
    }

    private func read(_ events: AsyncThrowingStream<ProcessEvent, any Error>) async {
        var splitter = JSONLineSplitter()
        do {
            for try await case .stdout(let data) in events {
                for line in splitter.append(data) { take(line) }
            }
        } catch {
            // It could not start: every question hears that it ended.
        }
        questions.end()
    }

    private func take(_ line: Data) {
        guard let message = try? JSONDecoder().decode(JSONValue.self, from: line), message["method"] == nil else {
            return
        }
        questions.take(answer: message)
    }
}
