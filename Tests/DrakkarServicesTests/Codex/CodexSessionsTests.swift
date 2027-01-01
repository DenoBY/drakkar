import DrakkarHostDarwin
import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarHost
@testable import DrakkarServices

/// Codex's sessions through a short server of `Scripts/fake-codex.sh`, whose conversations are files.
@Suite("Codex's sessions", .hangGuard)
struct CodexSessionsTests {
    @Test("Sessions of the project's folders and of its workspaces are listed, newest first, empty ones left out")
    func list() async throws {
        let fixture = try Fixture()
        try fixture.add("a", in: fixture.project, updated: 10)
        try fixture.add("b", in: fixture.workspaces.appending(path: "ws-1"), updated: 20)
        try fixture.add("c", in: fixture.folder.url.appending(path: "other"), updated: 30)
        try fixture.add("d", in: fixture.project, updated: 40, prompt: "")
        let listed = await fixture.sessions.sessions(
            in: SessionScope(directories: [fixture.project], workspacesFolders: [fixture.workspaces])
        )
        #expect(listed.map(\.id) == [Fixture.id("b"), Fixture.id("a")])
        #expect(listed.allSatisfy { $0.agent == .codex })
    }

    @Test("Questions asked together share one server, which goes once nobody asks")
    func oneServer() async throws {
        let fixture = try Fixture(idle: .milliseconds(200))
        try fixture.add("a", in: fixture.project, updated: 10)
        let scope = SessionScope(directories: [fixture.project])
        async let listed = fixture.sessions.sessions(in: scope)
        async let title = fixture.sessions.title(
            of: AgentSession(agent: .codex, id: Fixture.id("a")),
            in: fixture.project
        )
        async let projects = fixture.sessions.workedFolders()
        #expect(await listed.count == 1)
        #expect(await title?.text == "Prompt a")
        #expect(await projects.map(\.sessions) == [1])
        #expect(fixture.runner.starts.withLock { $0 } == 1)
        #expect(await eventually { fixture.runner.ends.withLock { $0 } == 1 })
        _ = await fixture.sessions.sessions(in: scope)
        #expect(fixture.runner.starts.withLock { $0 } == 2)
    }

    @Test("A list longer than a page is read whole")
    func pages() async throws {
        let fixture = try Fixture()
        for index in 0..<120 { try fixture.add(String(format: "%03x", index), in: fixture.project, updated: index) }
        #expect(await fixture.sessions.sessions(in: SessionScope(directories: [fixture.project])).count == 120)
    }

    @Test("A renamed session is listed under its name")
    func rename() async throws {
        let fixture = try Fixture()
        try fixture.add("a", in: fixture.project, updated: 10)
        let scope = SessionScope(directories: [fixture.project])
        let session = try #require(await fixture.sessions.sessions(in: scope).first)
        try await fixture.sessions.rename(session, to: " Cart totals ")
        #expect(await fixture.sessions.sessions(in: scope).first?.title == "Cart totals")
        await #expect(throws: SessionStoreError.emptyTitle) { try await fixture.sessions.rename(session, to: " ") }
    }

    @Test("A session on the screen follows what its conversation gains")
    func follow() async throws {
        let fixture = try Fixture()
        let file = try fixture.add("a", in: fixture.project, updated: 10)
        var transcript = fixture.sessions.followTranscript(at: file, of: .codex).makeAsyncIterator()
        #expect(try await transcript.next()?.count == 1)
        try fixture.add("a", in: fixture.project, updated: 20, answer: "Done.")
        while let items = try await transcript.next(), items.last != .answer(markdown: "Done.") {}
        #expect(try await fixture.sessions.transcript(at: file, of: .codex).last == .answer(markdown: "Done."))
    }

    @Test("The last answer is told though Codex did not answer when it was written")
    func lastAnswerAfterFailures() async throws {
        let fixture = try Fixture(idle: .milliseconds(1))
        let file = try fixture.add("a", in: fixture.project, updated: 10)
        var transcript = fixture.sessions.followTranscript(at: file, of: .codex).makeAsyncIterator()
        #expect(try await transcript.next()?.count == 1)
        #expect(await eventually { fixture.runner.ends.withLock { $0 } == 1 })
        fixture.runner.isBroken.withLock { $0 = true }
        try fixture.add("a", in: fixture.project, updated: 20, answer: "Done.")
        try #require(await eventually { fixture.runner.starts.withLock { $0 } == 3 })
        fixture.runner.isBroken.withLock { $0 = false }
        #expect(try await transcript.next()?.last == .answer(markdown: "Done."))
    }

    @Test("A long conversation is told by its last turns, then whole, and a turn at work does not read it again")
    func followFromEnd() async throws {
        let fixture = try Fixture()
        var turns = (0..<120).map { Fixture.turn($0) }
        let file = try fixture.add("a", in: fixture.project, updated: 10, turns: turns)
        var readings = fixture.sessions.followFromEnd(at: file, of: .codex).makeAsyncIterator()
        let end = try #require(try await readings.next())
        #expect(end.items == (117..<120).map { .answer(markdown: "Answer \($0) of 1") })
        #expect(end.records == [0, 1, 2])
        #expect(try #require(end.mostBefore) >= 117)
        let whole = try #require(try await readings.next())
        #expect(whole.mostBefore == nil)
        #expect(whole.items == (0..<120).map { .answer(markdown: "Answer \($0) of 1") })
        #expect(whole.records == Array(-117..<3))

        let bytesOfWhole = fixture.runner.bytes.withLock { $0 }
        turns += [Fixture.turn(120, running: true)]
        try fixture.add("a", in: fixture.project, updated: 20, turns: turns)
        let grown = try #require(try await readings.next())
        #expect(grown.mostBefore == nil)
        #expect(grown.items == whole.items + [.answer(markdown: "Answer 120 of 1")])
        #expect(fixture.runner.bytes.withLock { $0 } < bytesOfWhole + bytesOfWhole / 10)

        turns[3] = Fixture.turn(3, answers: 2)
        turns[120] = Fixture.turn(120)
        try fixture.add("a", in: fixture.project, updated: 30, turns: turns)
        while let reading = try await readings.next(), reading.items.count < 122 {}
        #expect(try await fixture.sessions.transcript(at: file, of: .codex).count == 122)
    }

    @Test("A Codex that cannot tell a conversation by turns tells it whole")
    func withoutTurns() async throws {
        let fixture = try Fixture(without: "thread/turns/list")
        let turns = (0..<9).map { Fixture.turn($0) }
        let file = try fixture.add("a", in: fixture.project, updated: 10, turns: turns)
        var readings = fixture.sessions.followFromEnd(at: file, of: .codex).makeAsyncIterator()
        let whole = try #require(try await readings.next())
        #expect(whole.mostBefore == nil && whole.items.count == 9)
        try fixture.add("a", in: fixture.project, updated: 20, turns: turns + [Fixture.turn(9)])
        #expect(try await readings.next()?.items.count == 10)
    }

    @Test("The list follows new sessions")
    func updates() async throws {
        let fixture = try Fixture()
        try fixture.add("a", in: fixture.project, updated: 10)
        var lists = fixture.sessions.sessionUpdates(in: SessionScope(directories: [fixture.project]))
            .makeAsyncIterator()
        #expect(await lists.next()?.count == 1)
        try fixture.add("b", in: fixture.project, updated: 20)
        while let list = await lists.next(), list.count < 2 {}
        #expect(await fixture.sessions.sessions(in: SessionScope(directories: [fixture.project])).count == 2)
    }

    @Test("Folders are counted with their sessions and the newest date")
    func folders() async throws {
        let fixture = try Fixture()
        try fixture.add("a", in: fixture.project, updated: 10)
        try fixture.add("b", in: fixture.project, updated: 20)
        try fixture.add("c", in: fixture.workspaces.appending(path: "ws-1"), updated: 30)
        let folders = await fixture.sessions.workedFolders().sorted { $0.sessions > $1.sessions }
        #expect(folders.map { $0.folder.lastPathComponent } == ["shop", "ws-1"])
        #expect(folders.map(\.sessions) == [2, 1])
        #expect(folders.first?.lastActivity == Date(timeIntervalSince1970: 20))
        #expect(folders.flatMap(\.work).allSatisfy { $0.agent == .codex })
    }

    @Test("Without Codex there are no sessions, and one that is opened says why")
    func noProgram() async throws {
        let fixture = try Fixture(hasProgram: false)
        let file = try fixture.add("a", in: fixture.project, updated: 10)
        #expect(await fixture.sessions.sessions(in: SessionScope(directories: [fixture.project])).isEmpty)
        await #expect(throws: SessionStoreError.self) { try await fixture.sessions.transcript(at: file, of: .codex) }
        #expect(fixture.runner.starts.withLock { $0 } == 0)
    }

    @Test("While Codex does not answer, the last list stands")
    func failing() async throws {
        let fixture = try Fixture(idle: .milliseconds(1))
        try fixture.add("a", in: fixture.project, updated: 10)
        let scope = SessionScope(directories: [fixture.project])
        #expect(await fixture.sessions.sessions(in: scope).count == 1)
        #expect(await eventually { fixture.runner.ends.withLock { $0 } == 1 })
        fixture.runner.isBroken.withLock { $0 = true }
        #expect(await fixture.sessions.sessions(in: scope).count == 1)
    }
}

private struct Fixture {
    let folder: TempFolder
    let sessions: CodexSessions
    let runner = CountingStreams()
    let project: URL
    let workspaces: URL

    init(idle: Duration = .seconds(5), hasProgram: Bool = true, without method: String? = nil) throws {
        let folder = try TempFolder()
        self.folder = folder
        project = folder.url.appending(path: "shop", directoryHint: .isDirectory)
        workspaces = folder.url.appending(path: "copies", directoryHint: .isDirectory)
        let home = folder.url.appending(path: "codex", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        var environment = ProcessInfo.processInfo.environment.merging(["CODEX_HOME": PathKey.plain(home)]) { $1 }
        environment["FAKE_CODEX_WITHOUT"] = method
        let program = CodexProgram(
            executable: URL(filePath: #filePath, directoryHint: .notDirectory)
                .appending(path: "../../../../Scripts/fake-codex.sh").standardizedFileURL,
            environment: environment
        )
        sessions = CodexSessions(
            folders: CodexFolders(root: home),
            threads: CodexThreads(
                server: CodexShortServer(
                    program: { hasProgram ? program : nil },
                    processes: runner,
                    limits: CodexShortServer.Limits(idle: idle)
                ),
                log: nil
            ),
            watcher: FSEventsWatcher(),
            follower: WatchedFileFollower(watcher: FSEventsWatcher())
        )
    }

    static func id(_ name: String) -> String {
        "019b57a8-3c1d-7f02-9c55-" + String(repeating: "0", count: 12 - name.count) + name
    }

    static func turn(_ number: Int, answers: Int = 1, running: Bool = false) -> JSONValue {
        [
            "id": .string("turn-\(number)"), "status": running ? "interrupted" : "completed",
            "completedAt": running ? .null : 5,
            "items": .array(
                (1...answers).map { answer in
                    let text = "Answer \(number) of \(answer)"
                    return ["type": "agentMessage", "id": .string("\(number)-\(answer)"), "text": .string(text)]
                }
            ),
        ]
    }

    /// Writes a conversation the way the stand-in keeps one: the whole thread on a line, the last line counts.
    @discardableResult
    func add(
        _ name: String,
        in cwd: URL,
        updated: Int,
        prompt: String? = nil,
        answer: String? = nil,
        turns: [JSONValue]? = nil
    ) throws -> URL {
        try FileManager.default.createDirectory(at: cwd, withIntermediateDirectories: true)
        let id = Self.id(name)
        let path = "codex/sessions/2026/12/26/rollout-2026-12-26T09-00-00-\(id).jsonl"
        let file = folder.url.appending(path: path, directoryHint: .notDirectory)
        var items: [JSONValue] = [
            [
                "type": "userMessage", "id": "1",
                "content": [["type": "text", "text": .string(prompt ?? "Prompt \(name)")]],
            ]
        ]
        if let answer { items.append(["type": "agentMessage", "id": "2", "text": .string(answer)]) }
        let thread: JSONValue = [
            "id": .string(id), "cwd": .string(PathKey.plain(cwd)), "preview": .string(prompt ?? "Prompt \(name)"),
            "name": .null, "ephemeral": false, "parentThreadId": .null, "source": "cli", "gitInfo": .null,
            "createdAt": 1, "updatedAt": .number(Double(updated)), "path": .string(PathKey.plain(file)),
            "turns": .array(turns ?? [["id": "t", "status": "completed", "items": .array(items)]]),
        ]
        let line = try JSONEncoder().encode(thread) + Data("\n".utf8)
        guard let known = try? FileHandle(forWritingTo: file) else {
            try folder.write(line.lossyUTF8, to: path)
            return file
        }
        try known.seekToEnd()
        try known.write(contentsOf: line)
        try known.close()
        return file
    }
}

private final class CountingStreams: ProcessRunner {
    let starts = Mutex(0)
    let ends = Mutex(0)
    let bytes = Mutex(0)
    let isBroken = Mutex(false)
    private let system = SystemProcessRunner()

    func run(_ request: ProcessRequest) async throws -> ProcessResult { try await system.run(request) }

    func stream(_ request: ProcessRequest) -> AsyncThrowingStream<ProcessEvent, any Error> {
        starts.withLock { $0 += 1 }
        if isBroken.withLock({ $0 }) { return AsyncThrowingStream { $0.finish() } }
        let events = system.stream(request)
        return AsyncThrowingStream { continuation in
            Task {
                do {
                    for try await event in events {
                        if case .stdout(let data) = event { bytes.withLock { $0 += data.count } }
                        continuation.yield(event)
                    }
                    ends.withLock { $0 += 1 }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
        }
    }
}
