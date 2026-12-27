import DrakkarLocalFiles
import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

/// Two short questions to the user's signed-in agent, the second with another model: `DRAKKAR_LIVE_ASK_CLAUDE` and
/// `DRAKKAR_LIVE_ASK_CODEX` are the paths of the programs.
@Suite("Models of a live question", .serialized)
struct LiveAskModelTests {
    private static let environment = ProcessInfo.processInfo.environment

    @Test("Claude Code answers with each question's model", .enabled(if: environment["DRAKKAR_LIVE_ASK_CLAUDE"] != nil))
    func claude() async throws {
        let program = try #require(Self.environment["DRAKKAR_LIVE_ASK_CLAUDE"])
        let runner = ClaudeHeadlessRunner(
            runner: TestProcesses(),
            locate: { _ in .found(URL(filePath: program)) },
            searchesPath: false
        )
        let folders = ClaudeFolders(environment: Self.environment, home: NSHomeDirectory())
        try await ask(runner, models: ["haiku", "sonnet"]) { session, copy in
            let transcripts = folders.projectFolders(for: copy).map { $0.appending(path: "\(session).jsonl") }
            return Self.lines(of: transcripts).compactMap { line in
                line["type"]?.stringValue == "assistant" ? line["message"]?["model"]?.stringValue : nil
            }
        }
    }

    @Test("Codex answers with each question's model", .enabled(if: environment["DRAKKAR_LIVE_ASK_CODEX"] != nil))
    func codex() async throws {
        let program = try #require(Self.environment["DRAKKAR_LIVE_ASK_CODEX"])
        let runner = CodexHeadlessRunner(
            runner: TestProcesses(),
            commandCheck: { _ in [] },
            locate: { _ in .found(URL(filePath: program)) },
            searchesPath: false
        )
        let sessions = CodexFolders(environment: Self.environment, home: NSHomeDirectory())
            .sessions
        try await ask(runner, models: ["gpt-6-luna", "gpt-5.6-luna"]) { session, _ in
            let files =
                FileManager.default.enumerator(at: sessions, includingPropertiesForKeys: nil)?
                .compactMap { $0 as? URL }.filter { $0.lastPathComponent.hasSuffix("\(session).jsonl") } ?? []
            return Self.lines(of: files).compactMap { line in
                line["type"]?.stringValue == "turn_context" ? line["payload"]?["model"]?.stringValue : nil
            }
        }
    }

    private func ask(
        _ runner: any AgentAskRunning & AgentHeadlessRunning,
        models: [String],
        answeredBy: (_ session: String, _ copy: URL) -> [String]
    ) async throws {
        let folder = try TempFolder()
        let copy = try folder.folder("copy")
        try folder.write("answer = 42\n", to: "copy/app.py")
        var session = AskSession.new(UUID().uuidString.lowercased())
        for (index, model) in models.enumerated() {
            var answer = ""
            let request = AgentAskRequest(
                copy: copy,
                filesFolder: folder.url.appending(path: "files-\(index)", directoryHint: .isDirectory),
                question: "Reply with the single word ok.",
                session: session,
                model: model,
                environment: Self.environment
            )
            for try await event in runner.ask(request) {
                switch event {
                case .started(let id): session = .resume(id)
                case .text(let text): answer = text
                case .finished(let result): #expect(!result.isError, "\(result.failureReason ?? "")")
                default: break
                }
            }
            print("live: \(model) answered \(answer)")
            #expect(answer.lowercased().contains("ok"))
        }
        let answered = answeredBy(session.id, copy)
        print("live: models of the session \(answered)")
        await runner.removeHeadlessSession(session.id, ranIn: copy, environment: Self.environment)
        #expect(Set(answered).count == models.count)
    }

    private static func lines(of files: [URL]) -> [JSONValue] {
        files.compactMap { try? String(contentsOf: $0, encoding: .utf8) }.flatMap { $0.split(separator: "\n") }
            .compactMap { try? JSONDecoder().decode(JSONValue.self, from: Data($0.utf8)) }
    }
}
